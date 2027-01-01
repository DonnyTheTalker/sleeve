import Foundation
import GRDB
import Observation

@MainActor
@Observable
final class LibraryStartup {
    enum Phase: Equatable {
        case choosing
        case busy
        case ready(LibraryPackage.Descriptor)
        case locate
        case failed(String)
    }

    private(set) var phase: Phase = .busy
    private(set) var selectedAlbumID: UUID?
    private let bookmarks: LibraryBookmarks?
    #if DEBUG
        private(set) var lifecycle: LibraryLifecycleFixture?
    #endif
    private var didStart = false
    private var pendingFinderURLs: [URL] = []
    private var writer: Task<DatabaseQueue, Error>?
    private var closing: Task<Void, Error>?
    private var pendingSaves = 0
    private var terminationReply: (@MainActor (Bool) -> Void)?
    private(set) var saveFailure: String?
    private var expectedID: UUID?
    private var previousLibrary: LibraryPackage.Descriptor?

    var hasStorage: Bool {
        bookmarks != nil
    }

    var canCancelChoice: Bool {
        phase == .choosing && previousLibrary != nil
    }

    var isSaving: Bool { pendingSaves > 0 }
    var canChangeLibrary: Bool { !isSaving && saveFailure == nil && terminationReply == nil }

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
        let opening = writer ?? Task { try await bookmarks.writer(for: library) }
        writer = opening
        let queue: DatabaseQueue
        do {
            queue = try await opening.value
        } catch {
            if writer == opening { writer = nil }
            throw error
        }
        guard writer == opening, phase == .ready(library), terminationReply == nil else { throw CancellationError() }
        return AlbumStore(writer: queue)
    }

    /// Changing libraries and quitting can overlap. Close once, even if a window still retains the queue.
    private func closeWriter() async throws {
        guard let writer else { return }
        if let closing { return try await closing.value }
        let task = Task.detached {
            if let queue = try? await writer.value { try queue.close() }
        }
        closing = task
        defer { closing = nil }
        try await task.value
        self.writer = nil
    }

    func selectAlbum(_ id: UUID?, in library: LibraryPackage.Descriptor) {
        guard phase == .ready(library), canChangeLibrary else { return }
        selectedAlbumID = id
    }

    /// The window can close while the model still owns a live transaction.
    func ratingSaves(for albumID: UUID, in library: LibraryPackage.Descriptor) -> AlbumWorkspaceModel.SaveScope {
        AlbumWorkspaceModel.SaveScope(begin: { [self] in
            guard phase == .ready(library), selectedAlbumID == albumID, terminationReply == nil else { return false }
            pendingSaves += 1
            return true
        }, end: finishSave)
    }

    func deferTermination(_ reply: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard isSaving || writer != nil else { return false }
        guard terminationReply == nil else { return true }
        terminationReply = reply
        if !isSaving { closeAndReply() }
        return true
    }

    private func closeAndReply() {
        Task {
            if saveFailure == nil {
                do {
                    try await closeWriter()
                } catch {
                    saveFailure = "Could not close the library."
                }
            }
            let reply = terminationReply
            terminationReply = nil
            reply?(saveFailure == nil)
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

    private func processFinderRequests() {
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
            selectedAlbumID = nil
            previousLibrary = nil
            expectedID = nil
            finish(.ready(opened))
        } catch is CancellationError where selection != .finder {
            finish(previous)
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
