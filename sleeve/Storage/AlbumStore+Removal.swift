import Foundation
import GRDB

extension AlbumStore {
    enum RemovalError: Error, Equatable {
        case missingAlbum
        case stale
    }

    struct RemovalPreview: Sendable {
        let albumID: UUID
        let title: String
        let year: Int?
        let credits: [StoredAlbum.Artist]
        var removedAlbumCount: Int { 1 }
        var removedRecordingCount: Int { plan.impact.removedRecordings.count }
        var removedScoreCount: Int { plan.impact.removedScoreCount }
        var retainedRecordingCount: Int { plan.impact.retainedRecordingCount }
        var retainedJointAlbumCount: Int { plan.impact.retainedJointAlbumCount }

        fileprivate let plan: RemovalPlan
    }

    struct ArtistRemovalPreview: Sendable {
        let artistID: UUID
        let artistName: String
        var removedAlbumIDs: Set<UUID> { plan.albumIDs }
        var removedAlbums: [(title: String, year: Int?)] { plan.albums.map { ($0.title, $0.year) } }
        var removedAlbumCount: Int { plan.albumIDs.count }
        var removedRecordingCount: Int { plan.impact.removedRecordings.count }
        var removedScoreCount: Int { plan.impact.removedScoreCount }
        var retainedRecordingCount: Int { plan.impact.retainedRecordingCount }
        var retainedJointAlbumCount: Int { plan.impact.retainedJointAlbumCount }
        var retainsArtist: Bool { plan.impact.removedArtistID == nil }

        fileprivate let plan: RemovalPlan
    }

    func previewRemoval(of albumID: UUID) async throws -> RemovalPreview {
        try await writer.read { database in
            guard let plan = try RemovalPlan(.album(albumID), writer: writer, in: database),
                  let album = plan.albums.first else { throw RemovalError.missingAlbum }
            return RemovalPreview(albumID: albumID, title: album.title, year: album.year,
                                  credits: album.credits, plan: plan)
        }
    }

    func previewArtistRemoval(of artistID: UUID) async throws -> ArtistRemovalPreview? {
        try await writer.read { database in
            guard let plan = try RemovalPlan(.artist(artistID), writer: writer, in: database),
                  let artist = plan.albums.first?.credits.first else { return nil }
            return ArtistRemovalPreview(artistID: artistID, artistName: artist.name, plan: plan)
        }
    }

    func removeAlbum(confirming expected: RemovalPreview) async throws {
        try await remove(confirming: expected.plan)
    }

    func removeSoloAlbums(confirming expected: ArtistRemovalPreview) async throws {
        try await remove(confirming: expected.plan)
    }

    private func remove(confirming expected: RemovalPlan) async throws {
        guard expected.writer === writer else { throw RemovalError.stale }
        try await writer.write { database in
            // Recompute from the original artist, not only the previously selected album IDs.
            guard let current = try RemovalPlan(expected.target, writer: writer, in: database),
                  current.snapshot == expected.snapshot else { throw RemovalError.stale }
            try current.apply(in: database)
        }
    }
}

private enum RemovalTarget: Sendable {
    case album(UUID)
    case artist(UUID)

    var id: UUID {
        switch self {
        case let .album(id), let .artist(id): id
        }
    }

    var selectedArtistID: UUID? {
        if case let .artist(id) = self { return id }
        return nil
    }

    var selection: String {
        switch self {
        case .album:
            "SELECT id FROM album WHERE id = :target"
        case .artist:
            """
            SELECT DISTINCT credit.album_id FROM album_credit AS credit
            WHERE credit.artist_id = :target AND NOT EXISTS (
                SELECT 1 FROM album_credit AS other
                WHERE other.album_id = credit.album_id AND other.artist_id != :target
            )
            """
        }
    }

    /// Joint releases and other albums sharing a selected recording matter for artist removal.
    var sessionAlbums: String {
        switch self {
        case .album:
            "SELECT album_id FROM selected_albums"
        case .artist:
            """
            SELECT album_id FROM album_credit WHERE artist_id = :target
            UNION SELECT album_id FROM edition JOIN track ON track.edition_id = edition.id
            WHERE recording_id IN selected_recordings
            """
        }
    }
}

private struct RemovalPlan: Sendable {
    struct Album: Sendable {
        let id: UUID
        let editionID: UUID
        let sessionID: UUID
        let title: String
        let year: Int?
        let credits: [StoredAlbum.Artist]
        let score: Score?
    }

    let target: RemovalTarget
    weak var writer: (any DatabaseWriter)?
    let albums: [Album]
    let albumIDs: Set<UUID>
    let impact: AlbumRemovalImpact
    let snapshot: [[[DatabaseValue]]]

    init?(_ target: RemovalTarget, writer: any DatabaseWriter, in database: Database) throws {
        let scope = try RemovalScope(target, in: database)
        guard !scope.headers.isEmpty else { return nil }
        self.target = target
        self.writer = writer
        let selected = try scope.selectedAlbums()
        let ids = Set(selected.map(\.id))
        guard selected.count == ids.count else { throw AlbumStore.StoreError.incompleteAlbum }
        if let id = target.selectedArtistID {
            guard selected.allSatisfy({ $0.credits.allSatisfy { $0.id == id } }) else {
                throw AlbumStore.RemovalError.stale
            }
        }
        albums = selected
        albumIDs = ids
        impact = try scope.impact(for: ids, selectedArtistID: target.selectedArtistID,
                                  scoredAlbumCount: selected.count { $0.score != nil })
        snapshot = scope.snapshot()
    }
}

/// One selection for all queries regardless of album count; recording credits never select an album.
private struct RemovalScope {
    let headers: [Row]
    let tracks: [Row]
    let recordings: [Row]
    let albumCredits: [Row]
    let recordingCredits: [Row]
    let portraits: [Row]
    let sessions: [Row]
    let order: [Row]
    let changes: [Row]

    init(_ target: RemovalTarget, in database: Database) throws {
        func rows(_ sql: String) throws -> [Row] {
            try Row.fetchAll(database, sql: Self.scope(target) + "\n" + sql, arguments: ["target": target.id])
        }
        headers = try rows("""
        SELECT library_id, album.id, coalesce(album.local_title, album.title) AS display_title, album.year,
               CAST(album.title AS BLOB), CAST(album.local_title AS BLOB), CAST(edition.title AS BLOB),
               edition.id AS edition_id, rating_session.id AS session_id, grade,
               edition_cover.revision, edition_cover.digest
        FROM album JOIN library_metadata ON singleton = 1
        LEFT JOIN edition ON edition.album_id = album.id
        LEFT JOIN rating_session ON rating_session.album_id = album.id
        LEFT JOIN edition_cover ON owner_id = edition.id
        WHERE album.id IN selected_albums ORDER BY album.id
        """)
        tracks = try rows("""
        SELECT album_id, edition_id, disc, position, recording_id
        FROM track JOIN edition ON edition.id = edition_id
        WHERE recording_id IN selected_recordings ORDER BY edition_id, disc, position
        """)
        recordings = try rows("""
        SELECT id, CAST(title AS BLOB), CAST(local_title AS BLOB), duration_seconds, grade
        FROM recording LEFT JOIN recording_grade ON recording_id = id
        WHERE id IN selected_recordings ORDER BY id
        """)
        albumCredits = try rows("""
        SELECT album_id, position, artist_id, name, CAST(name AS BLOB)
        FROM album_credit JOIN artist ON artist.id = artist_id
        WHERE album_id IN session_albums
           OR album_id IN (SELECT album_id FROM album_credit WHERE artist_id IN affected_artists)
        ORDER BY album_id, position
        """)
        recordingCredits = try rows("""
        SELECT recording_id, position, artist_id FROM recording_credit
        WHERE artist_id IN affected_artists ORDER BY recording_id, position
        """)
        portraits = try rows("""
        SELECT artist.id, CAST(name AS BLOB), revision, digest
        FROM artist LEFT JOIN artist_portrait ON owner_id = artist.id
        WHERE artist.id IN affected_artists ORDER BY artist.id
        """)
        sessions = try rows("SELECT * FROM rating_session WHERE album_id IN session_albums ORDER BY id")
        order = try rows("SELECT * FROM rating_order WHERE album_id IN session_albums ORDER BY album_id, position")
        changes = try rows("""
        SELECT * FROM grade_change WHERE recording_id IN selected_recordings
        OR session_id IN (SELECT id FROM rating_session WHERE album_id IN session_albums) ORDER BY id
        """)
    }

    private static func scope(_ target: RemovalTarget) -> String {
        """
        WITH selected_albums(album_id) AS (\(target.selection)),
        selected_recordings(recording_id) AS (
            SELECT recording_id FROM track JOIN edition ON edition.id = edition_id
            WHERE album_id IN selected_albums
        ), affected_artists(artist_id) AS (
            SELECT artist_id FROM album_credit WHERE album_id IN selected_albums
            UNION SELECT artist_id FROM recording_credit WHERE recording_id IN selected_recordings
        ), session_albums(album_id) AS (\(target.sessionAlbums))
        """
    }

    func selectedAlbums() throws -> [RemovalPlan.Album] {
        var credits: [UUID: [StoredAlbum.Artist]] = [:]
        for row in albumCredits {
            let albumID: UUID = try row.decode(forColumn: "album_id")
            try credits[albumID, default: []].append(.init(id: row.decode(forColumn: "artist_id"),
                                                           name: row.decode(forColumn: "name")))
        }
        return try headers.map { row in
            let id: UUID = try row.decode(forColumn: "id")
            guard let artists = credits[id] else { throw AlbumStore.StoreError.incompleteAlbum }
            return try RemovalPlan.Album(
                id: id, editionID: row.decode(forColumn: "edition_id"), sessionID: row.decode(forColumn: "session_id"),
                title: row.decode(forColumn: "display_title"), year: row.decode(forColumn: "year"),
                credits: artists, score: row.decode(forColumn: "grade")
            )
        }
    }

    func impact(for ids: Set<UUID>, selectedArtistID: UUID?, scoredAlbumCount: Int) throws -> AlbumRemovalImpact {
        let scored = try recordings.compactMap { row -> UUID? in
            let score: Score? = try row.decode(forColumn: "grade")
            return try score == nil ? nil : row.decode(UUID.self, forColumn: "id")
        }
        let links = try tracks.map { row in
            try (album: row.decode(UUID.self, forColumn: "album_id"),
                 recording: row.decode(UUID.self, forColumn: "recording_id"))
        }
        guard ids.isSubset(of: links.map(\.album)) else { throw AlbumStore.StoreError.incompleteAlbum }
        return try AlbumRemovalImpact(
            albumIDs: ids, selectedArtistID: selectedArtistID, scoredAlbumCount: scoredAlbumCount,
            scoredRecordings: Set(scored), tracks: links,
            albumCredits: albumCredits.map {
                try ($0.decode(forColumn: "album_id"), $0.decode(forColumn: "artist_id"))
            },
            recordingCredits: recordingCredits.map {
                try ($0.decode(forColumn: "recording_id"), $0.decode(forColumn: "artist_id"))
            }
        )
    }

    /// Row is confined to the transaction. Preserve byte-exact title/name projections across confirmation.
    func snapshot() -> [[[DatabaseValue]]] {
        [headers, tracks, recordings, albumCredits, recordingCredits, portraits, sessions, order, changes].map { rows in
            rows.map { $0.map(\.1) }
        }
    }
}

private extension RemovalPlan {
    func apply(in database: Database) throws {
        // Remove a recording's entire history only if no track outside the selection survives.
        let deleteChanges = try database.makeStatement(sql: "DELETE FROM grade_change WHERE recording_id = ?")
        for id in impact.removedRecordings {
            try deleteChanges.execute(arguments: [id])
        }
        for album in albums {
            try album.remove(in: database)
        }
        for id in impact.removedRecordings {
            try database.execute(sql: """
            DELETE FROM recording_grade WHERE recording_id = :recording;
            DELETE FROM recording_credit WHERE recording_id = :recording;
            DELETE FROM recording WHERE id = :recording;
            """, arguments: ["recording": id])
            guard database.changesCount == 1 else { throw AlbumStore.RemovalError.stale }
        }
        if let id = impact.removedArtistID {
            try database.execute(sql: """
            DELETE FROM artist_portrait WHERE owner_id = :artist;
            DELETE FROM artist WHERE id = :artist;
            """, arguments: ["artist": id])
            guard database.changesCount == 1 else { throw AlbumStore.RemovalError.stale }
        }
    }
}

private extension RemovalPlan.Album {
    func remove(in database: Database) throws {
        // Keep each shared recording's chain intact, detaching only the removed session.
        try database.execute(sql: """
        DELETE FROM grade_change WHERE session_id = :session AND recording_id IS NULL;
        UPDATE grade_change SET session_id = NULL WHERE session_id = :session AND recording_id IS NOT NULL;
        DELETE FROM rating_order WHERE album_id = :album;
        DELETE FROM rating_session WHERE id = :session;
        DELETE FROM edition_cover WHERE owner_id = :edition;
        DELETE FROM track WHERE edition_id = :edition;
        DELETE FROM edition WHERE id = :edition;
        DELETE FROM album_credit WHERE album_id = :album;
        DELETE FROM album WHERE id = :album;
        """, arguments: ["session": sessionID, "album": id, "edition": editionID])
        guard database.changesCount == 1 else { throw AlbumStore.RemovalError.stale }
    }
}
