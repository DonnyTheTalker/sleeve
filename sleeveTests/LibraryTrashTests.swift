import Foundation
@testable import sleeve
import Synchronization
import Testing

@MainActor
final class LibraryTrashTests {
    private let files = FileManager.default
    private let root: URL
    private let trash: URL
    private let bookmarks: LibraryBookmarks
    private let rejected = LibraryStartup.Phase.failed("Move the item out of the Trash or choose another location.")

    init() throws {
        let directory = URL.temporaryDirectory.resolvingSymlinksInPath().appending(component: UUID().uuidString)
        let bin = directory.appending(component: ".Trash", directoryHint: .isDirectory)
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        root = directory
        trash = bin
        bookmarks = LibraryBookmarks(
            file: directory.appending(component: "selection.plist"),
            musicDirectory: bin.appending(component: "Music", directoryHint: .isDirectory),
            make: { try JSONEncoder().encode($0) },
            resolve: { try (JSONDecoder().decode(URL.self, from: $0), false) },
            beginAccess: { _ in {} },
            trash: LibraryTrash(
                relationship: { _ in nil }, home: { directory }, volume: { _ in directory }, userID: 501
            )
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @Test(arguments: [false, true], [".Trash", ".Trashes/501"])
    func trashedParentRequiresLocatingTheOriginalLibrary(stale: Bool, trashPath: String) async throws {
        let parent = root.appending(component: "Música #1", directoryHint: .isDirectory)
        try files.createDirectory(at: parent, withIntermediateDirectories: false)
        let saved = try await bookmarks.select(parent, creating: true, expectedID: nil)
        let selection = try Data(contentsOf: bookmarks.file)
        let bin = root.appending(path: trashPath, directoryHint: .isDirectory)
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        let moved = bin.appending(component: "Música #1 12.30", directoryHint: .isDirectory)
        try files.moveItem(at: parent, to: moved)
        let package = moved.appending(component: saved.url.lastPathComponent, directoryHint: .isDirectory)
        let access = Mutex(0)
        var storage = bookmarks
        storage.resolve = { _ in (package, stale) }
        storage.beginAccess = { _ in
            access.withLock { $0 += 1 }
            return { access.withLock { $0 -= 1 } }
        }
        storage.trash.relationship = { _ in
            #expect(access.withLock { $0 } == 1)
            return nil
        }

        let startup = LibraryStartup(bookmarks: storage)
        await startup.start()
        #expect(access.withLock { $0 } == 0)
        #expect(try Data(contentsOf: bookmarks.file) == selection)
        #expect(!files.fileExists(atPath: parent.path))
        try #require(startup.phase == .locate)
        await startup.open(package)
        #expect(startup.phase == rejected)
        #expect(access.withLock { $0 } == 0)
        startup.retryChoice()
        #expect(startup.phase == .locate)

        let other = root.appending(component: "Other.library")
        try await LibraryPackage.create(at: other)
        await startup.open(other)
        #expect(startup.phase == .failed("This is a different library. Choose another library to switch."))
        #expect(try Data(contentsOf: bookmarks.file) == selection)
        startup.retryChoice()
        try files.moveItem(at: moved, to: parent)
        await startup.open(saved.url)
        #expect(startup.phase == .ready(saved))
        let relaunched = LibraryStartup(bookmarks: bookmarks)
        await relaunched.start()
        #expect(relaunched.phase == .ready(saved))
    }

    @Test
    func trashTakesPrecedenceOverPackageValidation() async throws {
        let saved = try await bookmarks.select(root, creating: true, expectedID: nil)
        let moved = trash.appending(component: saved.url.lastPathComponent, directoryHint: .isDirectory)
        try files.moveItem(at: saved.url, to: moved)
        let database = moved.appending(component: "library.sqlite")
        let damaged = Data("invalid".utf8)
        try damaged.write(to: database)
        var storage = bookmarks
        storage.resolve = { _ in (moved, true) }
        let startup = LibraryStartup(bookmarks: storage)
        await startup.start()
        #expect(startup.phase == .locate)
        await startup.open(moved)
        #expect(startup.phase == rejected)
        #expect(try Data(contentsOf: database) == damaged)
    }

    @Test(.timeLimit(.minutes(1)))
    func switchingAndFinderCannotSelectFromTrash() async throws {
        let saved = try await bookmarks.select(root, creating: true, expectedID: nil)
        let selection = try Data(contentsOf: bookmarks.file)
        let other = trash.appending(component: "Other.library")
        try await LibraryPackage.create(at: other)
        let link = root.appending(component: "Shortcut")
        try files.createSymbolicLink(at: link, withDestinationURL: trash)

        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        startup.openFromFinder(other)
        while startup.phase == .busy { await Task.yield() }
        #expect(startup.phase == rejected)
        startup.retryChoice()
        await startup.open(link.appending(component: other.lastPathComponent))
        #expect(startup.phase == rejected)
        startup.retryChoice()
        #expect(try Data(contentsOf: bookmarks.file) == selection)
        startup.cancelChoice()
        #expect(startup.phase == .ready(saved))
    }

    @Test
    func switchingCannotCreateInTrashEvenThroughAnAncestorLink() async throws {
        let saved = try await bookmarks.select(root, creating: true, expectedID: nil)
        let selection = try Data(contentsOf: bookmarks.file)
        let music = bookmarks.musicDirectory
        try files.createDirectory(at: music, withIntermediateDirectories: false)
        let link = root.appending(component: "Shortcut")
        try files.createSymbolicLink(at: link, withDestinationURL: trash)
        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        startup.chooseAnother()
        for folder in [trash, link.appending(component: "Music"), music] {
            await startup.create(in: folder)
            #expect(startup.phase == rejected)
            startup.retryChoice()
        }
        #expect(try files.contentsOfDirectory(atPath: music.path).isEmpty)
        #expect(!files.fileExists(atPath: trash.appending(component: "sleeve.library").path))
        #expect(try Data(contentsOf: bookmarks.file) == selection)
        startup.cancelChoice()
        #expect(startup.phase == .ready(saved))
    }

    @Test
    func regularMoveIntoANamesakeRenewsTheBookmark() async throws {
        let saved = try await bookmarks.select(root, creating: true, expectedID: nil)
        let folder = root.appending(path: "Trash/.Trash/Albums", directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let moved = folder.appending(component: saved.url.lastPathComponent, directoryHint: .isDirectory)
        try files.moveItem(at: saved.url, to: moved)
        var storage = bookmarks
        storage.resolve = { _ in (moved, true) }
        let startup = LibraryStartup(bookmarks: storage)
        await startup.start()
        let expected = LibraryPackage.Descriptor(url: moved, id: saved.id)
        #expect(startup.phase == .ready(expected))
        let relaunched = LibraryStartup(bookmarks: bookmarks)
        await relaunched.start()
        #expect(relaunched.phase == .ready(expected))
    }

    @Test(arguments: [".Trash", ".Trashes/501"], [FileManager.URLRelationship.other, nil])
    func aliasedTrashRootPreventsCreationAndReopenThroughAShortcut(
        trashPath: String, relationship: FileManager.URLRelationship?
    ) async throws {
        let location = root.appending(component: "Location", directoryHint: .isDirectory)
        let bin = location.appending(path: trashPath, directoryHint: .isDirectory)
        let albums = bin.appending(component: "Albums", directoryHint: .isDirectory)
        try files.createDirectory(at: albums, withIntermediateDirectories: true)
        let alias = root.appending(component: "Alias")
        let shortcut = root.appending(component: "Shortcut")
        try files.createSymbolicLink(at: alias, withDestinationURL: location)
        try files.createSymbolicLink(at: shortcut, withDestinationURL: bin)
        var storage = bookmarks
        storage.trash = LibraryTrash(
            relationship: { _ in relationship }, home: { alias }, volume: { _ in alias }, userID: 501
        )
        let saved = try await storage.select(root, creating: true, expectedID: nil)
        let selection = try Data(contentsOf: storage.file)
        let startup = LibraryStartup(bookmarks: storage)
        await startup.start()
        startup.chooseAnother()
        await startup.create(in: shortcut.appending(component: "Albums"))
        #expect(startup.phase == rejected)
        #expect(try files.contentsOfDirectory(atPath: albums.path).isEmpty)
        #expect(try Data(contentsOf: storage.file) == selection)
        startup.retryChoice()
        startup.cancelChoice()
        #expect(startup.phase == .ready(saved))

        let moved = albums.appending(component: saved.url.lastPathComponent, directoryHint: .isDirectory)
        try files.moveItem(at: saved.url, to: moved)
        let package = shortcut.appending(path: "Albums/sleeve.library", directoryHint: .isDirectory)
        storage.resolve = { _ in (package, true) }
        let reopened = LibraryStartup(bookmarks: storage)
        await reopened.start()
        #expect(reopened.phase == .locate)
        await reopened.open(package)
        #expect(reopened.phase == rejected)
        #expect(try Data(contentsOf: storage.file) == selection)
    }

    @Test
    func fallbackPreservesLexicalTrashAndExcludesNamesakesThroughLinks() throws {
        let location = root.appending(component: "Location", directoryHint: .isDirectory)
        let alias = root.appending(component: "Alias")
        try files.createDirectory(at: location, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: alias, withDestinationURL: location)
        let detector = LibraryTrash(
            relationship: { _ in nil }, home: { alias }, volume: { _ in alias }, userID: 501
        )
        for path in ["Music/.Trash", "Music/.Trashes/501", ".Trashes/5010"] {
            let folder = location.appending(path: path, directoryHint: .isDirectory)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            #expect(!detector.contains(folder))
        }
        let bin = alias.appending(component: ".Trash", directoryHint: .isDirectory)
        try files.createDirectory(at: bin, withIntermediateDirectories: false)
        let link = bin.appending(component: "Outside")
        try files.createSymbolicLink(at: link, withDestinationURL: location.appending(component: "Music"))
        #expect(detector.contains(link))
    }

    @Test
    func systemRelationshipProtectsTheTrashAndItsContentsWithoutKnownPaths() async throws {
        let folder = root.appending(component: "Bin", directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let saved = try await bookmarks.select(folder, creating: true, expectedID: nil)
        let selection = try Data(contentsOf: bookmarks.file)
        var storage = bookmarks
        storage.trash.relationship = { url in
            if url == folder { return .same }
            return url == saved.url ? .contains : .other
        }
        let startup = LibraryStartup(bookmarks: storage)
        await startup.start()
        #expect(startup.phase == .locate)
        startup.chooseAnother()
        await startup.create(in: folder)
        #expect(startup.phase == rejected)
        #expect(try Data(contentsOf: bookmarks.file) == selection)
    }

    @Test(arguments: [FileManager.URLRelationship.other, nil])
    func fallbackMatchesOnlyTheAccountAndVolumeTrashRoots(relationship: FileManager.URLRelationship?) {
        let home = root.appending(path: "Users/Zoë", directoryHint: .isDirectory)
        let volume = root.appending(path: "Volumes/音楽", directoryHint: .isDirectory)
        let detector = LibraryTrash(
            relationship: { _ in relationship }, home: { home }, volume: { _ in volume }, userID: 501
        )
        func matches(_ path: String) -> Bool {
            let url = root.appending(path: path, directoryHint: .isDirectory)
            return detector.contains(url)
        }

        #expect(matches("Users/Zoë/.Trash"))
        #expect(matches("Users/Zoë/.Trash/收藏/sleeve.library"))
        #expect(matches("Volumes/音楽/.Trashes/501"))
        #expect(matches("Volumes/音楽/.Trashes/501/Albums/sleeve.library"))
        #expect(!matches("Users/Zoë/Trash"))
        #expect(!matches("Users/Zoë/.Trash-old"))
        #expect(!matches("Users/Zoë/Music/.Trash"))
        #expect(!matches("Users/Other/.Trash"))
        #expect(!matches("Volumes/音楽/.Trashes/5010"))
        #expect(!matches("Volumes/音楽/Music/.Trashes/501"))
    }
}

extension LibraryTrashTests {
    @Test(arguments: [".Trash", ".Trashes/501"], [false, true])
    func retargetedShortcutCannotRedirectCreation(trashPath: String, music: Bool) async throws {
        let safe = root.appending(component: "Safe", directoryHint: .isDirectory)
        let bin = root.appending(path: trashPath, directoryHint: .isDirectory)
        let original = safe.appending(component: "Albums", directoryHint: .isDirectory)
        let redirected = bin.appending(component: "Albums", directoryHint: .isDirectory)
        let destination = music ? redirected.appending(component: "sleeve") : redirected
        try files.createDirectory(at: original, withIntermediateDirectories: true)
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        let shortcut = root.appending(component: "Shortcut")
        let replacement = root.appending(component: "Replacement")
        try files.createSymbolicLink(at: shortcut, withDestinationURL: safe)
        try files.createSymbolicLink(at: replacement, withDestinationURL: bin)
        let selected = shortcut.appending(component: "Albums", directoryHint: .isDirectory)
        var detector = bookmarks.trash
        detector.relationship = { url in
            // Replace the ancestor after the original directory was opened for the Trash check.
            if url == selected { #expect(rename(replacement.path, shortcut.path) == 0) }
            return .other
        }
        let storage = LibraryBookmarks(
            file: bookmarks.file, musicDirectory: music ? selected : bookmarks.musicDirectory,
            make: bookmarks.make, resolve: bookmarks.resolve, beginAccess: bookmarks.beginAccess, trash: detector
        )
        let saved = try await storage.select(root, creating: true, expectedID: nil)
        let selection = try Data(contentsOf: storage.file)
        let startup = LibraryStartup(bookmarks: storage)
        await startup.start()
        startup.chooseAnother()
        await startup.create(in: selected)
        #expect(try files.destinationOfSymbolicLink(atPath: shortcut.path) == bin.path)
        #expect(try files.contentsOfDirectory(atPath: original.path).isEmpty)
        #expect(try files.contentsOfDirectory(atPath: destination.path).isEmpty)
        #expect(try Data(contentsOf: storage.file) == selection)
        guard case .failed = startup.phase else {
            Issue.record("Creation did not reject a retargeted shortcut")
            return
        }
        startup.retryChoice()
        startup.cancelChoice()
        #expect(startup.phase == .ready(saved))
    }

    @Test
    func movingTheCheckedParentIntoTrashCannotPreserveApproval() async throws {
        let safe = root.appending(component: "Safe", directoryHint: .isDirectory)
        let moved = trash.appending(component: "Safe", directoryHint: .isDirectory)
        let shortcut = root.appending(component: "Shortcut")
        let replacement = root.appending(component: "Replacement")
        let selected = shortcut.appending(component: "Albums", directoryHint: .isDirectory)
        try files.createDirectory(at: safe.appending(component: "Albums"), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: shortcut, withDestinationURL: safe)
        try files.createSymbolicLink(at: replacement, withDestinationURL: moved)
        var storage = bookmarks
        storage.trash.relationship = { url in
            if url == selected {
                #expect(rename(safe.path, moved.path) == 0)
                #expect(rename(replacement.path, shortcut.path) == 0)
            }
            return nil
        }
        let startup = LibraryStartup(bookmarks: storage)
        await startup.start()
        await startup.create(in: selected)
        #expect(try files.destinationOfSymbolicLink(atPath: shortcut.path) == moved.path)
        #expect(try files.contentsOfDirectory(atPath: selected.path).isEmpty)
        #expect(!files.fileExists(atPath: storage.file.path))
        guard case .failed = startup.phase else {
            Issue.record("Creation did not reject a moved parent")
            return
        }
    }

    @Test(arguments: ["Music/.Trash", ".Trashes/5010"])
    func stableShortcutToANamesakeKeepsTheSelectedURL(path: String) async throws {
        let location = root.appending(path: path, directoryHint: .isDirectory)
        let albums = location.appending(component: "Albums", directoryHint: .isDirectory)
        try files.createDirectory(at: albums, withIntermediateDirectories: true)
        let shortcut = root.appending(component: "Shortcut")
        try files.createSymbolicLink(at: shortcut, withDestinationURL: location)
        let selected = shortcut.appending(component: "Albums", directoryHint: .isDirectory)
        let saved = try await bookmarks.select(selected, creating: true, expectedID: nil)
        #expect(saved.url == selected.appending(component: "sleeve.library", directoryHint: .isDirectory))
        #expect(try files.contentsOfDirectory(atPath: albums.path) == ["sleeve.library"])
        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        #expect(startup.phase == .ready(saved))
    }
}
