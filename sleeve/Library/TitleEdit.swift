import Foundation
import Observation

@MainActor
@Observable
final class TitleEdit: Identifiable {
    /// Observation must also invalidate Save for canonically equivalent but byte-distinct spellings.
    private struct Draft: Equatable {
        let text: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }
    }

    let id = UUID()
    let album: StoredAlbum
    let track: StoredAlbum.Track?
    let page: UUID
    private var preview: AlbumStore.SavedTitle?
    private var submitted = false
    private var input = Draft(text: "")
    private(set) var error: String?

    init?(album: StoredAlbum, page: UUID, track: StoredAlbum.Track?) {
        if let track, !album.edition.tracks.contains(track) { return nil }
        self.album = album
        self.page = page
        self.track = track
    }

    var draft: String { input.text }
    var original: String? { preview?.original }
    var editable: Bool { preview != nil && error == nil && !submitted }
    var failedSave: Bool { submitted && error != nil }
    var canSave: Bool {
        guard editable, let preview else { return false }
        return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !draft.utf8.elementsEqual(preview.current.utf8)
    }

    var impact: String? {
        guard track != nil, let count = preview?.affectedAlbumCount else { return nil }
        let scope = count == 1 ? "1 album" : "\(count) albums"
        return "This recording\u{2019}s title will change on \(scope)."
    }

    func update(_ text: String) {
        if editable { input = Draft(text: text) }
    }

    func restore() {
        if let original { update(original) }
    }

    fileprivate func load(from open: () async throws -> AlbumStore) async {
        guard preview == nil, error == nil else { return }
        do {
            let store = try await open()
            let saved = try await store.title(for: album, track: track)
            let displayed = track?.recording.title ?? album.title
            guard saved.current.utf8.elementsEqual(displayed.utf8), saved.affectedAlbumCount > 0 else {
                throw AlbumStore.TitleError.stale
            }
            guard !Task.isCancelled, preview == nil, error == nil else { return }
            preview = saved
            input = Draft(text: saved.current)
        } catch {
            guard !Task.isCancelled, preview == nil else { return }
            self.error = "Could not load the title. Cancel and reopen the editor."
        }
    }

    fileprivate func admit() -> Bool {
        guard canSave else { return false }
        submitted = true
        return true
    }

    fileprivate func save(in session: Task<LibraryPackage.Session, Error>) async -> Bool {
        guard submitted, let preview, error == nil else { return false }
        do {
            let store = try await AlbumStore(writer: session.value.writer)
            try await store.saveTitle(draft, replacing: preview)
            return true
        } catch AlbumStore.TitleError.stale, AlbumStore.TitleError.missingTarget {
            error = "The library changed. Cancel and reopen the editor to review the change."
        } catch {
            self.error = "Could not confirm the save. Cancel and check the title before trying again."
        }
        return false
    }
}

@MainActor
@Observable
final class AlbumPage {
    private(set) var id = UUID()
    private(set) var ratingID = UUID()
    fileprivate var edit: TitleEdit?
    var removal: AlbumRemoval? {
        didSet { oldValue?.discard() }
    }

    var isEditing: Bool { edit != nil || removal != nil }
    var failedSave: Bool { edit?.failedSave == true || removal?.failedSave == true }

    /// Switching the presenting artist changes the page, but not the album's rating scope.
    func resetPage(keepingRatings: Bool = false) {
        id = UUID()
        if !keepingRatings { ratingID = id }
        edit = nil
        removal = nil
    }
}

extension LibraryStartup {
    var titleEdit: TitleEdit? { albumPage.edit }
    var pageID: UUID { albumPage.id }

    @discardableResult
    func beginTitleEdit(on album: StoredAlbum, page: UUID, track: StoredAlbum.Track?) -> TitleEdit? {
        guard case .ready = phase, artwork != nil, canChangeLibrary, page == pageID,
              selectedAlbumID == album.id, let edit = TitleEdit(album: album, page: page, track: track)
        else { return nil }
        albumPage.edit = edit
        return edit
    }

    func loadTitle(_ edit: TitleEdit) async {
        guard titleEdit === edit, case let .ready(library) = phase else { return }
        await edit.load { try await albumStore(for: library) }
    }

    func endTitleEdit(_ edit: TitleEdit) {
        guard titleEdit === edit, !isSaving else { return }
        albumPage.edit = nil
        if edit.error != nil { albumPage.resetPage() }
        processFinderRequests()
    }

    @discardableResult
    func submitTitle(_ edit: TitleEdit) -> Task<Bool, Never>? {
        guard titleEdit === edit, case .ready = phase, isIdle,
              pageID == edit.page, selectedAlbumID == edit.album.id, edit.admit() else { return nil }
        return saveEditorChange { [albumPage] session in
            let committed = await edit.save(in: session)
            if committed { albumPage.resetPage() }
            return committed
        }
    }
}
