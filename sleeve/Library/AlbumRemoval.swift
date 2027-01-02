import Foundation
import Observation

@MainActor
@Observable
final class AlbumRemoval: Identifiable {
    fileprivate enum Preview {
        case album(AlbumStore.RemovalPreview)
        case artist(AlbumStore.ArtistRemovalPreview, titles: [String])

        @concurrent
        static func forArtist(_ action: ArtistRemoval, in store: AlbumStore) async throws -> Self {
            let item = try await action.preview(in: store)
            let releases = item.removedAlbums.sorted { lhs, rhs in
                if lhs.year != rhs.year { return (lhs.year ?? .max) < (rhs.year ?? .max) }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            let titles = releases.map { album in
                album.year.map { "\(album.title) (\($0))" } ?? album.title
            }
            return .artist(item, titles: titles)
        }

        func remove(from store: AlbumStore) async throws {
            switch self {
            case let .album(preview): try await store.removeAlbum(confirming: preview)
            case let .artist(preview, _): try await store.removeSoloAlbums(confirming: preview)
            }
        }
    }

    struct Summary {
        let title: String
        let removedAlbums: [String]
        let details: String
        let lost: String
        let scores: String
        let shared: String
        let joint: String
        let hasSharedSongs: Bool
        let isJoint: Bool
        let retained: String?

        fileprivate init(_ preview: Preview) {
            func count(_ value: Int, _ noun: String) -> String {
                "\(value) \(noun)" + (value == 1 ? "" : "s")
            }
            let albums: String, removed: Int, kept: Int, scoreCount: Int, jointCount: Int
            let metadata: [String]
            switch preview {
            case let .album(item):
                title = item.title
                removedAlbums = []
                albums = count(item.removedAlbumCount, "album")
                metadata = [item.credits.map(\.name).joined(separator: ", "), item.year.map(String.init)]
                    .compactMap(\.self)
                isJoint = Set(item.credits.map(\.id)).count > 1
                retained = nil
                removed = item.removedRecordingCount
                kept = item.retainedRecordingCount
                scoreCount = item.removedScoreCount
                jointCount = item.retainedJointAlbumCount
            case let .artist(item, titles):
                title = item.artistName
                removedAlbums = titles
                jointCount = item.retainedJointAlbumCount
                albums = count(item.removedAlbumCount, jointCount > 0 ? "solo album" : "album")
                metadata = [albums]
                isJoint = false
                let credit = jointCount > 0 ? "stays in your library." : "stays credited on saved songs."
                retained = item.retainsArtist ? "\(item.artistName) \(credit)" : nil
                removed = item.removedRecordingCount
                kept = item.retainedRecordingCount
                scoreCount = item.removedScoreCount
            }
            details = (metadata + [count(removed + kept, "song")]).joined(separator: " \u{00B7} ")
            lost = albums + " and " + count(removed, "song")
            scores = count(scoreCount, "score")
            shared = count(kept, "shared song")
            joint = count(jointCount, "joint album")
            hasSharedSongs = kept > 0
        }
    }

    let id = UUID()
    let album: StoredAlbum?
    let artistRemoval: ArtistRemoval?
    fileprivate let artist: UUID?
    fileprivate let page: UUID
    private var preview: Preview?
    private enum State { case reviewing, submitted, discarded }
    private var state = State.reviewing
    private(set) var error: String?
    private(set) var missing = false

    fileprivate init(album: StoredAlbum?, artist: UUID?, page: UUID, artistRemoval: ArtistRemoval? = nil) {
        self.album = album
        self.artistRemoval = artistRemoval
        self.artist = artist
        self.page = page
    }

    var heading: String { artistRemoval?.heading ?? "Remove album?" }
    var confirmTitle: String { artistRemoval?.confirmTitle ?? "Remove Album" }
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
            let impact: Preview
            if let artistRemoval {
                impact = try await .forArtist(artistRemoval, in: store)
            } else if let album {
                let item = try await store.previewRemoval(of: album.id)
                guard item.title.utf8.elementsEqual(album.title.utf8), item.year == album.year,
                      item.credits == album.credits else { throw AlbumStore.RemovalError.stale }
                impact = .album(item)
            } else {
                throw AlbumStore.RemovalError.stale
            }
            if let album, try await store.album(id: album.id) != album { throw AlbumStore.RemovalError.stale }
            guard !Task.isCancelled, needsPreview else { return }
            preview = impact
        } catch {
            let unavailable = await missingOrigin(in: store)
            guard !Task.isCancelled, needsPreview else { return }
            missing = unavailable
            self.error = "Could not verify the selection. Cancel and check the library."
        }
    }

    fileprivate func admit() -> Preview? {
        guard canConfirm else { return nil }
        state = .submitted
        return preview
    }

    private func missingOrigin(in store: AlbumStore?) async -> Bool {
        guard let album else { return false }
        guard let current = try? await store?.album(id: album.id) else { return true }
        guard let artist else { return false }
        return !current.credits.contains { $0.id == artist }
    }

    fileprivate func failed(_ failure: any Error, in store: AlbumStore?) async {
        preview = nil
        missing = await missingOrigin(in: store)
        error = failure is AlbumStore.RemovalError
            ? "The library changed. Cancel and review the selection again."
            : "Could not confirm removal. Cancel and check the library before trying again."
    }

    @concurrent
    fileprivate func neighbor(in store: AlbumStore) async -> UUID? {
        guard let album, let artist, let rows = try? await store.summaries() else { return nil }
        if let artistRemoval, !artistRemoval.soloIDs.contains(album.id) {
            return rows.first { $0.id == album.id && $0.credits.contains { $0.id == artist } }?.id
        }
        return LibraryArtist.neighbor(afterRemoving: album, for: artist, in: rows)
    }
}

extension LibraryStartup {
    var removal: AlbumRemoval? { albumPage.removal }

    @discardableResult
    func beginRemoval(of action: ArtistRemoval) -> AlbumRemoval? {
        guard case .ready = phase, artwork != nil, canChangeLibrary, pageID == action.page,
              !needsArtistReload, selectedAlbumID == action.album?.id,
              selectedArtistID == (action.album == nil ? nil : action.artistID) else { return nil }
        let request = AlbumRemoval(album: action.album, artist: selectedArtistID, page: action.page,
                                   artistRemoval: action)
        albumPage.removal = request
        return request
    }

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
              selectedAlbumID == request.album?.id, selectedArtistID == request.artist,
              let preview = request.admit() else { return nil }
        return saveEditorChange { [self] session in
            var store: AlbumStore?
            do {
                let current = try await AlbumStore(writer: session.value.writer)
                store = current
                try await preview.remove(from: current)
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
