import Foundation
import Observation

struct ArtworkRequest: Equatable, Sendable {
    let owner: ArtworkStore.Owner
    let longestEdge: Int
    fileprivate let page: UUID
    fileprivate let invalidation: UUID?
}

struct ArtworkSnapshot: Sendable {
    let request: ArtworkRequest
    let selection: ArtworkStore.Selection
    let preview: ArtworkPreview?

    private init(request: ArtworkRequest, selection: ArtworkStore.Selection, preview: ArtworkPreview?) {
        self.request = request
        self.selection = selection
        self.preview = preview
    }

    @concurrent
    fileprivate static func load(_ request: ArtworkRequest, from store: ArtworkStore) async throws -> Self {
        let selection = try await store.selection(for: request.owner)
        var preview: ArtworkPreview?
        if selection.hasOriginal, let original = try await store.original(for: selection) {
            preview = try await ArtworkPreview.make(original, longestEdge: request.longestEdge)
            guard try await store.selection(for: request.owner) == selection else { throw ArtworkStore.Failure.stale }
        }
        return Self(request: request, selection: selection, preview: preview)
    }
}

@MainActor
@Observable
final class ArtworkSession {
    let id = UUID()
    private let store: ArtworkStore
    private var page = UUID()
    private(set) var edit: ArtworkEdit?
    private(set) var failed = false
    private var submitted = false
    private var invalidations: [Subject: UUID] = [:]
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []

    /// A portrait is shared across album contexts; a cover is shared across artist tiles.
    private enum Subject: Hashable {
        case portrait(UUID), cover(UUID)

        init(_ owner: ArtworkStore.Owner) {
            switch owner {
            case let .portrait(id, _): self = .portrait(id)
            case let .cover(id, _): self = .cover(id)
            }
        }
    }

    init(store: ArtworkStore) {
        self.store = store
    }

    func resetPage() {
        page = UUID()
        invalidations.removeAll()
        dismiss()
    }

    fileprivate func request(for owner: ArtworkStore.Owner, longestEdge: Int) -> ArtworkRequest {
        ArtworkRequest(owner: owner, longestEdge: longestEdge, page: page, invalidation: invalidations[Subject(owner)])
    }

    private func current(_ key: ArtworkRequest) -> Bool {
        key == request(for: key.owner, longestEdge: key.longestEdge)
    }

    fileprivate func load(_ key: ArtworkRequest) async -> ArtworkSnapshot? {
        guard current(key), !Task.isCancelled else { return nil }
        // A small grid thumbnail can require decoding the entire original. Bound peak memory.
        if reading {
            await withCheckedContinuation { waiting.append($0) }
        }
        reading = true
        defer {
            if waiting.isEmpty {
                reading = false
            } else {
                waiting.removeFirst().resume()
            }
        }
        guard current(key), !Task.isCancelled else { return nil }
        let result = try? await ArtworkSnapshot.load(key, from: store)
        return current(key) && !Task.isCancelled ? result : nil
    }

    fileprivate func begin(_ snapshot: ArtworkSnapshot, name: String) -> ArtworkDraft? {
        guard edit == nil, current(snapshot.request) else { return nil }
        let editor = ArtworkEdit(selection: snapshot.selection, name: name, preview: snapshot.preview)
        edit = editor
        return editor.draft
    }

    func dismiss() {
        edit?.draft.cancelImport()
        edit = nil
        submitted = false
        failed = false
    }

    func admit(_ editor: ArtworkEdit) -> Bool {
        guard edit?.id == editor.id, !submitted else { return false }
        submitted = true
        return true
    }

    func save(_ change: ArtworkChange, from editor: ArtworkEdit) async -> Bool {
        let selection = editor.selection
        // A stale selection or an uncertain commit also requires a fresh read before retry.
        defer { invalidations[Subject(selection.owner)] = UUID() }
        do {
            switch change {
            case let .replace(image): try await store.replace(selection, with: image)
            case .clear: try await store.clear(selection)
            }
            return true
        } catch {
            failed = true
            return false
        }
    }
}

extension LibraryStartup {
    var artworkEdit: ArtworkEdit? { artwork?.edit }

    func artworkRequest(
        for owner: ArtworkStore.Owner, in library: LibraryPackage.Descriptor, longestEdge: Int
    ) -> ArtworkRequest? {
        guard phase == .ready(library), !isTerminating, longestEdge > 0 else { return nil }
        switch owner {
        case let .cover(_, album):
            guard selectedAlbumID == nil || selectedAlbumID == album else { return nil }
        case let .portrait(artist, album):
            guard album == selectedAlbumID, album == nil || selectedArtistID == artist else { return nil }
        }
        return artwork?.request(for: owner, longestEdge: longestEdge)
    }

    func loadArtwork(_ request: ArtworkRequest) async -> ArtworkSnapshot? {
        guard let artwork, case .ready = phase, !isTerminating else { return nil }
        let snapshot = await artwork.load(request)
        guard self.artwork === artwork, case .ready = phase, !isTerminating else { return nil }
        return snapshot
    }

    @discardableResult
    func beginArtworkEdit(_ snapshot: ArtworkSnapshot, name: String) -> ArtworkDraft? {
        guard case .ready = phase, canChangeLibrary else { return nil }
        return artwork?.begin(snapshot, name: name)
    }

    func endArtworkEdit(_ edit: ArtworkEdit) {
        guard artworkEdit?.id == edit.id, !isSaving else { return }
        artwork?.dismiss()
        processFinderRequests()
    }

    func submitArtwork(_ change: ArtworkChange, from edit: ArtworkEdit) -> Task<Bool, Never>? {
        guard case .ready = phase, isIdle, let artwork, artwork.admit(edit) else { return nil }
        return saveEditorChange { _ in await artwork.save(change, from: edit) }
    }
}
