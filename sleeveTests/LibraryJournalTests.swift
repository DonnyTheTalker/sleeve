import Darwin
import Foundation
import GRDB
@testable import sleeve
import SQLite3
import Testing

final class LibraryJournalTests {
    private let package = URL.temporaryDirectory.appending(component: UUID().uuidString + ".library")
    private var database: URL { package.appending(component: "library.sqlite") }
    private let library: LibraryPackage.Descriptor
    private let album: StoredAlbum
    private let start = Date(timeIntervalSince1970: 100.125)

    init() async throws {
        let tracks = [1, 2].map { position in
            let recording = StoredAlbum.Recording(id: UUID(), title: "T\(position)", durationSeconds: nil, credits: [])
            return StoredAlbum.Track(disc: 1, position: position, recording: recording)
        }
        album = StoredAlbum(id: UUID(), title: "Side", year: nil, credits: [.init(id: UUID(), name: "Circuit")],
                            edition: .init(id: UUID(), title: nil, tracks: tracks))
        try await LibraryPackage.create(at: package)
        library = try await LibraryPackage.open(at: package)
        let setup = try await LibraryPackage.session(for: library, access: .init {}).writer
        try await AlbumStore(writer: setup).insert(album)
        try await RatingStore(writer: setup).setAlbumScore(.tierA, albumID: album.id, at: start)
        try setup.close()
    }

    deinit { try? FileManager.default.removeItem(at: package) }

    @Test(arguments: ["delete", "wal"])
    func cleanClosePersistsScoresOrderAndHistory(_ mode: String) async throws {
        let writer = try await openWriter(mode)
        let saved = try await editAndClose(writer)
        try await verifyReopen(mode, saved: saved)
    }

    @Test
    func liveWALReaderKeepsItsSnapshotAcrossWriterClose() async throws {
        let writer = try await openWriter("wal")
        let reader = try openPeer()
        let original = try await reader.writeWithoutTransaction { database in
            try database.beginTransaction(.deferred)
            return try Snapshot(database)
        }
        try #require(original.score == "A")
        try #require(original.changes.count == 1)
        let shared = try sidecar("-shm")
        let saved = try await editAndClose(writer)
        let surviving = try sidecar("-shm")
        #expect(surviving.st_dev == shared.st_dev)
        #expect(surviving.st_ino == shared.st_ino)
        #expect(try sidecar("-wal").st_size > 32)

        let held = try await reader.writeWithoutTransaction { database in
            try #require(database.isInsideTransaction)
            let snapshot = try Snapshot(database)
            try database.commit()
            return snapshot
        }
        #expect(held == original)
        let fresh = try await reader.read { try Snapshot($0) }
        #expect(fresh == saved)
        try reader.close()
        try await verifyReopen("wal", saved: saved)
    }

    @Test(arguments: ["delete", "wal"])
    func busyWriterLeavesNoPartialChangeAndRetrySavesOnce(_ mode: String) async throws {
        let writer = try await openWriter(mode)
        let peer = try openPeer()
        let original = try await peer.writeWithoutTransaction { database in
            try database.beginTransaction(.immediate)
            return try Snapshot(database)
        }
        let ratings = RatingStore(writer: writer)
        let error = await #expect(throws: DatabaseError.self) {
            try await ratings.setAlbumScore(.tierB, albumID: album.id, at: start.addingTimeInterval(1))
        }
        try #require(error?.resultCode == .SQLITE_BUSY)
        try await peer.writeWithoutTransaction { try $0.rollback() }
        try peer.close()
        let unchanged = try await writer.read { try Snapshot($0) }
        #expect(unchanged == original)
        let saved = try await editAndClose(writer)
        try await verifyReopen(mode, saved: saved)
    }
}

private extension LibraryJournalTests {
    struct Snapshot: Equatable, Sendable {
        let sessionID: UUID
        let score: String?
        let changes: [[DatabaseValue]]
        let order: [[DatabaseValue]]

        init(_ database: Database) throws {
            let session = try #require(try Row.fetchOne(database, sql: "SELECT id, grade FROM rating_session"))
            sessionID = try session.decode(forColumn: "id")
            score = try session.decode(forColumn: "grade")
            changes = try Row.fetchAll(database, sql: "SELECT * FROM grade_change ORDER BY id").map { $0.map(\.1) }
            order = try Row.fetchAll(database, sql: """
            SELECT * FROM rating_order JOIN recording_grade USING (recording_id) ORDER BY position
            """).map { $0.map(\.1) }
        }
    }

    func requireCleanPackage() throws {
        let entries = try FileManager.default.contentsOfDirectory(atPath: package.path)
        try #require(entries.sorted() == ["Backups", "Covers", "Portraits", "library.sqlite"])
    }

    func openWriter(_ mode: String) async throws -> DatabaseQueue {
        if mode == "wal" {
            let setup = try DatabaseQueue(path: database.path)
            let actual = try await setup.writeWithoutTransaction { database in
                try String.fetchOne(database, sql: "PRAGMA journal_mode=WAL")
            }
            try setup.close()
            try #require(actual == "wal")
        }
        try requireCleanPackage()
        let writer = try await LibraryPackage.session(for: library, access: .init {}).writer
        let actual = try await writer.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") }
        try #require(actual == mode)
        return writer
    }

    /// Only the private peer spans queue calls. It needs write access for SQLite's last-close cleanup.
    func openPeer() throws -> DatabaseQueue {
        var config = Configuration()
        config.allowsUnsafeTransactions = true
        config.prepareDatabase { database in
            var persist: Int32 = 0
            let result = sqlite3_file_control(database.sqliteConnection, "main", SQLITE_FCNTL_PERSIST_WAL, &persist)
            try #require(result == SQLITE_OK)
        }
        let uri = database.appending(queryItems: [URLQueryItem(name: "mode", value: "rw")])
        return try DatabaseQueue(path: uri.absoluteString, configuration: config)
    }

    func sidecar(_ suffix: String) throws -> stat {
        var info = stat()
        let result = lstat(database.path + suffix, &info)
        try #require(result == 0)
        try #require(info.st_mode & S_IFMT == S_IFREG)
        try #require(info.st_nlink == 1)
        return info
    }

    func editAndClose(_ writer: DatabaseQueue) async throws -> Snapshot {
        let store = RatingStore(writer: writer)
        try await store.setAlbumScore(.tierB, albumID: album.id, at: start.addingTimeInterval(1))
        for track in album.edition.tracks {
            try await store.setRecordingScore(.tierS, recordingID: track.recording.id, albumID: album.id,
                                              at: start.addingTimeInterval(Double(track.position + 1)))
        }
        try await store.setOrder([.init(disc: 1, position: 2), .init(disc: 1, position: 1)],
                                 for: .tierS, albumID: album.id)
        let saved = try await writer.read { try Snapshot($0) }
        try writer.close()
        #expect(saved.score == "B")
        #expect(saved.changes.count == 4)
        return saved
    }

    func verifyReopen(_ mode: String, saved: Snapshot) async throws {
        try requireCleanPackage()
        let before = try Data(contentsOf: database)
        let reopened = try await LibraryPackage.open(at: package)
        try #require(reopened == library)
        let queue = try await LibraryPackage.session(for: reopened, access: .init {}).writer
        let rating = try #require(try await RatingStore(writer: queue).rating(for: album.id))
        #expect(rating.sessionID == saved.sessionID)
        #expect(rating.startedAt == start)
        #expect(rating.score == .tierB)
        #expect(rating.tracks.map(\.score) == [.tierS, .tierS])
        #expect(rating.tracks.map(\.position) == [2, 1])
        #expect(rating.tracks.map(\.recordingID) == album.edition.tracks.reversed().map(\.recording.id))
        try await queue.read { database in
            let snapshot = try Snapshot(database)
            let journal = try String.fetchOne(database, sql: "PRAGMA journal_mode")
            let integrity = try String.fetchAll(database, sql: "PRAGMA integrity_check")
            let violation = try Row.fetchOne(database, sql: "PRAGMA foreign_key_check")
            #expect(snapshot == saved)
            #expect(journal == mode)
            #expect(integrity == ["ok"])
            #expect(violation == nil)
        }
        try queue.close()
        try requireCleanPackage()
        #expect(try Data(contentsOf: database) == before)
    }
}
