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
            try await store.setAlbumScore(.tierS, albumID: album.id, at: .now)
            for track in album.edition.tracks {
                try await store.setRecordingScore(.tierS, recordingID: track.recording.id, albumID: album.id, at: .now)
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
        #expect(rating.score == .tierS)
        #expect(rating.tracks.map(\.score) == [.tierS, .tierS])
        #expect(rating.tracks.map(\.position) == [2, 1])
        try queue.close()
    }

    @Test
    func artworkAndAlbumShareOneGrantInWALMode() async throws {
        let album = sampleAlbum()
        try await prepareClosedWAL(with: album)
        do {
            let session = try await bookmarks.session(for: library)
            let image = try ArtworkOriginal(data: sampleArtwork())
            let owner = ArtworkStore.Owner.cover(edition: album.edition.id, album: album.id)
            let empty = try await session.artwork.selection(for: owner)
            let saved = try await session.artwork.replace(empty, with: image)
            #expect(try await session.artwork.original(for: saved)?.data == image.data)
            #expect(try await AlbumStore(writer: session.writer).album(id: album.id) == album)
            #expect(access() == [library.url])
            try session.writer.close()
        }
        try await expectRelease()
        #expect(try await LibraryPackage.open(at: library.url) == library)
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
        try await RatingStore(writer: edit).setAlbumScore(.tierS, albumID: album.id, at: .now)
        try edit.close()
        #expect(try files.contentsOfDirectory(atPath: library.url.path).sorted() == entries)

        let verified = try #require(try await bookmarks.reopen(selection))
        let check = try await bookmarks.writer(for: verified)
        let journal = try await check.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") }
        #expect(journal == "wal")
        #expect(try await RatingStore(writer: check).rating(for: album.id)?.score == .tierS)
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

extension LibraryWriterTests {
    @Test(arguments: [false, true])
    func substitutionDuringRetractionStaysRecoverable(occupied: Bool) async throws {
        let session = try await bookmarks.session(for: library)
        defer { try? session.writer.close() }
        var storage = session.artwork.files
        let revision = UUID()
        let covers = library.url.appending(component: "Covers")
        let target = covers.appending(component: revision.uuidString)
        let first = Data([37, 1, 4])
        let second = Data([19, 8, 2])
        let staged = try storage.stage(ArtworkOriginal(data: sampleArtwork()), revision: revision)
        storage.synchronize = { _, _ in throw POSIXError(.ENOSPC) }
        let move = storage.move
        storage.move = { source, oldName, destination, newName in
            let retracting = source.url.lastPathComponent == "Covers"
            if retracting { try first.write(to: target, options: .atomic) }
            try move(source, oldName, destination, newName)
            if retracting, occupied { try second.write(to: target, options: .withoutOverwriting) }
        }

        let failure = #expect(throws: (any Error).self) { try storage.publish(staged, in: .cover) }
        staged.discard()
        #expect(try Data(contentsOf: target) == (occupied ? second : first))
        let entries = try files.contentsOfDirectory(atPath: covers.path)
        if occupied {
            #expect(entries.count == 2)
            let error = try #require(failure as? ArtworkFiles.RestorationFailure)
            #expect(error.primary as? POSIXError == POSIXError(.ENOSPC))
            #expect(error.restore as? POSIXError == POSIXError(.EEXIST))
            let recovered = library.url.appending(path: error.recoveryPath)
            #expect(recovered.deletingLastPathComponent().deletingLastPathComponent().path == covers.path)
            #expect(try Data(contentsOf: recovered) == first)
        } else {
            #expect(failure as? POSIXError == POSIXError(.ENOSPC))
            #expect(entries == [revision.uuidString])
        }
    }

    @Test(arguments: [false, true])
    func retargetDuringTrackInsertRollsBackAlbumWithoutCover(canonicalBookmark: Bool) async throws {
        let link = root.appending(component: "Shortcut")
        let other = root.appending(component: "Other")
        let copy = other.appending(component: library.url.lastPathComponent)
        try files.createDirectory(at: other, withIntermediateDirectories: false)
        try files.copyItem(at: library.url, to: copy)
        try files.createSymbolicLink(at: link, withDestinationURL: root)
        let linked = try await LibraryPackage.open(at: link.appending(component: library.url.lastPathComponent))
        let session = if canonicalBookmark {
            try await bookmarks.session(for: linked)
        } else {
            try await LibraryPackage.session(for: linked, access: .init {})
        }
        try await session.writer.write { database in
            database.add(function: DatabaseFunction("retarget", argumentCount: 0) { _ in
                try FileManager.default.removeItem(at: link)
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
                return nil
            })
            try database.execute(sql: """
            CREATE TEMP TRIGGER redirect AFTER INSERT ON track WHEN NEW.position = 1
            BEGIN SELECT retarget(); END;
            """)
        }

        var draft = ManualAlbumDraft(title: "Album", credits: [.init(id: UUID(), name: "Artist")])
        let applied = draft.apply(TrackPaste("First\nSecond"), to: draft.discs[0].id)
        try #require(applied)
        let album = try draft.makeAlbum()
        await #expect(throws: POSIXError(.ESTALE)) { try await session.artwork.insert(album, cover: nil) }
        try session.writer.close()
        #expect(try files.destinationOfSymbolicLink(atPath: link.path) == other.path)
        for location in [library.url, copy] {
            let opened = try await LibraryPackage.open(at: location)
            #expect(opened.id == library.id)
            let reopened = try await LibraryPackage.session(for: opened, access: .init {})
            defer { try? reopened.writer.close() }
            try await reopened.writer.read { (database: Database) throws in
                for table in ["album", "artist", "edition", "recording", "track", "rating_session"] {
                    #expect(try Int.fetchOne(database, sql: "SELECT count(*) FROM \(table)") == 0)
                }
            }
        }
    }

    @Test(arguments: ["Covers", "Portraits"])
    func unreadableFolderIsIsolated(_ folder: String) async throws {
        let album = sampleAlbum()
        let setup = try await bookmarks.writer(for: library)
        try await AlbumStore(writer: setup).insert(album)
        try await RatingStore(writer: setup).setAlbumScore(.tierA, albumID: album.id, at: .now)
        try setup.close()

        let url = library.url.appending(component: folder)
        let path = url.path
        try #require(chmod(path, folder == "Covers" ? 0o300 : 0o111) == 0)
        defer { #expect(chmod(path, 0o700) == 0) }
        #expect(throws: (any Error).self) { try self.files.contentsOfDirectory(atPath: path) }
        let opened = try await LibraryPackage.open(at: library.url)
        let writer = try await bookmarks.writer(for: opened)
        #expect(try await AlbumStore(writer: writer).album(id: album.id) == album)
        let ratings = RatingStore(writer: writer)
        #expect(try await ratings.rating(for: album.id)?.score == .tierA)
        try await ratings.setAlbumScore(.tierS, albumID: album.id, at: .now)
        try writer.close()

        let session = try await bookmarks.session(for: opened)
        defer { try? session.writer.close() }
        let shared = RatingStore(writer: session.writer)
        #expect(try await shared.rating(for: album.id)?.score == .tierS)
        try await shared.setAlbumScore(.tierA, albumID: album.id, at: .now)
        #expect(try await shared.rating(for: album.id)?.score == .tierA)
        let second = sampleAlbum()
        try await session.artwork.insert(second, cover: nil)
        #expect(try await AlbumStore(writer: session.writer).album(id: second.id) == second)

        let cover = ArtworkStore.Owner.cover(edition: album.edition.id, album: album.id)
        let portrait = ArtworkStore.Owner.portrait(artist: album.credits[0].id)
        let blocked = folder == "Covers" ? cover : portrait
        let available = folder == "Covers" ? portrait : cover
        let image = try ArtworkOriginal(data: sampleArtwork())
        await #expect(throws: LibraryPackage.OpenError.inaccessible) {
            try await session.artwork.selection(for: blocked)
        }
        let empty = try await session.artwork.selection(for: available)
        let saved = try await session.artwork.replace(empty, with: image)
        #expect(try await session.artwork.original(for: saved)?.data == image.data)
        if folder == "Covers" {
            let rejected = sampleAlbum()
            await #expect(throws: LibraryPackage.OpenError.inaccessible) {
                try await session.artwork.insert(rejected, cover: image)
            }
            #expect(try await AlbumStore(writer: session.writer).album(id: rejected.id) == nil)
        }
        try #require(chmod(path, 0o700) == 0)
        try await checkDeniedFolderIdentity(url, session: session, saved: saved)
        #expect(try await session.artwork.selection(for: available) == saved)
    }

    private func checkDeniedFolderIdentity(
        _ folder: URL, session: LibraryPackage.Session, saved: ArtworkStore.Selection
    ) async throws {
        let moved = root.appending(component: "Moved")
        try files.moveItem(at: folder, to: moved)
        defer { try? files.moveItem(at: moved, to: folder) }
        await #expect(throws: (any Error).self) { try await session.artwork.clear(saved) }
        try files.createSymbolicLink(at: folder, withDestinationURL: moved)
        defer { try? files.removeItem(at: folder) }
        await #expect(throws: (any Error).self) { try await session.artwork.clear(saved) }
    }
}
