import Foundation
import GRDB

struct AlbumStore: Sendable {
    enum StoreError: Error, Equatable {
        case incompleteAlbum
        case conflictingArtist
        case conflictingRecording
    }

    struct Summary: Equatable, Sendable {
        let id: UUID
        let editionID: UUID
        let title: String
        let year: Int?
        let credits: [StoredAlbum.Artist]
        let score: Score?
        let ratedCount: Int
        let trackCount: Int
    }

    let writer: any DatabaseWriter

    func insert(_ album: StoredAlbum) async throws {
        try await writer.write { try Self.insert(album, in: $0) }
    }

    static func insert(_ album: StoredAlbum, in database: Database) throws {
        let edition = album.edition
        guard !album.credits.isEmpty, !edition.tracks.isEmpty else { throw StoreError.incompleteAlbum }

        try database.execute(
            sql: "INSERT INTO album (id, title, year) VALUES (?, ?, ?)",
            arguments: [album.id, album.title, album.year]
        )
        try CreditOwner.album.insert(album.credits, for: album.id, in: database)
        try database.execute(
            sql: "INSERT INTO edition (id, album_id, title) VALUES (?, ?, ?)",
            arguments: [edition.id, album.id, edition.title]
        )
        for track in edition.tracks {
            try Self.insertOrReuse(track.recording, in: database)
            try database.execute(
                sql: "INSERT INTO track (edition_id, disc, position, recording_id) VALUES (?, ?, ?, ?)",
                arguments: [edition.id, track.disc, track.position, track.recording.id]
            )
        }
        try database.execute(
            sql: "INSERT INTO rating_session (id, album_id) VALUES (?, ?)",
            arguments: [UUID(), album.id]
        )
        try database.execute(sql: """
        INSERT INTO rating_order (album_id, recording_id, occurrence, position)
        SELECT ?, recording_id,
               row_number() OVER (PARTITION BY recording_id ORDER BY disc, position),
               row_number() OVER (ORDER BY disc, position)
        FROM track JOIN recording_grade USING (recording_id)
        WHERE edition_id = ?
        """, arguments: [album.id, edition.id])
    }

    func summaries() async throws -> [Summary] {
        try await writer.read { try Self.summaries(in: $0) }
    }

    func manualArtists() async throws -> [LibraryArtist] {
        try await writer.read { database in
            // Recording credits give the picker context without changing album credits or artist tiles.
            let rows = try Row.fetchAll(database, sql: """
            SELECT DISTINCT artist.id AS artist_id, artist.name, edition.album_id
            FROM artist
            LEFT JOIN recording_credit ON recording_credit.artist_id = artist.id
            LEFT JOIN track USING (recording_id)
            LEFT JOIN edition ON edition.id = track.edition_id
            """)
            let artists = try rows.map { row in
                try (artist: StoredAlbum.Artist(row: row), albumID: row.decode(UUID?.self, forColumn: "album_id"))
            }
            return try LibraryArtist.grouped(Self.summaries(in: database), including: artists)
        }
    }

    private static func summaries(in database: Database) throws -> [Summary] {
        let artists = try Row.fetchAll(database, sql: """
        SELECT album_id, artist_id, artist.name FROM album_credit
        LEFT JOIN artist ON artist.id = artist_id
        ORDER BY album_id, position
        """)
        var credits: [UUID: [StoredAlbum.Artist]] = [:]
        for row in artists {
            let id: UUID = try row.decode(forColumn: "album_id")
            try credits[id, default: []].append(StoredAlbum.Artist(row: row))
        }

        // Version 1 has one saved edition per album. Count positions before attaching artist credits.
        let albums = try Row.fetchAll(database, sql: """
        SELECT album.id, edition.id AS edition_id, coalesce(album.local_title, album.title) AS display_title,
               album.year, rating_session.grade,
               count(recording_grade.grade) AS rated_count, count(track.position) AS track_count
        FROM album
        LEFT JOIN rating_session ON rating_session.album_id = album.id
        LEFT JOIN edition ON edition.album_id = album.id
        LEFT JOIN track ON track.edition_id = edition.id
        LEFT JOIN recording_grade ON recording_grade.recording_id = track.recording_id
        GROUP BY album.id
        ORDER BY display_title COLLATE NOCASE, album.year, album.id
        """)
        return try albums.map { row in
            let id: UUID = try row.decode(forColumn: "id")
            guard let artists = credits[id] else { throw StoreError.incompleteAlbum }
            return try Summary(
                id: id, editionID: row.decode(forColumn: "edition_id"),
                title: row.decode(forColumn: "display_title"), year: row.decode(forColumn: "year"),
                credits: artists, score: row.decode(forColumn: "grade"),
                ratedCount: row.decode(forColumn: "rated_count"), trackCount: row.decode(forColumn: "track_count")
            )
        }
    }

    func album(id: UUID) async throws -> StoredAlbum? {
        try await writer.read { try Self.album(id: id, in: $0) }
    }

    static func album(id: UUID, in database: Database) throws -> StoredAlbum? {
        let rows = try Row.fetchAll(database, sql: """
        SELECT coalesce(album.local_title, album.title) AS display_title, album.year,
               edition.id AS edition_id, edition.title AS edition_title
        FROM album LEFT JOIN edition ON edition.album_id = album.id
        WHERE album.id = ? LIMIT 2
        """, arguments: [id])
        guard let row = rows.first else { return nil }
        guard rows.count == 1, let editionID = try row.decode(UUID?.self, forColumn: "edition_id") else {
            throw StoreError.incompleteAlbum
        }
        let credits = try CreditOwner.album.fetch(for: id, in: database)
        let tracks = try Self.tracks(for: editionID, in: database)
        guard !credits.isEmpty, !tracks.isEmpty else { throw StoreError.incompleteAlbum }
        let edition = try StoredAlbum.Edition(
            id: editionID, title: row.decode(forColumn: "edition_title"), tracks: tracks
        )
        return try StoredAlbum(
            id: id, title: row.decode(forColumn: "display_title"), year: row.decode(forColumn: "year"),
            credits: credits, edition: edition
        )
    }

    private static func insertOrReuse(_ recording: StoredAlbum.Recording, in database: Database) throws {
        let sql = "SELECT title, duration_seconds FROM recording WHERE id = ?"
        if let row = try Row.fetchOne(database, sql: sql, arguments: [recording.id]) {
            let credits = try CreditOwner.recording.fetch(for: recording.id, in: database)
            // A previously loaded recording may have a stale display title.
            guard try row.decode(String.self, forColumn: "title") == recording.originalTitle,
                  try row.decode(Int?.self, forColumn: "duration_seconds") == recording.durationSeconds,
                  credits == recording.credits else { throw StoreError.conflictingRecording }
            return
        }
        try database.execute(
            sql: "INSERT INTO recording (id, title, duration_seconds) VALUES (?, ?, ?)",
            arguments: [recording.id, recording.originalTitle, recording.durationSeconds]
        )
        try CreditOwner.recording.insert(recording.credits, for: recording.id, in: database)
    }

    private static func tracks(for editionID: UUID, in database: Database) throws -> [StoredAlbum.Track] {
        // Fetch credits once per recording, even when it occupies several positions.
        let artists = try Row.fetchAll(database, sql: """
        SELECT recording_id, artist_id, artist.name FROM recording_credit
        LEFT JOIN artist ON artist.id = artist_id
        WHERE recording_id IN (SELECT recording_id FROM track WHERE edition_id = ?)
        ORDER BY recording_id, position
        """, arguments: [editionID])
        var credits: [UUID: [StoredAlbum.Artist]] = [:]
        for row in artists {
            let id: UUID = try row.decode(forColumn: "recording_id")
            try credits[id, default: []].append(StoredAlbum.Artist(row: row))
        }

        let rows = try Row.fetchAll(database, sql: """
        SELECT disc, position, recording_id, recording.title, recording.local_title, duration_seconds FROM track
        LEFT JOIN recording ON recording.id = recording_id
        WHERE edition_id = ? ORDER BY disc, position
        """, arguments: [editionID])
        return try rows.map { row in
            let id: UUID = try row.decode(forColumn: "recording_id")
            let recording = try StoredAlbum.Recording(id: id, row: row, credits: credits[id] ?? [])
            return try StoredAlbum.Track(
                disc: row.decode(forColumn: "disc"), position: row.decode(forColumn: "position"), recording: recording
            )
        }
    }

    private enum CreditOwner: String {
        case album, recording

        func insert(_ credits: [StoredAlbum.Artist], for id: UUID, in database: Database) throws {
            for (index, artist) in credits.enumerated() {
                let sql = "SELECT name FROM artist WHERE id = ?"
                if let name = try String.fetchOne(database, sql: sql, arguments: [artist.id]) {
                    guard name == artist.name else { throw StoreError.conflictingArtist }
                } else {
                    try database.execute(
                        sql: "INSERT INTO artist (id, name) VALUES (?, ?)", arguments: [artist.id, artist.name]
                    )
                }
                try database.execute(sql: """
                INSERT INTO \(rawValue)_credit (\(rawValue)_id, position, artist_id) VALUES (?, ?, ?)
                """, arguments: [id, index + 1, artist.id])
            }
        }

        func fetch(for id: UUID, in database: Database) throws -> [StoredAlbum.Artist] {
            let rows = try Row.fetchAll(database, sql: """
            SELECT credit.artist_id, artist.name FROM \(rawValue)_credit AS credit
            LEFT JOIN artist ON artist.id = credit.artist_id
            WHERE credit.\(rawValue)_id = ? ORDER BY credit.position
            """, arguments: [id])
            return try rows.map(StoredAlbum.Artist.init(row:))
        }
    }
}

private extension StoredAlbum.Artist {
    init(row: Row) throws {
        try self.init(id: row.decode(forColumn: "artist_id"), name: row.decode(forColumn: "name"))
    }
}

private extension StoredAlbum.Recording {
    init(id: UUID, row: Row, credits: [StoredAlbum.Artist]) throws {
        try self.init(
            id: id, title: row.decode(forColumn: "title"),
            durationSeconds: row.decode(forColumn: "duration_seconds"), credits: credits,
            localTitle: row.decode(forColumn: "local_title")
        )
    }
}
