import Foundation
import GRDB
@testable import sleeve
import Testing

@MainActor
final class LibraryLocationTests {
    private let files = FileManager.default
    private let root: URL
    private let safe: URL
    private let bin: URL
    private let shortcut: URL
    private let replacement: URL
    private let selected: URL
    private let bookmarks: LibraryBookmarks

    init() throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        root = directory
        safe = directory.appending(component: "Safe", directoryHint: .isDirectory)
        bin = directory.appending(component: ".Trash", directoryHint: .isDirectory)
        shortcut = directory.appending(component: "Shortcut")
        replacement = directory.appending(component: "Replacement")
        selected = shortcut.appending(component: "Albums", directoryHint: .isDirectory)
        bookmarks = LibraryBookmarks(
            file: directory.appending(component: "selection.plist"),
            musicDirectory: shortcut.appending(component: "Music", directoryHint: .isDirectory),
            make: { try JSONEncoder().encode($0) },
            resolve: { try (JSONDecoder().decode(URL.self, from: $0), false) },
            beginAccess: { _ in {} },
            trash: LibraryTrash(
                relationship: { _ in nil }, home: { directory }, volume: { _ in directory }, userID: 501
            )
        )
        try files.createDirectory(at: safe.appending(component: "Albums"), withIntermediateDirectories: true)
        try files.createDirectory(at: bin.appending(component: "Albums"), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: shortcut, withDestinationURL: safe)
        try files.createSymbolicLink(at: replacement, withDestinationURL: bin)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func redirectDuringCheck(of url: URL) -> LibraryBookmarks {
        let physical = url.resolvingSymlinksInPath().path
        var storage = bookmarks
        storage.trash.relationship = { [replacement, shortcut] candidate in
            if candidate.resolvingSymlinksInPath().path == physical, candidate.path != url.path {
                #expect(rename(replacement.path, shortcut.path) == 0)
            }
            return .other
        }
        return storage
    }

    @Test(.timeLimit(.minutes(1)))
    func finderCannotSwitchToAPackageSubstitutedDuringThePhysicalCheck() async throws {
        let saved = try await bookmarks.select(root, creating: true, expectedID: nil)
        let previous = try Data(contentsOf: bookmarks.file)
        let target = selected.appending(component: "Other.library")
        try await LibraryPackage.create(at: target)
        try await LibraryPackage.create(at: bin.appending(path: "Albums/Other.library"))
        let startup = LibraryStartup(bookmarks: redirectDuringCheck(of: target))
        await startup.start()
        startup.openFromFinder(target)
        while startup.phase == .busy { await Task.yield() }
        #expect(try files.destinationOfSymbolicLink(atPath: shortcut.path) == bin.path)
        #expect(try Data(contentsOf: bookmarks.file) == previous)
        guard case .failed = startup.phase else {
            Issue.record("Finder accepted a different package")
            return
        }
        startup.retryChoice()
        startup.cancelChoice()
        #expect(startup.phase == .ready(saved))
    }

    @Test(arguments: [false, true])
    func matchingIDDoesNotAuthorizeRetargeting(writer: Bool) async throws {
        let saved = try await bookmarks.select(selected, creating: true, expectedID: nil)
        let previous = try Data(contentsOf: bookmarks.file)
        let copy = bin.appending(path: "Albums/sleeve.library", directoryHint: .isDirectory)
        try files.copyItem(at: saved.url, to: copy)
        let database = copy.appending(component: "library.sqlite")
        let bytes = try Data(contentsOf: database)
        let storage = redirectDuringCheck(of: saved.url)
        if writer {
            do {
                let queue = try await storage.writer(for: saved)
                try queue.close()
                Issue.record("Writer acquired a copy after the shortcut changed")
            } catch LibraryPackage.OpenError.inaccessible {}
        } else {
            let startup = LibraryStartup(bookmarks: storage)
            await startup.start()
            #expect(startup.phase == .locate)
        }
        #expect(try files.destinationOfSymbolicLink(atPath: shortcut.path) == bin.path)
        #expect(try Data(contentsOf: bookmarks.file) == previous)
        #expect(try Data(contentsOf: database) == bytes)
    }
}

extension LibraryLocationTests {
    private func sampleAlbum() throws -> StoredAlbum {
        var draft = ManualAlbumDraft(title: "Album", credits: [.init(id: UUID(), name: "Artist")])
        draft.discs[0].tracks[0].title = "Track"
        return try draft.makeAlbum()
    }

    @Test(arguments: [false, true])
    func canonicalBookmarkKeepsTheSelectedShortcut(clear: Bool) async throws {
        let saved = try await bookmarks.select(selected, creating: true, expectedID: nil)
        let physical = saved.url.resolvingSymlinksInPath()
        try #require(physical.path != saved.url.path)
        var storage = bookmarks
        storage.resolve = { _ in (physical, false) }
        let session = try await storage.session(for: saved)
        let store = session.artwork
        let image = try ArtworkOriginal(data: sampleArtwork())
        let album = try sampleAlbum()
        try await store.insert(album, cover: image)
        let owner = ArtworkStore.Owner.cover(edition: album.edition.id, album: album.id)
        let choice = try await store.selection(for: owner)
        try #require(try await store.original(for: choice)?.data == image.data)
        let copy = bin.appending(path: "Albums/sleeve.library")
        try files.copyItem(at: physical, to: copy)
        let before = try Data(contentsOf: physical.appending(component: "library.sqlite"))
        try #require(rename(replacement.path, shortcut.path) == 0)

        let other = try sampleAlbum()
        await #expect(throws: POSIXError(.ESTALE)) { try await store.selection(for: owner) }
        await #expect(throws: POSIXError(.ESTALE)) { try await store.original(for: choice) }
        if clear {
            await #expect(throws: POSIXError(.ESTALE)) { try await store.clear(choice) }
        } else {
            await #expect(throws: POSIXError(.ESTALE)) { try await store.replace(choice, with: image) }
        }
        await #expect(throws: POSIXError(.ESTALE)) { try await store.insert(other, cover: nil) }
        try session.writer.close()
        let name = try #require(choice.revision?.uuidString)
        for url in [physical, copy] {
            #expect(try Data(contentsOf: url.appending(component: "library.sqlite")) == before)
            let covers = url.appending(component: "Covers")
            #expect(try files.contentsOfDirectory(atPath: covers.path) == [name])
            #expect(try Data(contentsOf: covers.appending(component: name)) == image.data)
        }
    }

    @Test(arguments: [false, true])
    func queuedArtworkReadRechecksTheShortcut(original: Bool) async throws {
        let saved = try await bookmarks.select(selected, creating: true, expectedID: nil)
        let session = try await bookmarks.session(for: saved)
        defer { try? session.writer.close() }
        let store = session.artwork
        let album = try sampleAlbum()
        try await store.insert(album, cover: ArtworkOriginal(data: sampleArtwork()))
        let owner = ArtworkStore.Owner.cover(edition: album.edition.id, album: album.id)
        let choice = try await store.selection(for: owner)
        try files.copyItem(at: saved.url, to: bin.appending(path: "Albums/sleeve.library"))
        // Retarget on the database queue after the SELECT, before the result is delivered.
        try await session.writer.writeWithoutTransaction { [replacement, shortcut] database in
            database.trace(options: .profile) { event in
                if case let .profile(statement, _) = event, statement.sql.contains("FROM edition_cover") {
                    #expect(rename(replacement.path, shortcut.path) == 0)
                }
            }
        }
        if original {
            await #expect(throws: POSIXError(.ESTALE)) { try await store.original(for: choice) }
        } else {
            await #expect(throws: POSIXError(.ESTALE)) { try await store.selection(for: owner) }
        }
        #expect(try files.destinationOfSymbolicLink(atPath: shortcut.path) == bin.path)
    }

    @Test(arguments: [Change.move, .replaceWithFolder, .replaceWithLink], [false, true])
    func artworkPublicationRefusesAMovedFolder(_ change: Change, portrait: Bool) async throws {
        let saved = try await bookmarks.select(selected, creating: true, expectedID: nil)
        let session = try await bookmarks.session(for: saved)
        defer { try? session.writer.close() }
        let album = try sampleAlbum()
        try await session.artwork.insert(album, cover: nil)
        let owner: ArtworkStore.Owner = portrait ? .portrait(artist: album.credits[0].id)
            : .cover(edition: album.edition.id, album: album.id)
        let folder = saved.url.appending(component: portrait ? "Portraits" : "Covers")
        let moved = root.appending(component: "Moved")
        var storage = session.artwork.files
        let move = storage.move
        storage.move = { source, name, destination, target in
            try FileManager.default.moveItem(at: folder, to: moved)
            if change == .replaceWithFolder {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            } else if change == .replaceWithLink {
                try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: moved)
            }
            try move(source, name, destination, target)
            Issue.record("Published artwork after its folder moved")
        }
        let store = ArtworkStore(writer: session.writer, libraryID: saved.id, files: storage)
        let choice = try await store.selection(for: owner)
        let image = try ArtworkOriginal(data: sampleArtwork())
        await #expect(throws: (any Error).self) { try await store.replace(choice, with: image) }
        #expect(try files.contentsOfDirectory(atPath: moved.path).isEmpty)
        if change != .move {
            #expect(try files.contentsOfDirectory(atPath: folder.path).isEmpty)
            try files.removeItem(at: folder)
        }
        try files.moveItem(at: moved, to: folder)
        #expect(try await store.selection(for: owner) == choice)
    }
}

extension LibraryLocationTests {
    enum Change: CaseIterable {
        case move, replaceWithFolder, replaceWithLink, redirectAfterPublish
    }

    @Test(arguments: Change.allCases)
    func rejectedPublicationDoesNotStrandAPackage(change: Change) async throws {
        let saved = try await bookmarks.select(root, creating: true, expectedID: nil)
        let previous = try Data(contentsOf: bookmarks.file)
        let moved = bin.appending(component: "Safe", directoryHint: .isDirectory)
        let moveParent = change != .redirectAfterPublish
        let original = (moveParent ? moved : safe).appending(component: "Albums")
        let substitute = safe.appending(component: "Albums")
        if moveParent {
            try files.removeItem(at: replacement)
            try files.createSymbolicLink(at: replacement, withDestinationURL: moved)
        }
        var storage = bookmarks
        storage.publish = { [replacement, shortcut, safe] source, name, parent, target in
            if moveParent {
                #expect(rename(safe.path, moved.path) == 0)
                #expect(rename(replacement.path, shortcut.path) == 0)
                if change == .replaceWithFolder {
                    try FileManager.default.createDirectory(at: substitute, withIntermediateDirectories: true)
                } else if change == .replaceWithLink {
                    try FileManager.default.createSymbolicLink(at: safe, withDestinationURL: moved)
                }
            }
            try LibraryPackage.publish(source, name, parent, target)
            if moveParent {
                // Observe the rename itself: a later rollback cannot undo a write to Trash.
                #expect(try FileManager.default.contentsOfDirectory(atPath: original.path).isEmpty)
                Issue.record("Publication succeeded after the checked parent moved")
            } else {
                #expect(rename(replacement.path, shortcut.path) == 0)
            }
        }
        let startup = LibraryStartup(bookmarks: storage)
        await startup.start()
        startup.chooseAnother()
        await startup.create(in: selected)
        #expect(try files.destinationOfSymbolicLink(atPath: shortcut.path) == (moveParent ? moved : bin).path)
        if moveParent {
            #expect(try files.contentsOfDirectory(atPath: moved.path) == ["Albums"])
        }
        if change == .replaceWithFolder {
            #expect(try files.contentsOfDirectory(atPath: substitute.path).isEmpty)
        }
        #expect(try files.contentsOfDirectory(atPath: original.path).isEmpty)
        #expect(try files.contentsOfDirectory(atPath: selected.path).isEmpty)
        #expect(try Data(contentsOf: bookmarks.file) == previous)
        startup.retryChoice()
        startup.cancelChoice()
        #expect(startup.phase == .ready(saved))
    }

    @Test(arguments: [false, true])
    func failedMusicPublicationPreservesOnlyPreexistingChildren(existing: Bool) async throws {
        let music = safe.appending(component: "Music", directoryHint: .isDirectory)
        let child = music.appending(component: "sleeve", directoryHint: .isDirectory)
        try files.createDirectory(at: existing ? child : music, withIntermediateDirectories: true)
        var storage = bookmarks
        storage.publish = { [replacement, shortcut] _, _, _, _ in
            #expect(rename(replacement.path, shortcut.path) == 0)
            throw POSIXError(.ENOSPC)
        }
        let startup = LibraryStartup(bookmarks: storage)
        await startup.start()
        await startup.create(in: storage.musicDirectory)
        #expect(try files.destinationOfSymbolicLink(atPath: shortcut.path) == bin.path)
        #expect(try files.contentsOfDirectory(atPath: music.path) == (existing ? ["sleeve"] : []))
        #expect(!files.fileExists(atPath: storage.file.path))
    }

    @Test(arguments: [false, true])
    func rejectionNeverRemovesAReplacementOrAnEditedDatabase(replace: Bool) async throws {
        let package = safe.appending(path: "Albums/sleeve.library", directoryHint: .isDirectory)
        let displaced = root.appending(component: "Displaced.library")
        let database = package.appending(component: "library.sqlite")
        let marker = Data("changed".utf8)
        var storage = bookmarks
        storage.publish = { [replacement, shortcut] source, name, parent, target in
            try LibraryPackage.publish(source, name, parent, target)
            if replace {
                try FileManager.default.moveItem(at: package, to: displaced)
                try FileManager.default.copyItem(at: displaced, to: package)
            } else {
                let file = try FileHandle(forWritingTo: database)
                try file.write(contentsOf: marker)
                try file.close()
            }
            #expect(rename(replacement.path, shortcut.path) == 0)
        }
        let startup = LibraryStartup(bookmarks: storage)
        await startup.start()
        await startup.create(in: selected)
        #expect(!files.fileExists(atPath: storage.file.path))
        if replace {
            let original = try await LibraryPackage.open(at: displaced)
            #expect(try await LibraryPackage.open(at: package).id == original.id)
        } else {
            #expect(try Data(contentsOf: database).starts(with: marker))
        }
    }

    @Test(arguments: [false, true])
    func rejectedMusicPublicationKeepsUnrelatedContent(populated: Bool) async throws {
        let music = safe.appending(component: "Music", directoryHint: .isDirectory)
        let folder = music.appending(component: "sleeve", directoryHint: .isDirectory)
        let marker = folder.appending(component: "Unrelated")
        let bytes = Data("keep".utf8)
        try files.createDirectory(at: music, withIntermediateDirectories: false)
        var storage = bookmarks
        storage.publish = { [replacement, shortcut] source, name, parent, target in
            try LibraryPackage.publish(source, name, parent, target)
            if populated { try bytes.write(to: marker) }
            #expect(rename(replacement.path, shortcut.path) == 0)
        }
        let startup = LibraryStartup(bookmarks: storage)
        await startup.start()
        await startup.create(in: storage.musicDirectory)
        #expect(try files.destinationOfSymbolicLink(atPath: shortcut.path) == bin.path)
        #expect(!files.fileExists(atPath: storage.file.path))
        if populated {
            #expect(try Data(contentsOf: marker) == bytes)
            #expect(try files.contentsOfDirectory(atPath: folder.path) == ["Unrelated"])
        } else {
            #expect(try files.contentsOfDirectory(atPath: music.path).isEmpty)
        }
    }

    @Test
    func bookmarkCreationCannotCommitAChangedLocation() async throws {
        let saved = try await bookmarks.select(root, creating: true, expectedID: nil)
        let previous = try Data(contentsOf: bookmarks.file)
        let albums = safe.appending(component: "Albums", directoryHint: .isDirectory)
        var storage = bookmarks
        storage.make = { [replacement, shortcut] url in
            #expect(rename(replacement.path, shortcut.path) == 0)
            return try JSONEncoder().encode(url)
        }
        let startup = LibraryStartup(bookmarks: storage)
        await startup.start()
        startup.chooseAnother()
        await startup.create(in: selected)
        #expect(try files.destinationOfSymbolicLink(atPath: shortcut.path) == bin.path)
        #expect(try files.contentsOfDirectory(atPath: albums.path).isEmpty)
        #expect(try Data(contentsOf: bookmarks.file) == previous)
        startup.retryChoice()
        startup.cancelChoice()
        #expect(startup.phase == .ready(saved))
    }

    @Test(arguments: [false, true])
    func stableMusicSelectionReopensAfterPublication(existing: Bool) async throws {
        let music = safe.appending(component: "Music", directoryHint: .isDirectory)
        let folder = music.appending(component: "sleeve", directoryHint: .isDirectory)
        try files.createDirectory(at: existing ? folder : music, withIntermediateDirectories: true)
        let saved = try await bookmarks.select(bookmarks.musicDirectory, creating: true, expectedID: nil)
        #expect(try files.contentsOfDirectory(atPath: folder.path) == ["sleeve.library"])
        let expected = bookmarks.musicDirectory.appending(path: "sleeve/sleeve.library", directoryHint: .isDirectory)
        #expect(saved.url == expected)
        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        #expect(startup.phase == .ready(saved))
    }

    @Test
    func missingAndDamagedPackagesRemainDistinct() async throws {
        let saved = try await bookmarks.select(selected, creating: true, expectedID: nil)
        let previous = try Data(contentsOf: bookmarks.file)
        let displaced = root.appending(component: "Displaced.library")
        try files.moveItem(at: saved.url, to: displaced)
        let missing = LibraryStartup(bookmarks: bookmarks)
        await missing.start()
        #expect(missing.phase == .locate)
        try files.moveItem(at: displaced, to: saved.url)
        try Data().write(to: saved.url.appending(component: "library.sqlite-wal"))
        let malformed = LibraryStartup(bookmarks: bookmarks)
        await malformed.start()
        #expect(malformed.phase == .failed("The selected folder is not a valid sleeve library."))
        #expect(try Data(contentsOf: bookmarks.file) == previous)
    }
}
