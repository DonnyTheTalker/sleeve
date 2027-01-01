import Foundation
import GRDB
@testable import sleeve
import Testing

final class ArtworkStoreTests {
    private let files = FileManager.default
    private let root: URL
    private let package: URL
    private let session: LibraryPackage.Session
    private let album: StoredAlbum
    private let image: ArtworkOriginal

    private var store: ArtworkStore { session.artwork }
    private var cover: ArtworkStore.Owner { .cover(edition: album.edition.id, album: album.id) }
    private var portrait: ArtworkStore.Owner { .portrait(artist: album.credits[0].id) }
    private var covers: URL { package.appending(component: "Covers") }

    init() async throws {
        root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        package = root.appending(component: "Test % #1.library")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        try await LibraryPackage.create(at: package)
        session = try await Self.open(package)
        let source = root.appending(component: "Source")
        try sampleArtwork().write(to: source)
        image = try await ArtworkOriginal.read(from: source)
        try files.removeItem(at: source)
        album = Self.makeAlbum()
    }

    deinit {
        try? session.writer.close()
        try? files.removeItem(at: root)
    }

    private static func open(_ package: URL) async throws -> LibraryPackage.Session {
        let library = try await LibraryPackage.open(at: package)
        return try await LibraryPackage.session(for: library, access: .init {})
    }

    private static func makeAlbum(artistID: UUID = UUID()) -> StoredAlbum {
        let artist = StoredAlbum.Artist(id: artistID, name: "Synthetic")
        let recording = StoredAlbum.Recording(id: UUID(), title: "Test", durationSeconds: nil, credits: [artist])
        let tracks = [1, 2].map { StoredAlbum.Track(disc: 1, position: $0, recording: recording) }
        return StoredAlbum(id: UUID(), title: "Album", year: nil, credits: [artist],
                           edition: .init(id: UUID(), title: nil, tracks: tracks))
    }

    @Test(arguments: ["edition_cover", "artist_portrait"], ["digest = zeroblob(31)", "revision = x'00'"])
    func validatesArtworkReferences(_ table: String, assignment: String) async throws {
        try await store.insert(album, cover: image)
        let photo = try await store.selection(for: portrait)
        try await store.replace(photo, with: image)
        let writer = session.writer
        let bad = "UPDATE \(table) SET \(assignment)"
        await #expect(throws: DatabaseError.self) {
            try await writer.write { try $0.execute(sql: "INSERT INTO \(table) SELECT * FROM \(table)") }
        }
        await #expect(throws: DatabaseError.self) {
            try await writer.write { try $0.execute(sql: bad) }
        }
        try await writer.write { try $0.execute(sql: "PRAGMA ignore_check_constraints = ON; \(bad)") }
        try writer.close()
        let database = package.appending(component: "library.sqlite")
        let before = try Data(contentsOf: database)
        await #expect(throws: LibraryPackage.OpenError.damagedDatabase) { try await LibraryPackage.open(at: package) }
        #expect(try Data(contentsOf: database) == before)
    }

    @Test
    func portableOriginalsAndIndependentOwners() async throws {
        try await store.insert(album, cover: image)
        let photo = try await store.selection(for: portrait)
        let first = try await store.replace(photo, with: ArtworkOriginal(data: sampleArtwork(0.6)))
        let changed = try ArtworkOriginal(data: sampleArtwork(0.9))
        let saved = try await store.replace(first, with: changed)
        let second = Self.makeAlbum(artistID: album.credits[0].id)
        try await store.insert(second, cover: nil)
        let other = try await store.selection(for: .cover(edition: second.edition.id, album: second.id))
        #expect(!other.hasOriginal)
        #expect(try await store.selection(for: portrait) == saved)
        let namesake = Self.makeAlbum()
        try await store.insert(namesake, cover: nil)
        let separate = try await store.selection(for: .portrait(artist: namesake.credits[0].id))
        #expect(!separate.hasOriginal)
        let wrong = ArtworkStore.Owner.cover(edition: album.edition.id, album: second.id)
        await #expect(throws: ArtworkStore.Failure.stale) { try await self.store.selection(for: wrong) }
        try session.writer.close()
        let moved = root.appending(path: "Other/Moved.library")
        try files.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: false)
        try files.copyItem(at: package, to: moved)
        let reopened = try await Self.open(moved)
        defer { try? reopened.writer.close() }
        for (owner, expected) in [(cover, image), (portrait, changed)] {
            let item = try await reopened.artwork.selection(for: owner)
            #expect(try await reopened.artwork.original(for: item)?.data == expected.data)
        }
        await #expect(throws: ArtworkStore.Failure.stale) { try await reopened.artwork.clear(saved) }
    }

    @Test
    func replaceAndClearLeaveOriginalAndRatingsUntouched() async throws {
        try await store.insert(album, cover: image)
        let ratings = RatingStore(writer: session.writer)
        let recording = album.edition.tracks[0].recording
        try await ratings.setAlbumScore(.tierA, albumID: album.id, at: .now)
        try await ratings.setRecordingScore(.tierS, recordingID: recording.id, albumID: album.id, at: .now)
        try await ratings.setOrder([.init(disc: 1, position: 2), .init(disc: 1, position: 1)],
                                   for: .tierS, albumID: album.id)
        let before = try await ratings.rating(for: album.id)
        let original = try await store.selection(for: cover)
        let key = try #require(original.revision)
        let replacement = try ArtworkOriginal(data: sampleArtwork(0.9))
        let updated = try await store.replace(original, with: replacement)
        #expect(try await store.original(for: updated)?.data == replacement.data)
        #expect(try Data(contentsOf: covers.appending(component: key.uuidString)) == image.data)
        await #expect(throws: ArtworkStore.Failure.stale) { try await self.store.clear(original) }
        let cleared = try await store.clear(updated)
        #expect(!cleared.hasOriginal)
        try session.writer.close()
        let reopened = try await Self.open(package)
        defer { try? reopened.writer.close() }
        let current = try await reopened.artwork.selection(for: cover)
        #expect(current.revision == cleared.revision)
        #expect(try await reopened.artwork.original(for: current) == nil)
        #expect(try await RatingStore(writer: reopened.writer).rating(for: album.id) == before)
        let changes = try await reopened.writer.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM grade_change") }
        #expect(changes == 2)
    }

    @Test
    func oneConcurrentChoiceWinsAndClearDoesNotReviveOldToken() async throws {
        try await store.insert(album, cover: nil)
        let first = try await store.selection(for: portrait)
        let wins = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0 ..< 4 {
                group.addTask { [store, image] in
                    do {
                        _ = try await store.replace(first, with: image)
                        return 1
                    } catch ArtworkStore.Failure.stale { return 0 }
                }
            }
            return try await group.reduce(0, +)
        }
        #expect(wins == 1)
        let selected = try await store.selection(for: portrait)
        _ = try await store.clear(selected)
        await #expect(throws: ArtworkStore.Failure.stale) { try await self.store.replace(first, with: self.image) }
        #expect(try files.contentsOfDirectory(atPath: package.appending(component: "Portraits").path).count == 1)
    }

    @Test
    func cancelledInsertNeverPublishes() async throws {
        let task = Task { [album, store, image] in
            withUnsafeCurrentTask { $0?.cancel() }
            try await store.insert(album, cover: image)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await AlbumStore(writer: session.writer).summaries().isEmpty)
        #expect(try files.contentsOfDirectory(atPath: covers.path).isEmpty)
    }

    @Test
    func deferredCommitFailureCannotExposePartialAlbum() async throws {
        try await session.writer.write { database in
            try database.execute(sql: """
            CREATE TEMP TABLE parent (id INTEGER PRIMARY KEY);
            CREATE TEMP TABLE child (id INTEGER REFERENCES parent(id) DEFERRABLE INITIALLY DEFERRED);
            CREATE TEMP TRIGGER fail_commit AFTER INSERT ON edition_cover
            BEGIN INSERT INTO child VALUES (1); END;
            """)
        }
        let failure = await #expect(throws: DatabaseError.self) {
            try await self.store.insert(self.album, cover: self.image)
        }
        #expect(failure?.extendedResultCode == .SQLITE_CONSTRAINT_FOREIGNKEY)
        #expect(try files.contentsOfDirectory(atPath: covers.path).count == 1)
        try session.writer.close()
        let reopened = try await Self.open(package)
        defer { try? reopened.writer.close() }
        try await reopened.writer.read { (database: Database) throws in
            for table in ["album", "artist", "edition", "edition_cover", "recording", "track", "rating_session"] {
                #expect(try Int.fetchOne(database, sql: "SELECT count(*) FROM \(table)") == 0)
            }
        }
        try await reopened.artwork.insert(album, cover: image)
        #expect(try files.contentsOfDirectory(atPath: covers.path).count == 2)
    }

    @Test(arguments: ["missing", "corrupt", "swapped", "symlink", "hardlink", "fifo"])
    func badIndividualFileKeepsSelectionAndAlbum(_ kind: String) async throws {
        try await store.insert(album, cover: image)
        let item = try await store.selection(for: cover)
        let key = try #require(item.revision)
        let path = covers.appending(component: key.uuidString)
        let outside = root.appending(component: "Outside")
        try files.moveItem(at: path, to: outside)
        switch kind {
        case "corrupt": try Data([0]).write(to: path)
        case "swapped": try sampleArtwork(0.8).write(to: path)
        case "symlink": try files.createSymbolicLink(at: path, withDestinationURL: outside)
        case "hardlink": try files.linkItem(at: outside, to: path)
        case "fifo": try #require(mkfifo(path.path, 0o600) == 0)
        default: break
        }
        try session.writer.close()
        let reopened = try await Self.open(package)
        defer { try? reopened.writer.close() }
        let selected = try await reopened.artwork.selection(for: cover)
        #expect(selected.hasOriginal)
        #expect(try await reopened.artwork.original(for: selected) == nil)
        #expect(try await reopened.artwork.selection(for: cover) == selected)
        #expect(try await AlbumStore(writer: reopened.writer).album(id: album.id) == album)
        #expect(try Data(contentsOf: outside) == image.data)
    }

    @Test(arguments: [true, false])
    func refusesSubstitutedArtworkDirectory(useLink: Bool) async throws {
        try await store.insert(album, cover: nil)
        let item = try await store.selection(for: cover)
        let moved = root.appending(component: "Moved")
        try files.moveItem(at: covers, to: moved)
        if useLink {
            try files.createSymbolicLink(at: covers, withDestinationURL: moved)
        } else {
            try files.createDirectory(at: covers, withIntermediateDirectories: false)
        }
        await #expect(throws: (any Error).self) { try await self.store.replace(item, with: self.image) }
        #expect(try files.contentsOfDirectory(atPath: moved.path).isEmpty)
        #expect(try files.contentsOfDirectory(atPath: covers.path).isEmpty)
        try files.removeItem(at: covers)
        try files.moveItem(at: moved, to: covers)
        #expect(try await store.selection(for: cover) == item)
    }
}

extension ArtworkStoreTests {
    @Test
    func linkedParentKeepsPhysicalPackageIdentity() async throws {
        try session.writer.close()
        let link = root.appending(component: "Link")
        try files.createSymbolicLink(at: link, withDestinationURL: root)
        let linked = link.appending(component: package.lastPathComponent)
        let opened = try await Self.open(linked)
        try await opened.artwork.insert(album, cover: nil)
        let empty = try await opened.artwork.selection(for: cover)
        let saved = try await opened.artwork.replace(empty, with: image)
        #expect(try await opened.artwork.original(for: saved)?.data == image.data)
        try await RatingStore(writer: opened.writer).setAlbumScore(.tierA, albumID: album.id, at: .now)

        let other = root.appending(component: "Other")
        try files.createDirectory(at: other, withIntermediateDirectories: false)
        let copy = other.appending(component: package.lastPathComponent)
        try files.copyItem(at: package, to: copy)
        try files.removeItem(at: link)
        try files.createSymbolicLink(at: link, withDestinationURL: other)
        await #expect(throws: (any Error).self) { try await opened.artwork.replace(saved, with: self.image) }
        try opened.writer.close()
        for location in [package, copy] {
            let reopened = try await Self.open(location)
            defer { try? reopened.writer.close() }
            let current = try await reopened.artwork.selection(for: cover)
            #expect(current.revision == saved.revision)
            #expect(try await reopened.artwork.original(for: current)?.data == image.data)
            #expect(try await RatingStore(writer: reopened.writer).rating(for: album.id)?.score == .tierA)
        }
    }

    @Test(arguments: ["truncate", "overwrite", "substitute"], [false, true])
    func changedBytesAtDirectorySyncRollBackReplacement(_ change: String, failSync: Bool) async throws {
        try await store.insert(album, cover: image)
        let original = try await store.selection(for: cover)
        let name = try #require(original.revision?.uuidString)
        let replacement = try ArtworkOriginal(data: sampleArtwork(0.9))
        var storage = store.files
        let synchronize = storage.synchronize
        storage.synchronize = { [covers] descriptor, target in
            if target == .directory {
                let entries = try FileManager.default.contentsOfDirectory(atPath: covers.path)
                let newName = try #require(entries.first { $0 != name })
                let path = covers.appending(component: newName)
                if change == "substitute" {
                    try replacement.data.write(to: path, options: .atomic)
                } else {
                    let file = try FileHandle(forWritingTo: path)
                    if change == "truncate" {
                        try file.truncate(atOffset: 1)
                    } else {
                        try file.write(contentsOf: Data([replacement.data[0] ^ 1]))
                    }
                    try file.close()
                }
                if failSync { throw POSIXError(.ENOSPC) }
            }
            try synchronize(descriptor, target)
        }
        let attempt = ArtworkStore(writer: session.writer, libraryID: store.libraryID, files: storage)
        let previous = try await attempt.selection(for: cover)
        let error = POSIXError(failSync ? .ENOSPC : .ESTALE)
        await #expect(throws: error) { try await attempt.replace(previous, with: replacement) }
        #expect(try await attempt.selection(for: cover) == previous)
        #expect(try await attempt.original(for: previous)?.data == image.data)
        let entries = try files.contentsOfDirectory(atPath: covers.path)
        let changed = try #require(entries.first { $0 != name })
        let bytes = try Data(contentsOf: covers.appending(component: changed))
        #expect(bytes.count == (change == "truncate" ? 1 : replacement.data.count))
        #expect((bytes == replacement.data) == (change == "substitute"))
    }

    @Test(arguments: [ArtworkFiles.SyncTarget.file, .directory])
    func failedSyncKeepsPreviousCover(_ failure: ArtworkFiles.SyncTarget) async throws {
        try await store.insert(album, cover: image)
        var storage = store.files
        let synchronize = storage.synchronize
        storage.synchronize = { descriptor, target in
            if target == failure { throw POSIXError(.ENOSPC) }
            try synchronize(descriptor, target)
        }
        let attempt = ArtworkStore(writer: session.writer, libraryID: store.libraryID, files: storage)
        let previous = try await attempt.selection(for: cover)
        let replacement = try ArtworkOriginal(data: sampleArtwork(0.9))
        await #expect(throws: POSIXError(.ENOSPC)) { try await attempt.replace(previous, with: replacement) }
        #expect(try await attempt.selection(for: cover) == previous)
        #expect(try await attempt.original(for: previous)?.data == image.data)
        let name = try #require(previous.revision?.uuidString)
        #expect(try files.contentsOfDirectory(atPath: covers.path) == [name])
    }

    @Test(arguments: [true, false])
    func publicationNeverClobbersAnExistingName(useLink: Bool) throws {
        let revision = UUID()
        let occupied = covers.appending(component: revision.uuidString)
        let sentinel = root.appending(component: "Outside")
        let bytes = Data([37, 1, 4])
        try bytes.write(to: sentinel)
        if useLink {
            try files.createSymbolicLink(at: occupied, withDestinationURL: sentinel)
        } else {
            try bytes.write(to: occupied)
        }
        let staged = try store.files.stage(image, revision: revision)
        defer { staged.discard() }
        #expect(throws: (any Error).self) { try store.files.publish(staged, in: .cover) }
        #expect(try Data(contentsOf: occupied) == bytes)
        #expect(try Data(contentsOf: sentinel) == bytes)
    }

    @Test
    func cancellingAfterStagingDoesNotPublish() async throws {
        var storage = store.files
        let synchronize = storage.synchronize
        storage.synchronize = { descriptor, target in
            try synchronize(descriptor, target)
            if target == .file { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let attempt = ArtworkStore(writer: session.writer, libraryID: store.libraryID, files: storage)
        let task = Task { [album, image] in try await attempt.insert(album, cover: image) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try files.contentsOfDirectory(atPath: covers.path).isEmpty)
        #expect(try await AlbumStore(writer: session.writer).summaries().isEmpty)
    }

    @Test
    func refusesSameIDCopyAtActivePath() async throws {
        try await store.insert(album, cover: image)
        let item = try await store.selection(for: cover)
        let displaced = root.appending(component: "Original.library")
        try files.moveItem(at: package, to: displaced)
        try files.copyItem(at: displaced, to: package)
        await #expect(throws: (any Error).self) { try await self.store.clear(item) }
        try session.writer.close()
        for location in [package, displaced] {
            let reopened = try await Self.open(location)
            defer { try? reopened.writer.close() }
            let current = try await reopened.artwork.selection(for: cover)
            #expect(current.revision == item.revision)
        }
    }

    @Test
    func changedArtistCreditInvalidatesPendingEdit() async throws {
        try await store.insert(album, cover: nil)
        let other = Self.makeAlbum()
        try await store.insert(other, cover: nil)
        let owner = ArtworkStore.Owner.portrait(artist: album.credits[0].id, album: album.id)
        let expected = try await store.selection(for: owner)
        let external = try DatabaseQueue(path: package.appending(component: "library.sqlite").path)
        try await external.write { [album] database in
            try database.execute(sql: "UPDATE album_credit SET artist_id = ? WHERE album_id = ?",
                                 arguments: [other.credits[0].id, album.id])
        }
        try external.close()
        await #expect(throws: ArtworkStore.Failure.stale) { try await self.store.replace(expected, with: self.image) }
        let photo = try await store.selection(for: portrait)
        #expect(!photo.hasOriginal)
    }
}
