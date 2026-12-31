import Foundation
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
    private let bookmarks: LibraryBookmarks?
    private var didStart = false
    private var expectedID: UUID?
    private var previousLibrary: LibraryPackage.Descriptor?

    var canCancelChoice: Bool {
        phase == .choosing && previousLibrary != nil
    }

    init() {
        #if DEBUG
            let environment = ProcessInfo.processInfo.environment
            let mode = environment["SLEEVE_UI_TEST"]
            if mode != nil || environment.keys.contains(where: { $0.hasPrefix("XCTest") }) {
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

    func start() async {
        guard !didStart, let bookmarks else { return }
        didStart = true
        do {
            guard let saved = try await bookmarks.load() else {
                phase = .choosing
                return
            }
            expectedID = saved.id
            if let opened = try await bookmarks.reopen(saved) {
                expectedID = nil
                phase = .ready(opened)
            } else {
                phase = .locate
            }
        } catch {
            phase = .failed(message(for: error))
        }
    }

    func create(in parent: URL) async {
        guard phase == .choosing else { return }
        await select(parent, creating: true)
    }

    func open(_ url: URL) async {
        guard phase == .choosing || phase == .locate else { return }
        await select(url, creating: false)
    }

    func chooseAnother() {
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

    private func select(_ url: URL, creating: Bool) async {
        guard let bookmarks else { return }
        let previous = phase
        phase = .busy
        do {
            let opened = try await bookmarks.select(url, creating: creating, expectedID: expectedID)
            previousLibrary = nil
            expectedID = nil
            phase = .ready(opened)
        } catch is CancellationError {
            phase = previous
        } catch {
            phase = .failed(message(for: error))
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
