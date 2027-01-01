import Foundation
@testable import sleeve
import Synchronization
import Testing

@MainActor
final class LibraryStartupTests {
    private let root: URL
    private let bookmarks: LibraryBookmarks

    init() throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        root = directory
        bookmarks = LibraryBookmarks(
            file: directory.appending(component: "selection.plist"),
            musicDirectory: directory.appending(component: "Music", directoryHint: .isDirectory),
            make: { try JSONEncoder().encode($0) },
            resolve: { try (JSONDecoder().decode(URL.self, from: $0), false) },
            beginAccess: { _ in {} }
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @Test
    func hostedLaunchHasNoLiveSelection() async throws {
        let startup = LibraryStartup()
        try #require(startup.phase == .choosing)
        await startup.start()
        await startup.create(in: root)
        #expect(startup.phase == .choosing)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test
    func damagedSelectionIsNotTreatedAsFirstLaunch() async throws {
        let damaged = Data("invalid selection".utf8)
        try damaged.write(to: bookmarks.file)
        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        #expect(startup.phase.failure != nil)
        #expect(try Data(contentsOf: bookmarks.file) == damaged)
        startup.retryChoice()
        #expect(startup.phase == .choosing)
        #expect(!startup.canCancelChoice)
    }

    @Test
    func firstLaunchWaitsForCreationAndThenReopens() async throws {
        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        #expect(startup.phase == .choosing)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)

        await startup.create(in: root)
        let package = root.appending(component: "sleeve.library", directoryHint: .isDirectory)
        let created = try await LibraryPackage.open(at: package)
        #expect(startup.phase == .ready(created))

        let reopened = LibraryStartup(bookmarks: bookmarks)
        await reopened.start()
        #expect(reopened.phase == .ready(created))
    }

    @Test
    func switchingCanBeCancelledOrPersistedWhileBothLibrariesAreAvailable() async throws {
        let saved = try await createSelection()
        let data = try Data(contentsOf: bookmarks.file)
        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        #expect(startup.phase == .ready(saved))
        startup.chooseAnother()
        #expect(startup.phase == .choosing)
        #expect(startup.canCancelChoice)
        let other = root.appending(component: "Other.library")
        await startup.open(other)
        #expect(startup.phase.failure != nil)
        startup.retryChoice()
        #expect(startup.phase == .choosing)
        #expect(startup.canCancelChoice)
        startup.cancelChoice()
        #expect(startup.phase == .ready(saved))
        #expect(!startup.canCancelChoice)
        #expect(try Data(contentsOf: bookmarks.file) == data)

        try await LibraryPackage.create(at: other)
        let next = try await LibraryPackage.open(at: other)
        startup.chooseAnother()
        await startup.open(other)
        #expect(startup.phase == .ready(next))
        let relaunched = LibraryStartup(bookmarks: bookmarks)
        await relaunched.start()
        #expect(relaunched.phase == .ready(next))
        #expect(try await LibraryPackage.open(at: saved.url) == saved)
    }

    private func createSelection() async throws -> LibraryPackage.Descriptor {
        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        await startup.create(in: root)
        let url = root.appending(component: "sleeve.library", directoryHint: .isDirectory)
        return try await LibraryPackage.open(at: url)
    }
}

extension LibraryStartupTests {
    @Test(arguments: [false, true])
    func selectingMusicUsesTheSleeveFolder(alreadyExists: Bool) async throws {
        let music = bookmarks.musicDirectory
        let folder = music.appending(component: "sleeve", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: alreadyExists ? folder : music, withIntermediateDirectories: true)
        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        await startup.create(in: music)
        let url = folder.appending(component: "sleeve.library", directoryHint: .isDirectory)
        let created = try await LibraryPackage.open(at: url)
        #expect(startup.phase == .ready(created))
        #expect(try FileManager.default.contentsOfDirectory(atPath: music.path) == ["sleeve"])
        let relaunched = LibraryStartup(bookmarks: bookmarks)
        await relaunched.start()
        #expect(relaunched.phase == .ready(created))
    }

    @Test
    func musicRejectsARedirectedSleeveFolder() async throws {
        let music = bookmarks.musicDirectory
        let outside = root.appending(component: "Elsewhere")
        let files = FileManager.default
        try files.createDirectory(at: music, withIntermediateDirectories: false)
        try files.createDirectory(at: outside, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: music.appending(component: "sleeve"), withDestinationURL: outside)
        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        await startup.create(in: music)
        #expect(startup.phase.failure != nil)
        #expect(try files.contentsOfDirectory(atPath: music.path) == ["sleeve"])
        #expect(try files.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(!files.fileExists(atPath: bookmarks.file.path))
    }

    @Test
    func creationRefusesPackagesAndTheirDescendantsBeforeWriting() async throws {
        _ = try await createSelection()
        let data = try Data(contentsOf: bookmarks.file)
        let package = root.appending(component: "Damaged.LiBrArY")
        let covers = package.appending(component: "Covers")
        let shortcut = root.appending(component: "Shortcut")
        let files = FileManager.default
        try files.createDirectory(at: covers, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: shortcut, withDestinationURL: package)
        let invalid = Data("damaged".utf8)
        let database = package.appending(component: "library.sqlite")
        try invalid.write(to: database)

        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        startup.chooseAnother()
        for folder in [package, covers, shortcut, shortcut.appending(component: "Covers")] {
            await startup.create(in: folder)
            #expect(startup.phase.failure != nil)
            startup.retryChoice()
        }
        #expect(try files.contentsOfDirectory(atPath: package.path).sorted() == ["Covers", "library.sqlite"])
        #expect(try files.contentsOfDirectory(atPath: covers.path).isEmpty)
        #expect(try Data(contentsOf: database) == invalid)
        #expect(try Data(contentsOf: bookmarks.file) == data)
    }
}

extension LibraryStartupTests {
    @Test
    func missingLibraryCanBeLocatedWithoutCreatingAReplacement() async throws {
        let original = root.appending(component: "Original.library", directoryHint: .isDirectory)
        let moved = root.appending(component: "Moved.library", directoryHint: .isDirectory)
        try await LibraryPackage.create(at: original)
        let first = LibraryStartup(bookmarks: bookmarks)
        await first.start()
        await first.open(original)
        let descriptor = try await LibraryPackage.open(at: original)
        #expect(first.phase == .ready(descriptor))
        try FileManager.default.moveItem(at: original, to: moved)

        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        #expect(startup.phase == .locate)
        await startup.create(in: root)
        #expect(startup.phase == .locate)
        #expect(!FileManager.default.fileExists(atPath: original.path))
        await startup.open(moved)
        let expected = LibraryPackage.Descriptor(url: moved, id: descriptor.id)
        #expect(startup.phase == .ready(expected))
        let reopened = LibraryStartup(bookmarks: bookmarks)
        await reopened.start()
        #expect(reopened.phase == .ready(expected))
    }

    @Test
    func failedAutomaticOpenRetainsIdentityUntilExplicitSwitch() async throws {
        let saved = try await createSelection()
        let selection = try Data(contentsOf: bookmarks.file)
        try Data().write(to: saved.url.appending(component: "library.sqlite-wal"))
        let other = root.appending(component: "Other.library")
        try await LibraryPackage.create(at: other)

        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        #expect(startup.phase.failure != nil)
        startup.retryChoice()
        #expect(startup.phase == .locate)
        await startup.open(other)
        #expect(startup.phase.failure != nil)
        #expect(try Data(contentsOf: bookmarks.file) == selection)

        startup.retryChoice()
        #expect(startup.phase == .locate)
        startup.chooseAnother()
        await startup.open(other)
        let opened = try await LibraryPackage.open(at: other)
        #expect(startup.phase == .ready(opened))
    }

    @Test
    func differentIdentityRequiresAnExplicitSwitch() async throws {
        let saved = try await createSelection()
        let data = try Data(contentsOf: bookmarks.file)
        try FileManager.default.moveItem(at: saved.url, to: root.appending(component: "Moved.library"))
        try await LibraryPackage.create(at: saved.url)
        let other = try await LibraryPackage.open(at: saved.url)
        #expect(other.id != saved.id)

        var stale = bookmarks
        stale.resolve = { _ in (other.url, true) }
        let startup = LibraryStartup(bookmarks: stale)
        await startup.start()
        #expect(startup.phase == .locate)
        await startup.open(root)
        #expect(startup.phase.failure != nil)
        startup.retryChoice()
        #expect(startup.phase == .locate)
        #expect(!startup.canCancelChoice)
        await startup.open(other.url)
        #expect(startup.phase.failure != nil)
        #expect(try Data(contentsOf: bookmarks.file) == data)

        startup.retryChoice()
        #expect(startup.phase == .locate)
        startup.chooseAnother()
        #expect(startup.phase == .choosing)
        await startup.start()
        #expect(startup.phase == .choosing)
        await startup.open(other.url)
        #expect(startup.phase == .ready(other))
        let reopened = LibraryStartup(bookmarks: bookmarks)
        await reopened.start()
        #expect(reopened.phase == .ready(other))
    }

    @Test
    func staleBookmarkIsRenewedWhileAccessIsHeld() async throws {
        let saved = try await createSelection()
        let moved = root.appending(component: "Renamed.library", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: saved.url, to: moved)
        let active = Mutex(false)
        var stale = bookmarks
        stale.resolve = { _ in (moved, true) }
        stale.beginAccess = { url in
            #expect(url == moved)
            active.withLock { $0 = true }
            return { active.withLock { $0 = false } }
        }
        stale.make = { url in
            #expect(active.withLock { $0 })
            return try JSONEncoder().encode(url)
        }
        let startup = LibraryStartup(bookmarks: stale)
        await startup.start()
        let expected = LibraryPackage.Descriptor(url: moved, id: saved.id)
        #expect(startup.phase == .ready(expected))
        #expect(!active.withLock { $0 })
        let reopened = LibraryStartup(bookmarks: bookmarks)
        await reopened.start()
        #expect(reopened.phase == .ready(expected))
    }

    @Test
    func inaccessibleBookmarkAndCancelledChoiceKeepTheSelection() async throws {
        let saved = try await createSelection()
        var denied = bookmarks
        denied.beginAccess = { _ in nil }
        let startup = LibraryStartup(bookmarks: denied)
        await startup.start()
        #expect(startup.phase == .locate)
        startup.chooseAnother()
        let other = root.appending(component: "Other.library")
        try await LibraryPackage.create(at: other)
        let selection = Task { await startup.open(other) }
        selection.cancel()
        await selection.value
        #expect(startup.phase == .choosing)
        let reopened = LibraryStartup(bookmarks: bookmarks)
        await reopened.start()
        #expect(reopened.phase == .ready(saved))
    }

    @Test
    func occupiedDestinationAndFailedOpenPreserveTheSelection() async throws {
        let saved = try await createSelection()
        let data = try Data(contentsOf: bookmarks.file)
        var unavailable = bookmarks
        unavailable.resolve = { _ in throw CocoaError(.fileReadNoSuchFile) }
        let startup = LibraryStartup(bookmarks: unavailable)
        await startup.start()
        #expect(startup.phase == .locate)
        startup.chooseAnother()
        await startup.create(in: root)
        #expect(startup.phase.failure != nil)
        #expect(try await LibraryPackage.open(at: saved.url) == saved)
        startup.retryChoice()
        let missing = root.appending(component: "Private.library")
        await startup.open(missing)
        let message = try #require(startup.phase.failure)
        #expect(!message.contains(missing.lastPathComponent))
        #expect(!message.contains(root.path))
        #expect(try Data(contentsOf: bookmarks.file) == data)
    }

    @Test
    func failedBookmarkCreationPreservesTheLastGoodSelection() async throws {
        let saved = try await createSelection()
        let other = root.appending(component: "Other.library")
        try await LibraryPackage.create(at: other)
        var failing = bookmarks
        failing.resolve = { _ in throw CocoaError(.fileReadUnknown) }
        let releases = Mutex(0)
        failing.beginAccess = { _ in
            { releases.withLock { $0 += 1 } }
        }
        failing.make = { _ in throw CocoaError(.fileWriteUnknown) }
        let startup = LibraryStartup(bookmarks: failing)
        await startup.start()
        startup.chooseAnother()
        await startup.open(other)
        #expect(startup.phase.failure != nil)
        #expect(releases.withLock { $0 } == 1)
        let reopened = LibraryStartup(bookmarks: bookmarks)
        await reopened.start()
        #expect(reopened.phase == .ready(saved))
    }

    @Test(arguments: [false, true], [false, true])
    func failedSaveOffersTheCorrectRetry(creating: Bool, retry: Bool) async throws {
        let saved = try await createSelection()
        let selection = try Data(contentsOf: bookmarks.file)
        let dir = root.appending(component: "Other", directoryHint: .isDirectory)
        let package = dir.appending(component: "sleeve.library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        if !creating { try await LibraryPackage.create(at: package) }
        var storage = bookmarks
        let fail = Mutex(true)
        storage.make = { url in
            if fail.withLock({ $0 }) { throw CocoaError(.fileWriteUnknown) }
            return try JSONEncoder().encode(url)
        }
        let startup = LibraryStartup(bookmarks: storage)
        await startup.start()
        startup.chooseAnother()
        func select() async {
            if creating { await startup.create(in: dir) } else { await startup.open(package) }
        }
        await select()
        let message = creating ? "Could not save access to the new library. Choose New Library to try again."
            : "Could not save access to this library. Open it again to retry."
        #expect(startup.phase == .failed(message))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == (creating ? [] : ["sleeve.library"]))
        #expect(try Data(contentsOf: bookmarks.file) == selection)
        startup.retryChoice()
        #expect(startup.phase == .choosing && startup.canCancelChoice)
        if retry {
            fail.withLock { $0 = false }
            await select()
            let opened = try await LibraryPackage.open(at: package)
            #expect(startup.phase == .ready(opened))
            let active = try #require(try await bookmarks.load())
            #expect(try await bookmarks.reopen(active) == opened)
        } else {
            startup.cancelChoice()
            #expect(startup.phase == .ready(saved))
            #expect(try Data(contentsOf: bookmarks.file) == selection)
        }
    }
}

private extension LibraryStartup.Phase {
    var failure: String? {
        if case let .failed(message) = self { message } else { nil }
    }
}
