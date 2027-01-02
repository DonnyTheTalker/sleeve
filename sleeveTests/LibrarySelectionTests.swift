@testable import sleeve
import XCTest

final class LibrarySelectionTests: XCTestCase {
    @MainActor
    func testDirectPanelsKeepTheCurrentWriterUntilConfirmation() async throws {
        let files = FileManager.default
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        let first = root.appending(component: "First", directoryHint: .isDirectory)
        let second = root.appending(component: "Second", directoryHint: .isDirectory)
        let shortcut = root.appending(component: "Shortcut")
        let selected = shortcut.appending(component: "Albums", directoryHint: .isDirectory)
        let originalFolder = first.appending(component: "Albums", directoryHint: .isDirectory)
        try files.createDirectory(at: originalFolder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: second.appending(component: "Albums"), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: shortcut, withDestinationURL: second)
        let bookmarks = LibraryBookmarks(
            file: root.appending(component: "selection.plist"),
            musicDirectory: root.appending(component: "Music"),
            make: { try JSONEncoder().encode($0) },
            resolve: { try (JSONDecoder().decode(URL.self, from: $0), false) },
            beginAccess: { _ in {} }
        )
        let startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        await startup.create(in: originalFolder)
        let original = try activeLibrary(startup)
        let saved = try Data(contentsOf: bookmarks.file)
        let store = try await startup.albumStore(for: original)
        startup.artistFilter = "coast"
        for choice in [LibrarySelection.create, .open] {
            await startup.accept(choice, url: nil, from: .ready(original))
            let current = try await startup.albumStore(for: original)
            let reused = (current.writer as AnyObject) === (store.writer as AnyObject)
            XCTAssertTrue(reused)
            XCTAssertEqual(startup.artistFilter, "coast")
            XCTAssertEqual(try Data(contentsOf: bookmarks.file), saved)
        }
        startup.beginManualEntry(in: original)
        let entry = try XCTUnwrap(startup.manualEntry)
        await startup.accept(.create, url: selected, from: .ready(original))
        await startup.revealLibrary(original) { _ in XCTFail("Revealed during editing") }
        XCTAssertEqual(try activeLibrary(startup), original)
        XCTAssertEqual(try Data(contentsOf: bookmarks.file), saved)
        startup.cancelManualEntry(entry)
        await startup.accept(.create, url: selected, from: .ready(original))
        let created = try activeLibrary(startup)
        XCTAssertNotEqual(created.id, original.id)
        XCTAssertEqual(created.url.deletingLastPathComponent().path, selected.path)
        XCTAssertEqual(startup.artistFilter, "")
        try await checkReveal(startup, original: original, created: created, shortcut: shortcut, redirect: first)
        let reopened = LibraryStartup(bookmarks: bookmarks)
        await reopened.start()
        XCTAssertEqual(try activeLibrary(reopened), original)
    }

    @MainActor
    private func checkReveal(
        _ startup: LibraryStartup, original: LibraryPackage.Descriptor,
        created: LibraryPackage.Descriptor, shortcut: URL, redirect: URL
    ) async throws {
        _ = try await startup.albumStore(for: created)
        var revealed: [URL] = []
        await startup.revealLibrary(original) { revealed.append($0) }
        await startup.revealLibrary(created) { revealed.append($0) }
        XCTAssertEqual(revealed, [created.url])
        await startup.accept(.open, url: original.url, from: .ready(original))
        XCTAssertEqual(try activeLibrary(startup), created)
        let files = FileManager.default
        try files.removeItem(at: shortcut)
        try files.createSymbolicLink(at: shortcut, withDestinationURL: redirect)
        XCTAssertEqual(created.url.resolvingSymlinksInPath().path, original.url.resolvingSymlinksInPath().path)
        await startup.revealLibrary(created) { _ in XCTFail("Revealed a redirected package") }
        await startup.accept(.open, url: original.url, from: .ready(created))
        XCTAssertEqual(try activeLibrary(startup), original)
        _ = try await startup.albumStore(for: original)
        await startup.revealLibrary(created) { revealed.append($0) }
        await startup.revealLibrary(original) { revealed.append($0) }
        XCTAssertEqual(revealed, [created.url, original.url])
        startup.chooseAnother()
        await startup.revealLibrary(original) { _ in XCTFail("Revealed while choosing") }
        let closed = await withCheckedContinuation { continuation in
            let deferred = startup.deferTermination { continuation.resume(returning: $0) }
            if !deferred { continuation.resume(returning: false) }
        }
        XCTAssertTrue(closed)
    }

    @MainActor
    private func activeLibrary(_ startup: LibraryStartup) throws -> LibraryPackage.Descriptor {
        guard case let .ready(library) = startup.phase else { throw LibraryPackage.OpenError.inaccessible }
        return library
    }
}
