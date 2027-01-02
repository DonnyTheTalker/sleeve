import Foundation
import Observation

@MainActor
@Observable
final class LibraryStartup {
    private(set) var phase: Phase = .busy
    var artistFilter = ""
    private(set) var selectedAlbumID: UUID?
    private(set) var selectedArtistID: UUID?
    let albumPage = AlbumPage()
    private(set) var manualEntry: ManualEntry?
    private let bookmarks: LibraryBookmarks?
    #if DEBUG
        private(set) var lifecycle: LibraryLifecycleFixture?
    #endif
    private var didStart = false
    private var pendingFinderURLs: [URL] = []
    private var pendingSelection: SavedSelection?
    private var unconfirmedAlbumID: UUID?
    private var session: Task<LibraryPackage.Session, Error>?
    private(set) var artwork: ArtworkSession?
    private var closing: Task<Void, Error>?
    private var pendingSaves = 0
    private var terminationReply: (@MainActor (Bool) -> Void)?
    private(set) var saveFailure: String?
    private var expectedID: UUID?
    private var previousLibrary: LibraryPackage.Descriptor?

    var hasStorage: Bool { bookmarks != nil }
    var canCancelChoice: Bool { phase == .choosing && previousLibrary != nil }
    var isSaving: Bool { pendingSaves > 0 }
    var needsArtistReload: Bool { manualEntry == nil && unconfirmedAlbumID != nil }
    var isTerminating: Bool { terminationReply != nil }
    var isIdle: Bool { !isSaving && saveFailure == nil && !isTerminating }

    init() {
        #if DEBUG
            let environment = ProcessInfo.processInfo.environment
            let mode = environment["SLEEVE_UI_TEST"]
            let session = environment["SLEEVE_UI_TEST_SESSION"]
            if mode != nil || session != nil || environment.keys.contains(where: { $0.hasPrefix("XCTest") }) {
                if let fixture = LibraryLifecycleFixture(mode: mode, session: session) {
                    lifecycle = fixture
                    bookmarks = fixture.bookmarks
                    return
                }
                bookmarks = nil
                switch mode {
                case "artists":
                    let url = URL(filePath: "/Test.library", directoryHint: .isDirectory)
                    phase = .ready(.init(url: url, id: UUID()))
                case "locate": phase = .locate
                default: phase = .choosing
                }
                return
            }
        #endif
        bookmarks = LibraryBookmarks(
            file: URL.applicationSupportDirectory.appending(component: "LastLibrary.plist"),
            musicDirectory: .musicDirectory
        )
    }

    init(bookmarks: LibraryBookmarks) {
        self.bookmarks = bookmarks
    }

    func albumStore(for library: LibraryPackage.Descriptor) async throws -> AlbumStore {
        guard phase == .ready(library), terminationReply == nil, let bookmarks else { throw CancellationError() }
        let opening = session ?? Task { try await bookmarks.session(for: library) }
        session = opening
        let opened: LibraryPackage.Session
        do {
            opened = try await opening.value
        } catch {
            if session == opening { session = nil }
            throw error
        }
        guard session == opening, phase == .ready(library), terminationReply == nil else { throw CancellationError() }
        if artwork == nil { artwork = ArtworkSession(store: opened.artwork) }
        return AlbumStore(writer: opened.writer)
    }

    /// Changing libraries and quitting can overlap. Close once, even if a window still retains the queue.
    private func closeWriter() async throws {
        guard let session else { return }
        if let closing { return try await closing.value }
        let task = Task.detached {
            if let opened = try? await session.value { try opened.writer.close() }
        }
        closing = task
        defer { closing = nil }
        try await task.value
        artwork?.resetPage()
        artwork = nil
        albumPage.resetPage()
        manualEntry = nil
        unconfirmedAlbumID = nil
        self.session = nil
    }

    func selectAlbum(_ id: UUID?, in library: LibraryPackage.Descriptor, artistID: UUID? = nil) {
        guard phase == .ready(library), canChangeLibrary,
              selectedAlbumID != id || selectedArtistID != artistID else { return }
        updateSelection(id, artist: artistID, in: library)
    }

    /// The window can close while the model still owns a live transaction.
    func ratingSaves(for albumID: UUID, in library: LibraryPackage.Descriptor) -> AlbumWorkspaceModel.SaveScope {
        let sessionID = artwork?.id, ratings = albumPage.ratingID
        return AlbumWorkspaceModel.SaveScope(begin: { [self] in
            guard phase == .ready(library), selectedAlbumID == albumID, !isTerminating, artwork?.id == sessionID,
                  albumPage.ratingID == ratings, artworkEdit == nil, !albumPage.isEditing else { return false }
            pendingSaves += 1
            return true
        }, end: finishSave)
    }

    func deferTermination(_ reply: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard isSaving || session != nil else { return false }
        guard terminationReply == nil else { return true }
        terminationReply = reply
        if !isSaving { closeAndReply() }
        return true
    }

    private func closeAndReply() {
        // Acknowledging a failure before the task runs must not approve a pending Quit.
        let failed = saveFailure != nil || artwork?.failed == true || albumPage.failedSave
        Task {
            if !failed {
                do {
                    try await closeWriter()
                } catch {
                    saveFailure = "Could not close the library."
                }
            }
            let reply = terminationReply
            terminationReply = nil
            let allowed = !failed && saveFailure == nil
            reply?(allowed)
            if !allowed { processFinderRequests() }
        }
    }

    private func finishSave(_ error: String?) {
        if let error { saveFailure = error }
        pendingSaves -= 1
        guard !isSaving else { return }
        if terminationReply != nil {
            closeAndReply()
        } else {
            processFinderRequests()
        }
    }

    func acknowledgeSaveFailure() {
        saveFailure = nil
        processFinderRequests()
    }
}

extension LibraryStartup {
    func start() async {
        guard !didStart, let bookmarks else { return }
        didStart = true
        do {
            guard let saved = try await bookmarks.load() else {
                finish(.choosing)
                return
            }
            expectedID = saved.id
            if let opened = try await bookmarks.reopen(saved) {
                expectedID = nil
                finish(.ready(opened))
            } else {
                finish(.locate)
            }
        } catch {
            finish(.failed(message(for: error)))
        }
    }

    func openFromFinder(_ url: URL) {
        #if DEBUG
            guard lifecycle == nil else { return }
        #endif
        guard hasStorage, url.isFileURL else { return }
        pendingFinderURLs.append(url)
        processFinderRequests()
    }

    func processFinderRequests() {
        guard !pendingFinderURLs.isEmpty, canChangeLibrary, !didStart || phase != .busy else { return }
        didStart = true
        finish(phase)
    }

    func create(in parent: URL) async {
        guard phase == .choosing else { return }
        await select(parent, via: .create)
    }

    func open(_ url: URL) async {
        guard phase == .choosing || phase == .locate else { return }
        await select(url, via: .open)
    }

    func chooseAnother() {
        guard canChangeLibrary else { return }
        switch phase {
        case let .ready(library): previousLibrary = library
        case .locate: expectedID = nil
        default: return
        }
        phase = .choosing
    }

    func revealLibrary(_ library: LibraryPackage.Descriptor, using reveal: (URL) -> Void) async {
        guard phase == .ready(library), canChangeLibrary, let session,
              let opened = try? await session.value, await opened.hasCurrentPackage(),
              self.session == session, phase == .ready(library), canChangeLibrary else { return }
        reveal(library.url)
    }

    func cancelChoice() {
        guard phase == .choosing, let previousLibrary else { return }
        self.previousLibrary = nil
        phase = .ready(previousLibrary)
    }

    func retryChoice() {
        guard case .failed = phase else { return }
        phase = expectedID == nil ? .choosing : .locate
    }

    /// Wait for the current write (including stale bookmark renewal) before opening the next URL.
    private func finish(_ result: Phase) {
        guard !pendingFinderURLs.isEmpty else {
            pendingSelection = nil
            phase = result
            return
        }
        if case let .ready(library) = result { previousLibrary = library }
        let url = pendingFinderURLs.removeFirst()
        phase = .busy
        Task { await select(url, via: .finder) }
    }

    private enum Selection {
        case create, open, finder
    }

    private func select(_ url: URL, via selection: Selection) async {
        guard let bookmarks else { return }
        let previous = phase
        if selection != .finder { phase = .busy }
        do {
            try await closeWriter()
            let opened = try await bookmarks.select(
                url, creating: selection == .create, expectedID: selection == .open ? expectedID : nil
            )
            #if DEBUG
                if selection == .create { try await lifecycle?.seedIfRequested(opened) }
            #endif
            // Validate every Finder open, including copies that share the original UUID.
            if selection == .finder, let target = pendingSelection {
                let samePackage = opened.id == target.library.id && opened.url.path == target.library.url.path
                selectedAlbumID = samePackage ? target.albumID : nil
                selectedArtistID = samePackage ? target.artistID : nil
            } else {
                selectedAlbumID = nil
                selectedArtistID = nil
            }
            previousLibrary = nil
            expectedID = nil
            artistFilter = ""
            finish(.ready(opened))
        } catch is CancellationError where selection != .finder {
            finish(previous)
        } catch LibraryBookmarks.Failure.cannotSave where selection == .create {
            // A failed rollback is reported separately as CleanupFailure.
            finish(.failed("Could not save access to the new library. Choose New Library to try again."))
        } catch {
            finish(.failed(message(for: error)))
        }
    }

    private func message(for error: any Error) -> String {
        switch error {
        case LibraryBookmarks.Failure.differentLibrary:
            "This is a different library. Choose another library to switch."
        case LibraryBookmarks.Failure.cannotSave:
            "Could not save access to this library. Open it again to retry."
        case LibraryBookmarks.Failure.nestedLibrary:
            "Choose a folder outside an existing library."
        case LibraryBookmarks.Failure.invalidMusicFolder:
            "The sleeve folder in Music must be a regular folder, not a link."
        case LibraryBookmarks.Failure.inTrash:
            "Move the item out of the Trash or choose another location."
        case LibraryPackage.OpenError.unsupportedVersion:
            "This library needs a compatible version of sleeve."
        case LibraryPackage.OpenError.damagedDatabase:
            "The library database is damaged. The original was left untouched."
        case LibraryPackage.OpenError.invalidPackage:
            "The selected folder is not a valid sleeve library."
        case let error as POSIXError where error.code == .EEXIST:
            "This folder already contains sleeve.library. Choose a different folder."
        default:
            "Could not access the library. Check its location and permissions."
        }
    }
}

extension LibraryStartup {
    private struct SavedSelection {
        let library: LibraryPackage.Descriptor
        let albumID: UUID
        let artistID: UUID?
    }

    struct ManualEntry: Equatable {
        let id = UUID()
        let library: LibraryPackage.Descriptor
    }

    func beginManualEntry(in library: LibraryPackage.Descriptor) {
        guard phase == .ready(library), selectedAlbumID == nil, canChangeLibrary,
              !needsArtistReload, artwork != nil else { return }
        manualEntry = ManualEntry(library: library)
    }

    func cancelManualEntry(_ entry: ManualEntry) {
        guard manualEntry == entry, isIdle else { return }
        manualEntry = nil
        processFinderRequests()
    }

    func didReloadArtists() { unconfirmedAlbumID = nil }

    @discardableResult
    func submitManualAlbum(
        _ album: StoredAlbum, cover: ArtworkOriginal? = nil, from entry: ManualEntry
    ) -> Task<Void, Never>? {
        guard manualEntry == entry, phase == .ready(entry.library), selectedAlbumID == nil,
              isIdle, let session else { return nil }
        // Quit can arrive before the task starts. Register now and keep the Artists writer.
        pendingSaves += 1
        return Task {
            let uncertain = "Could not confirm the save. Check the library before adding this album again."
            do {
                let opened = try await session.value
                // Manual drafts generate new IDs on every submit. Never retry an uncertain insertion blindly.
                guard await canRetryInsertion() else { return finishSave(uncertain) }
                unconfirmedAlbumID = album.id
                try await opened.artwork.insert(album, cover: cover)
                unconfirmedAlbumID = nil
                let artist = album.credits.count == 1 ? album.credits.first?.id : nil
                updateSelection(album.id, artist: artist, in: entry.library)
                manualEntry = nil
                finishSave(nil)
            } catch {
                let retryable = await canRetryInsertion()
                if retryable { unconfirmedAlbumID = nil }
                finishSave(retryable ? "Could not add the album to the library." : uncertain)
            }
        }
    }

    func updateSelection(_ id: UUID?, artist: UUID?, in library: LibraryPackage.Descriptor) {
        artwork?.resetPage()
        albumPage.resetPage(keepingRatings: selectedAlbumID == id && removal == nil)
        selectedAlbumID = id
        selectedArtistID = id == nil ? nil : artist
        if isSaving, let id, !pendingFinderURLs.isEmpty {
            pendingSelection = .init(library: library, albumID: id, artistID: artist)
        }
    }

    private func canRetryInsertion() async -> Bool {
        guard let unconfirmedAlbumID else { return true }
        do {
            guard let opened = try await session?.value else { return false }
            return try await AlbumStore(writer: opened.writer).album(id: unconfirmedAlbumID) == nil
        } catch { return false }
    }

    /// Register before the input handler returns. Editors report errors inline.
    func saveEditorChange(
        _ save: @escaping @MainActor (Task<LibraryPackage.Session, Error>) async -> Bool
    ) -> Task<Bool, Never>? {
        guard let session, isIdle, case .ready = phase else { return nil }
        pendingSaves += 1
        return Task {
            defer { finishSave(nil) }
            return await save(session)
        }
    }
}
