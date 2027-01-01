import Foundation
import GRDB

extension Grade: DatabaseValueConvertible {}

struct RatingStore: Sendable {
    struct StaleRating: Error {}

    private enum StoreError: Error {
        case unknownTarget
        case invalidOrder
    }

    let writer: any DatabaseWriter

    func rating(for albumID: UUID) async throws -> AlbumRating? {
        try await snapshot(for: [albumID])[albumID]
    }

    func snapshot(for albumIDs: [UUID]) async throws -> [UUID: AlbumRating] {
        try await writer.read { database in
            var ratings: [UUID: AlbumRating] = [:]
            for albumID in albumIDs {
                guard let session = try Self.session(for: albumID, in: database) else { continue }
                let start: TimeInterval? = try session.decode(forColumn: "started_at")
                ratings[albumID] = try AlbumRating(
                    sessionID: session.decode(forColumn: "id"),
                    startedAt: start.map(Date.init(timeIntervalSince1970:)),
                    grade: session.decode(forColumn: "grade"),
                    tracks: Self.slots(for: albumID, in: database).map(\.track)
                )
            }
            return ratings
        }
    }

    func grade(for recordingID: UUID) async throws -> Grade? {
        try await writer.read { database in
            try Grade.fetchOne(database, sql: "SELECT grade FROM recording_grade WHERE recording_id = ?",
                               arguments: [recordingID])
        }
    }

    func setAlbumGrade(_ grade: Grade?, albumID: UUID, at date: Date) async throws {
        try await writer.write { database in
            guard let session = try Self.session(for: albumID, in: database) else { throw StoreError.unknownTarget }
            let old: Grade? = try session.decode(forColumn: "grade")
            guard old != grade else { return }
            let sessionID: UUID = try session.decode(forColumn: "id")
            try database.execute(sql: """
            UPDATE rating_session SET grade = ?, started_at = coalesce(started_at, ?) WHERE id = ?
            """, arguments: [grade, date.timeIntervalSince1970, sessionID])
            try Change(sessionID: sessionID, recordingID: nil, old: old, new: grade).insert(at: date, in: database)
        }
    }

    func setRecordingGrade(
        _ grade: Grade?,
        recordingID: UUID,
        albumID: UUID? = nil,
        insertionIndex: Int? = nil,
        expected: AlbumRating? = nil,
        at date: Date
    ) async throws {
        try await writer.write { database in
            let row = try Row.fetchOne(database, sql: """
            SELECT grade FROM recording LEFT JOIN recording_grade ON recording_id = recording.id
            WHERE recording.id = ?
            """, arguments: [recordingID])
            guard let row else { throw StoreError.unknownTarget }
            let old: Grade? = try row.decode(forColumn: "grade")
            let albums = try UUID.fetchAll(database, sql: """
            SELECT DISTINCT album_id FROM track JOIN edition ON edition.id = track.edition_id
            WHERE recording_id = ?
            """, arguments: [recordingID])
            let sessionID: UUID? = try albumID.map { album in
                guard albums.contains(album), let session = try Self.session(for: album, in: database) else {
                    throw StoreError.unknownTarget
                }
                return try session.decode(forColumn: "id")
            }
            if let expected {
                guard let albumID, let sessionID else { throw StoreError.unknownTarget }
                try Self.validate(expected, sessionID: sessionID, slots: Self.slots(for: albumID, in: database))
            }
            if insertionIndex != nil, albumID == nil || grade == nil || grade == old {
                throw StoreError.invalidOrder
            }
            guard old != grade else { return }
            try Self.update(grade, for: recordingID, in: database)
            for album in albums {
                let index = album == albumID ? insertionIndex : nil
                try Self.move(recordingID, in: album, to: index, database: database)
            }
            if let sessionID {
                try database.execute(sql: """
                UPDATE rating_session SET started_at = ? WHERE id = ? AND started_at IS NULL
                """, arguments: [date.timeIntervalSince1970, sessionID])
            }
            try Change(sessionID: sessionID, recordingID: recordingID, old: old, new: grade)
                .insert(at: date, in: database)
        }
    }

    func setOrder(
        _ positions: [AlbumRating.Position],
        for grade: Grade,
        albumID: UUID,
        expected: AlbumRating? = nil
    ) async throws {
        try await writer.write { database in
            guard let session = try Self.session(for: albumID, in: database) else { throw StoreError.unknownTarget }
            var slots = try Self.slots(for: albumID, in: database)
            if let expected {
                try Self.validate(expected, sessionID: session.decode(forColumn: "id"), slots: slots)
            }
            let indices = slots.indices.filter { slots[$0].track.grade == grade }
            guard positions.count == indices.count else { throw StoreError.invalidOrder }
            var tier: [AlbumRating.Position: Slot] = [:]
            for index in indices {
                let track = slots[index].track
                tier[.init(disc: track.disc, position: track.position)] = slots[index]
            }
            for (index, position) in zip(indices, positions) {
                guard let slot = tier.removeValue(forKey: position) else { throw StoreError.invalidOrder }
                slots[index] = slot
            }
            try Self.save(slots, for: albumID, in: database)
        }
    }

    private static func validate(_ expected: AlbumRating, sessionID: UUID, slots: [Slot]) throws {
        guard expected.sessionID == sessionID, expected.tracks == slots.map(\.track) else { throw StaleRating() }
    }

    private static func session(for albumID: UUID, in database: Database) throws -> Row? {
        try Row.fetchOne(database, sql: "SELECT id, started_at, grade FROM rating_session WHERE album_id = ?",
                         arguments: [albumID])
    }

    private static func update(_ grade: Grade?, for recordingID: UUID, in database: Database) throws {
        if let grade {
            try database.execute(sql: """
            INSERT INTO recording_grade (recording_id, grade) VALUES (?, ?)
            ON CONFLICT(recording_id) DO UPDATE SET grade = excluded.grade
            """, arguments: [recordingID, grade])
        } else {
            try database.execute(sql: "DELETE FROM recording_grade WHERE recording_id = ?", arguments: [recordingID])
        }
    }

    private struct Change {
        let sessionID: UUID?
        let recordingID: UUID?
        let old: Grade?
        let new: Grade?

        func insert(at date: Date, in database: Database) throws {
            try database.execute(sql: """
            INSERT INTO grade_change
                (action_id, format_version, changed_at, session_id, recording_id, old_grade, new_grade)
            VALUES (?, 1, ?, ?, ?, ?, ?)
            """, arguments: [UUID(), date.timeIntervalSince1970, sessionID, recordingID, old, new])
        }
    }

    private struct Slot {
        let track: AlbumRating.Track
        let occurrence: Int
    }

    private static func slots(for albumID: UUID, in database: Database) throws -> [Slot] {
        // Number repeated recordings in disc order before applying the listener's manual order.
        let rows = try Row.fetchAll(database, sql: """
        WITH slots AS (
            SELECT album_id, recording_id, disc, position,
                   row_number() OVER (PARTITION BY recording_id ORDER BY disc, position) AS occurrence
            FROM edition JOIN track ON track.edition_id = edition.id WHERE album_id = ?
        )
        SELECT slots.disc, slots.position, slots.recording_id, slots.occurrence, grade
        FROM slots LEFT JOIN recording_grade USING (recording_id)
        LEFT JOIN rating_order USING (album_id, recording_id, occurrence)
        ORDER BY coalesce(instr('SABCD', grade), 6), rating_order.position, slots.disc, slots.position
        """, arguments: [albumID])
        return try rows.map { row in
            let track = try AlbumRating.Track(
                disc: row.decode(forColumn: "disc"), position: row.decode(forColumn: "position"),
                recordingID: row.decode(forColumn: "recording_id"), grade: row.decode(forColumn: "grade")
            )
            return try Slot(track: track, occurrence: row.decode(forColumn: "occurrence"))
        }
    }

    private static func move(_ recordingID: UUID, in albumID: UUID, to index: Int?, database: Database) throws {
        var slots = try slots(for: albumID, in: database)
        let moving = slots.filter { $0.track.recordingID == recordingID }.sorted { $0.occurrence < $1.occurrence }
        slots.removeAll { $0.track.recordingID == recordingID }
        if let index {
            let tier = slots.indices.filter { slots[$0].track.grade == moving.first?.track.grade }
            guard (0 ... tier.count).contains(index) else { throw StoreError.invalidOrder }
            slots.insert(contentsOf: moving, at: index == tier.count ? slots.endIndex : tier[index])
        } else {
            slots.append(contentsOf: moving)
        }
        try save(slots, for: albumID, in: database)
    }

    private static func save(_ slots: [Slot], for albumID: UUID, in database: Database) throws {
        // Replace this album's sequence together so swaps never collide on unique positions.
        try database.execute(sql: "DELETE FROM rating_order WHERE album_id = ?", arguments: [albumID])
        let insert = try database.makeStatement(sql: """
        INSERT INTO rating_order (album_id, recording_id, occurrence, position) VALUES (?, ?, ?, ?)
        """)
        var position = 0
        for slot in slots where slot.track.grade != nil {
            position += 1
            try insert.execute(arguments: [albumID, slot.track.recordingID, slot.occurrence, position])
        }
    }
}
