import Foundation
import GRDB
@testable import sleeve
import Synchronization
import Testing

final class LibraryWriterTests {
    private let files = FileManager.default
    private let root = URL.temporaryDirectory.appending(component: "? # % \(UUID())", directoryHint: .isDirectory)
    private let bookmarks: LibraryBookmarks
    private let library: LibraryPackage.Descriptor
    private var database: URL { library.url.appending(component: "library.sqlite") }
    private let access: @Sendable () -> [URL]

    init() async throws {
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        let access = Mutex<[URL]>([])
        self.access = { access.withLock { $0 } }
        bookmarks = LibraryBookmarks(
            file: root.appending(component: "selection.plist"),
            musicDirectory: root.appending(component: "Music"),
            make: { try JSONEncoder().encode($0) },
            resolve: { try (JSONDecoder().decode(URL.self, from: $0), false) },
            beginAccess: { url in
                access.withLock { $0.append(url) }
                return { access.withLock { $0.append(url) } }
            }
        )
        library = try await bookmarks.select(root, creating: true, expectedID: nil)
        try #require(access.withLock { $0 } == [root, root])
        access.withLock { $0.removeAll() }
    }

    deinit {
        try? files.removeItem(at: root)
    }

    private func sampleAlbum() -> StoredAlbum {
        let tracks = [1, 2].map { position in
            let recording = StoredAlbum.Recording(id: UUID(), title: "T\(position)", durationSeconds: nil, credits: [])
            return StoredAlbum.Track(disc: 1, position: position, recording: recording)
        }
        return StoredAlbum(id: UUID(), title: "Side", year: nil, credits: [.init(id: UUID(), name: "Circuit")],
                           edition: .init(id: UUID(), title: nil, tracks: tracks))
    }

    @Test
    func savedPackageGrantCoversWritesAndReopen() async throws {
        let album = sampleAlbum()
        do {
            let queue = try await bookmarks.writer(for: library)
            let access = access
            let url = library.url
            try await queue.read { database in
                #expect(access() == [url])
                let trusted = try Int.fetchOne(database, sql: "PRAGMA trusted_schema")
                let journal = try String.fetchOne(database, sql: "PRAGMA journal_mode")
                #expect(trusted == 0)
                #expect(journal == "delete")
            }
            try await AlbumStore(writer: queue).insert(album)
            let store = RatingStore(writer: queue)
            try await store.setAlbumGrade(.tierS, albumID: album.id, at: .now)
            for track in album.edition.tracks {
                try await store.setRecordingGrade(.tierS, recordingID: track.recording.id, albumID: album.id, at: .now)
            }
            try await store.setOrder([.init(disc: 1, position: 2), .init(disc: 1, position: 1)],
                                     for: .tierS, albumID: album.id)
            #expect(access() == [url])
            try queue.close()
        }
        try await expectRelease()
        let selection = try #require(try await bookmarks.load())
        let opened = try #require(try await bookmarks.reopen(selection))
        let queue = try await bookmarks.writer(for: opened)
        let rating = try #require(try await RatingStore(writer: queue).rating(for: album.id))
        #expect(rating.grade == .tierS)
        #expect(rating.tracks.map(\.grade) == [.tierS, .tierS])
        #expect(rating.tracks.map(\.position) == [2, 1])
        try queue.close()
    }

    private func prepareClosedWAL(with album: StoredAlbum) async throws {
        let setup = try DatabaseQueue(path: database.path)
        try await AlbumStore(writer: setup).insert(album)
        let mode = try await setup.writeWithoutTransaction { try String.fetchOne($0, sql: "PRAGMA journal_mode=WAL") }
        try setup.close()
        try #require(mode == "wal")
    }

    @Test
    func browsingAndEditingPreserveClosedWAL() async throws {
        let album = sampleAlbum()
        try await prepareClosedWAL(with: album)
        let before = try Data(contentsOf: database)
        let entries = ["Backups", "Covers", "Portraits", "library.sqlite"]
        try #require(try files.contentsOfDirectory(atPath: library.url.path).sorted() == entries)

        let browse = try await bookmarks.writer(for: library)
        let albums = AlbumStore(writer: browse)
        #expect(try await albums.summaries().map(\.id) == [album.id])
        try albums.writer.close()
        #expect(try Data(contentsOf: database) == before)
        #expect(try files.contentsOfDirectory(atPath: library.url.path).sorted() == entries)

        let selection = try #require(try await bookmarks.load())
        let reopened = try #require(try await bookmarks.reopen(selection))
        let edit = try await bookmarks.writer(for: reopened)
        try await RatingStore(writer: edit).setAlbumGrade(.tierS, albumID: album.id, at: .now)
        try edit.close()
        #expect(try files.contentsOfDirectory(atPath: library.url.path).sorted() == entries)

        let verified = try #require(try await bookmarks.reopen(selection))
        let check = try await bookmarks.writer(for: verified)
        let journal = try await check.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") }
        #expect(journal == "wal")
        #expect(try await RatingStore(writer: check).rating(for: album.id)?.grade == .tierS)
        try check.close()
        #expect(try files.contentsOfDirectory(atPath: library.url.path).sorted() == entries)
    }

    @Test(arguments: ["-wal", "-shm"])
    func rejectsPreexistingEmptyOrLinkedSidecars(_ suffix: String) async throws {
        try await prepareClosedWAL(with: sampleAlbum())
        let before = try Data(contentsOf: database)
        let sidecar = library.url.appending(component: "library.sqlite" + suffix)
        try Data().write(to: sidecar)
        await #expect(throws: LibraryPackage.OpenError.invalidPackage) { try await bookmarks.writer(for: library) }
        #expect(try Data(contentsOf: sidecar).isEmpty)

        let outside = root.appending(component: "Marker")
        try files.moveItem(at: sidecar, to: outside)
        try files.createSymbolicLink(at: sidecar, withDestinationURL: outside)
        await #expect(throws: LibraryPackage.OpenError.invalidPackage) { try await bookmarks.writer(for: library) }
        #expect(try files.destinationOfSymbolicLink(atPath: sidecar.path) == outside.path)
        #expect(try Data(contentsOf: outside).isEmpty)
        #expect(try Data(contentsOf: database) == before)
    }

    @Test
    func pendingWriteKeepsGrantAfterCallerDropsQueue() async throws {
        let resume = DispatchSemaphore(value: 0)
        let access = access
        let url = library.url
        do {
            let queue = try await bookmarks.writer(for: library)
            queue.asyncWriteWithoutTransaction { database in
                #expect(resume.wait(timeout: .now() + 2) == .success)
                #expect(access() == [url])
                do {
                    try database.execute(sql: "INSERT INTO artist VALUES (randomblob(16), 'Circuit')")
                } catch {
                    Issue.record(error)
                }
            }
        }
        resume.signal()
        try await expectRelease()
    }

    private func expectRelease() async throws {
        // GRDB's dispatch queue can release its connection asynchronously.
        let deadline = ContinuousClock.now + .seconds(2)
        while access().count == 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(access() == [library.url, library.url])
    }

    @Test
    func missingDatabaseIsNotRecreated() async throws {
        try files.removeItem(at: database)
        await #expect(throws: LibraryPackage.OpenError.invalidPackage) { try await bookmarks.writer(for: library) }
        #expect(!files.fileExists(atPath: database.path))
        #expect(access() == [library.url, library.url])
    }

    @Test
    func refusesBookmarkForCopyWithSameIdentity() async throws {
        let copy = root.appending(component: "Copy.library", directoryHint: .isDirectory)
        try files.copyItem(at: library.url, to: copy)
        var moved = bookmarks
        moved.resolve = { _ in (copy, false) }
        await #expect(throws: LibraryBookmarks.Failure.differentLibrary) { try await moved.writer(for: library) }
        #expect(access() == [copy, copy])
    }

    @Test
    func refusesTrashAndDeniedScope() async {
        var storage = bookmarks
        storage.trash.relationship = { _ in .contains }
        await #expect(throws: LibraryBookmarks.Failure.inTrash) { try await storage.writer(for: library) }
        storage = bookmarks
        storage.beginAccess = { _ in nil }
        await #expect(throws: LibraryPackage.OpenError.inaccessible) { try await storage.writer(for: library) }
        #expect(access() == [library.url, library.url])
    }

    @Test(arguments: [("UPDATE library_metadata SET library_id=zeroblob(16)", LibraryPackage.OpenError.invalidPackage),
                      ("DROP TABLE track", LibraryPackage.OpenError.damagedDatabase)])
    func refusesChangedDatabaseWithoutTouchingIt(_ change: String, error: LibraryPackage.OpenError) async throws {
        let queue = try DatabaseQueue(path: database.path)
        try await queue.write { try $0.execute(sql: change) }
        try queue.close()
        let before = try Data(contentsOf: database)
        await #expect(throws: error) { try await bookmarks.writer(for: library) }
        #expect(try Data(contentsOf: database) == before)
        #expect(access() == [library.url, library.url])
    }

    @Test(arguments: ["-journal", "-wal", "-shm"])
    func refusesPendingJournalBeforeOpeningWritableConnection(_ suffix: String) async throws {
        let journal = library.url.appending(component: "library.sqlite" + suffix)
        try Data([42]).write(to: journal)
        await #expect(throws: LibraryPackage.OpenError.invalidPackage) { try await bookmarks.writer(for: library) }
        #expect(try Data(contentsOf: journal) == Data([42]))
        #expect(access() == [library.url, library.url])
    }
}
