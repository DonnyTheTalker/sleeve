import Foundation
import Observation

@MainActor
@Observable
final class AlbumRemoval: Identifiable {
    struct Summary {
        let title: String
        let details: String
        let lost: String
        let scores: String
        let shared: String
        let joint: String
        let hasSharedSongs: Bool
        let isJoint: Bool

        init(_ preview: AlbumStore.RemovalPreview) {
            func count(_ value: Int, _ noun: String) -> String {
                "\(value) \(noun)" + (value == 1 ? "" : "s")
            }
            title = preview.title
            let credits = preview.credits.map(\.name).joined(separator: ", ")
            let songs = count(preview.removedRecordingCount + preview.retainedRecordingCount, "song")
            details = [credits, preview.year.map(String.init), songs].compactMap(\.self).joined(separator: " \u{00B7} ")
            lost = count(preview.removedAlbumCount, "album") + " and " + count(preview.removedRecordingCount, "song")
            scores = count(preview.removedScoreCount, "score")
            shared = count(preview.retainedRecordingCount, "shared song")
            joint = count(preview.retainedJointAlbumCount, "joint album")
            hasSharedSongs = preview.retainedRecordingCount > 0
            isJoint = Set(preview.credits.map(\.id)).count > 1
        }
    }

    let id = UUID()
    let album: StoredAlbum
    fileprivate let artist: UUID?
    fileprivate let page: UUID
    private var preview: AlbumStore.RemovalPreview?
    private enum State { case reviewing, submitted, discarded }
    private var state = State.reviewing
    private(set) var error: String?
    private(set) var missing = false

    fileprivate init(album: StoredAlbum, artist: UUID?, page: UUID) {
        self.album = album
        self.artist = artist
        self.page = page
    }

    var summary: Summary? { preview.map(Summary.init) }
    var canConfirm: Bool { preview != nil && state == .reviewing && error == nil }
    var failedSave: Bool { state == .submitted && error != nil }
    private var needsPreview: Bool { preview == nil && state == .reviewing && error == nil }

    func discard() {
        state = .discarded
        preview = nil
    }

    fileprivate func load(from store: AlbumStore) async {
        guard needsPreview else { return }
        do {
            let impact = try await store.previewRemoval(of: album.id)
            guard let current = try await store.album(id: album.id) else {
                throw AlbumStore.RemovalError.missingAlbum
            }
            guard impact.title.utf8.elementsEqual(album.title.utf8), impact.year == album.year,
                  impact.credits == album.credits, current == album
            else { throw AlbumStore.RemovalError.stale }
            guard !Task.isCancelled, needsPreview else { return }
            preview = impact
        } catch {
            guard !Task.isCancelled, needsPreview else { return }
            missing = error as? AlbumStore.RemovalError == .missingAlbum
            self.error = "Could not verify this album. Cancel and check the library."
        }
    }

    fileprivate func admit() -> AlbumStore.RemovalPreview? {
        guard canConfirm else { return nil }
        state = .submitted
        return preview
    }

    fileprivate func failed(_ failure: any Error, in store: AlbumStore?) async {
        preview = nil
        let current = try? await store?.album(id: album.id)
        missing = current == nil
        error = failure is AlbumStore.RemovalError
            ? "The library changed. Cancel and review the album again."
            : "Could not confirm removal. Cancel and check the library before trying again."
    }

    @concurrent
    fileprivate func neighbor(in store: AlbumStore) async -> UUID? {
        guard let artist, let rows = try? await store.summaries() else { return nil }
        return LibraryArtist.neighbor(afterRemoving: album, for: artist, in: rows)
    }
}

extension LibraryStartup {
    var removal: AlbumRemoval? { albumPage.removal }

    @discardableResult
    func beginRemoval(of album: StoredAlbum, page: UUID) -> AlbumRemoval? {
        guard case .ready = phase, artwork != nil, canChangeLibrary, page == pageID,
              selectedAlbumID == album.id else { return nil }
        if let artist = selectedArtistID, !album.credits.contains(where: { $0.id == artist }) { return nil }
        let request = AlbumRemoval(album: album, artist: selectedArtistID, page: page)
        albumPage.removal = request
        return request
    }

    func loadRemoval(_ request: AlbumRemoval) async {
        guard removal === request, case let .ready(library) = phase,
              let store = try? await albumStore(for: library), removal === request else { return }
        await request.load(from: store)
    }

    func endRemoval(_ request: AlbumRemoval) {
        guard removal === request, !isSaving, case let .ready(library) = phase else { return }
        albumPage.removal = nil
        if request.missing {
            selectAlbum(nil, in: library)
        } else if request.error != nil {
            albumPage.resetPage()
            artwork?.resetPage()
        }
        processFinderRequests()
    }

    @discardableResult
    func submitRemoval(_ request: AlbumRemoval) -> Task<Bool, Never>? {
        guard removal === request, case let .ready(library) = phase, isIdle, pageID == request.page,
              selectedAlbumID == request.album.id, selectedArtistID == request.artist,
              let preview = request.admit() else { return nil }
        return saveEditorChange { [self] session in
            var store: AlbumStore?
            do {
                let current = try await AlbumStore(writer: session.value.writer)
                store = current
                try await current.removeAlbum(confirming: preview)
                // A failed navigation read after commit falls back to Artists, never to a retry.
                let next = await request.neighbor(in: current)
                updateSelection(next, artist: request.artist, in: library)
                return true
            } catch {
                await request.failed(error, in: store)
                return false
            }
        }
    }
}
