import Foundation
import GRDB
@testable import sleeve
import Testing

final class RatingSchemaTests {
    private let package: URL
    private let queue: DatabaseQueue
    private let repeated = StoredAlbum.Recording(id: UUID(), title: "Loop", durationSeconds: nil, credits: [])
    private let middle = StoredAlbum.Recording(id: UUID(), title: "Bridge", durationSeconds: nil, credits: [])

    init() async throws {
        package = URL.temporaryDirectory.appending(component: UUID().uuidString + ".library")
        try await LibraryPackage.create(at: package)
        queue = try DatabaseQueue(path: package.appending(component: "library.sqlite").path)
    }

    deinit {
        try? queue.close()
        try? FileManager.default.removeItem(at: package)
    }

    private func albumWithInheritedScores() async throws -> StoredAlbum {
        let unrated = StoredAlbum.Recording(id: UUID(), title: "Break", durationSeconds: nil, credits: [])
        try await queue.write { [repeated, middle] database in
            for recording in [repeated, middle] {
                try database.execute(sql: "INSERT INTO recording (id, title) VALUES (?, ?)",
                                     arguments: [recording.id, recording.title])
                try database.execute(sql: "INSERT INTO recording_grade VALUES (?, 'A')", arguments: [recording.id])
            }
            try database.execute(sql: """
            INSERT INTO grade_change (action_id, format_version, changed_at, recording_id, new_grade)
            SELECT randomblob(16), 1, 10, recording_id, grade FROM recording_grade
            """)
        }
        let tracks: [StoredAlbum.Track] = [.init(disc: 2, position: 1, recording: repeated),
                                           .init(disc: 1, position: 4, recording: middle),
                                           .init(disc: 1, position: 1, recording: repeated),
                                           .init(disc: 1, position: 2, recording: unrated)]
        let edition = StoredAlbum.Edition(id: UUID(), title: nil, tracks: tracks)
        return StoredAlbum(id: UUID(), title: "Set", year: nil,
                           credits: [.init(id: UUID(), name: "Artist")], edition: edition)
    }

    @Test
    func inheritsOnlyScoredOccurrencesInDiscOrderWithoutStartingSession() async throws {
        let album = try await albumWithInheritedScores()
        try await AlbumStore(writer: queue).insert(album)
        try await queue.read { [repeated, middle] database in
            let sessionID = try UUID.fetchOne(database, sql: """
            SELECT id FROM rating_session WHERE album_id = ? AND started_at IS NULL AND grade IS NULL
            """, arguments: [album.id])
            #expect(sessionID != nil)
            let rows = try Row.fetchAll(database, sql: "SELECT * FROM rating_order ORDER BY position")
            #expect(rows.map { $0["recording_id"] as UUID } == [repeated.id, middle.id, repeated.id])
            #expect(rows.map { $0["occurrence"] as Int } == [1, 1, 2])
            #expect(rows.map { $0["position"] as Int } == [1, 2, 3])
            #expect(try Int.fetchOne(database, sql: "SELECT count(*) FROM grade_change") == 2)
        }
        try queue.close()
        _ = try await LibraryPackage.open(at: package)
    }

    @Test
    func failedOrderInsertRollsBackAlbumAndSession() async throws {
        let album = try await albumWithInheritedScores()
        try await queue.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_order BEFORE INSERT ON rating_order
            BEGIN SELECT RAISE(ABORT, 'Order unavailable'); END
            """)
        }
        let store = AlbumStore(writer: queue)
        let error = await #expect(throws: DatabaseError.self) { try await store.insert(album) }
        #expect(error?.extendedResultCode == .SQLITE_CONSTRAINT_TRIGGER)
        try await queue.read { (database: Database) throws in
            #expect(try Int.fetchOne(database, sql: "SELECT count(*) FROM album") == 0)
            #expect(try Int.fetchOne(database, sql: "SELECT count(*) FROM rating_session") == 0)
            #expect(try Int.fetchOne(database, sql: "SELECT count(*) FROM recording_grade") == 2)
        }
    }
}
