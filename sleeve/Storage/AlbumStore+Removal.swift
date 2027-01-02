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
        var removedRecordingCount: Int { impact.removedRecordings.count }
        var removedScoreCount: Int { impact.removedScoreCount }
        var retainedRecordingCount: Int { impact.retainedRecordingCount }
        var retainedJointAlbumCount: Int { impact.retainedJointAlbumCount }

        fileprivate weak var writer: (any DatabaseWriter)?
        fileprivate let editionID: UUID
        fileprivate let sessionID: UUID
        fileprivate let impact: AlbumRemovalImpact
        fileprivate let snapshot: [[[DatabaseValue]]]
    }

    func previewRemoval(of albumID: UUID) async throws -> RemovalPreview {
        try await writer.read { database in
            guard let preview = try removal(of: albumID, in: database) else { throw RemovalError.missingAlbum }
            return preview
        }
    }

    func removeAlbum(confirming expected: RemovalPreview) async throws {
        guard expected.writer === writer else { throw RemovalError.stale }
        try await writer.write { database in
            guard let current = try removal(of: expected.albumID, in: database),
                  current.snapshot == expected.snapshot else { throw RemovalError.stale }
            try current.apply(in: database)
        }
    }
}

private extension AlbumStore {
    func removal(of albumID: UUID, in database: Database) throws -> RemovalPreview? {
        let header = try Row.fetchAll(database, sql: """
        SELECT library_id, album.id, coalesce(album.local_title, album.title) AS display_title, album.year,
               CAST(album.title AS BLOB), CAST(album.local_title AS BLOB), CAST(edition.title AS BLOB),
               edition.id AS edition_id, rating_session.id AS session_id, started_at, grade,
               edition_cover.revision, edition_cover.digest
        FROM album JOIN library_metadata ON singleton = 1
        JOIN edition ON edition.album_id = album.id
        JOIN rating_session ON rating_session.album_id = album.id
        LEFT JOIN edition_cover ON owner_id = edition.id
        WHERE album.id = ? LIMIT 2
        """, arguments: [albumID])
        guard let row = header.first else { return nil }
        guard header.count == 1 else { throw StoreError.incompleteAlbum }
        let editionID: UUID = try row.decode(forColumn: "edition_id")
        let sessionID: UUID = try row.decode(forColumn: "session_id")
        let scope = try RemovalScope(database, album: albumID, edition: editionID, session: sessionID)
        let credits = try scope.albumCredits.compactMap { credit -> StoredAlbum.Artist? in
            let owner: UUID = try credit.decode(forColumn: "album_id")
            guard owner == albumID else { return nil }
            return try .init(id: credit.decode(forColumn: "artist_id"), name: credit.decode(forColumn: "name"))
        }
        guard !credits.isEmpty, !scope.recordings.isEmpty else { throw StoreError.incompleteAlbum }
        let score: Score? = try row.decode(forColumn: "grade")
        return try RemovalPreview(
            albumID: albumID, title: row.decode(forColumn: "display_title"), year: row.decode(forColumn: "year"),
            credits: credits, writer: writer, editionID: editionID, sessionID: sessionID,
            impact: scope.impact(for: albumID, albumScored: score != nil),
            snapshot: scope.snapshot(including: header)
        )
    }
}

/// Credits and portraits guard confirmation. Artists and their portraits remain available for reuse.
private struct RemovalScope {
    let tracks: [Row]
    let recordings: [Row]
    let albumCredits: [Row]
    let recordingCredits: [Row]
    let portraits: [Row]
    let order: [Row]
    let changes: [Row]

    init(_ database: Database, album: UUID, edition: UUID, session: UUID) throws {
        let selected = "SELECT recording_id FROM track WHERE edition_id = ?"
        tracks = try Row.fetchAll(database, sql: """
        SELECT album_id, edition_id, disc, position, recording_id
        FROM track JOIN edition ON edition.id = edition_id
        WHERE recording_id IN (\(selected)) ORDER BY edition_id, disc, position
        """, arguments: [edition])
        recordings = try Row.fetchAll(database, sql: """
        SELECT id, CAST(title AS BLOB), CAST(local_title AS BLOB), duration_seconds, grade
        FROM recording LEFT JOIN recording_grade ON recording_id = id
        WHERE id IN (\(selected)) ORDER BY id
        """, arguments: [edition])
        let artists = """
        SELECT artist_id FROM album_credit WHERE album_id = ?
        UNION SELECT artist_id FROM recording_credit WHERE recording_id IN (\(selected))
        """
        albumCredits = try Row.fetchAll(database, sql: """
        SELECT album_id, position, artist_id, name, CAST(name AS BLOB)
        FROM album_credit JOIN artist ON artist.id = artist_id
        WHERE album_id IN (SELECT album_id FROM album_credit WHERE artist_id IN (\(artists)))
        ORDER BY album_id, position
        """, arguments: [album, edition])
        recordingCredits = try Row.fetchAll(database, sql: """
        SELECT recording_id, position, artist_id FROM recording_credit
        WHERE artist_id IN (\(artists)) ORDER BY recording_id, position
        """, arguments: [album, edition])
        portraits = try Row.fetchAll(database, sql: """
        SELECT artist.id, CAST(name AS BLOB), revision, digest
        FROM artist LEFT JOIN artist_portrait ON owner_id = artist.id
        WHERE artist.id IN (\(artists)) ORDER BY artist.id
        """, arguments: [album, edition])
        order = try Row.fetchAll(database, sql: """
        SELECT recording_id, occurrence, position FROM rating_order WHERE album_id = ? ORDER BY position
        """, arguments: [album])
        changes = try Row.fetchAll(database, sql: """
        SELECT * FROM grade_change WHERE session_id = ? OR recording_id IN (\(selected)) ORDER BY id
        """, arguments: [session, edition])
    }

    func impact(for album: UUID, albumScored: Bool) throws -> AlbumRemovalImpact {
        let scored = try recordings.compactMap { row -> UUID? in
            let score: Score? = try row.decode(forColumn: "grade")
            return try score == nil ? nil : row.decode(UUID.self, forColumn: "id")
        }
        return try AlbumRemovalImpact(
            albumID: album, albumScored: albumScored, scoredRecordings: Set(scored),
            tracks: tracks.map { try ($0.decode(forColumn: "album_id"), $0.decode(forColumn: "recording_id")) },
            albumCredits: albumCredits.map {
                try ($0.decode(forColumn: "album_id"), $0.decode(forColumn: "artist_id"))
            }
        )
    }

    /// Row is confined to the transaction. Preserve byte-exact title/name projections across confirmation.
    func snapshot(including header: [Row]) -> [[[DatabaseValue]]] {
        [header, tracks, recordings, albumCredits, recordingCredits, portraits, order, changes].map { rows in
            rows.map { $0.map(\.1) }
        }
    }
}

private extension AlbumStore.RemovalPreview {
    func apply(in database: Database) throws {
        // An exclusive recording can also have history outside this album's session.
        let deleteChanges = try database.makeStatement(sql: "DELETE FROM grade_change WHERE recording_id = ?")
        for id in impact.removedRecordings {
            try deleteChanges.execute(arguments: [id])
        }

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
        """, arguments: ["session": sessionID, "album": albumID, "edition": editionID])
        guard database.changesCount == 1 else { throw AlbumStore.RemovalError.stale }

        for id in impact.removedRecordings {
            try database.execute(sql: """
            DELETE FROM recording_grade WHERE recording_id = :recording;
            DELETE FROM recording_credit WHERE recording_id = :recording;
            DELETE FROM recording WHERE id = :recording;
            """, arguments: ["recording": id])
            guard database.changesCount == 1 else { throw AlbumStore.RemovalError.stale }
        }
    }
}
