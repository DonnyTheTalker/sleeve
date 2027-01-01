import SwiftUI

@MainActor
struct LibraryWorkspace: View {
    let startup: LibraryStartup
    let library: LibraryPackage.Descriptor

    private enum Page {
        case loading
        case artists([LibraryArtist])
        case album(AlbumWorkspaceModel)
        case failed
    }

    @State private var page: Page = .loading
    @State private var artistFilter = ""

    var body: some View {
        ZStack {
            switch page {
            case .loading:
                if startup.isSaving {
                    ProgressView("Saving ratings")
                } else {
                    ProgressView("Loading library")
                        .task { await load() }
                }
            case let .artists(artists):
                ArtistsView(artists: artists, filter: $artistFilter) { select($0) }
            case let .album(model):
                AlbumWorkspaceView(model: model, cover: { _ in nil }, portrait: nil)
                    .toolbar {
                        ToolbarItem(placement: .navigation) {
                            Button("Artists", systemImage: "chevron.left") { select(nil) }
                                .accessibilityLabel("Artists")
                                .disabled(model.isBusy || !startup.canChangeLibrary)
                        }
                    }
            case .failed:
                ContentUnavailableView {
                    Label("Album data unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Check the library location and permissions.")
                } actions: {
                    if startup.selectedAlbumID != nil {
                        Button("Artists") { select(nil) }
                    }
                    Button("Try Again") { page = .loading }
                }
            }
        }
        #if DEBUG
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.\(library.id.uuidString)", isEnabled: startup.lifecycle != nil)
        #endif
    }

    private func select(_ id: UUID?) {
        startup.selectAlbum(id, in: library)
        page = .loading
    }

    private func load() async {
        let id = startup.selectedAlbumID
        do {
            let albums = try await startup.albumStore(for: library)
            let next: Page
            if let id {
                guard let album = try await albums.album(id: id) else { throw AlbumStore.StoreError.incompleteAlbum }
                let saves = startup.ratingSaves(for: id, in: library)
                next = .album(AlbumWorkspaceModel(albums: [album], ratings: RatingStore(writer: albums.writer),
                                                  saves: saves))
            } else {
                next = try await .artists(Self.loadArtists(from: albums))
            }
            guard !Task.isCancelled, startup.phase == .ready(library) else { return }
            page = next
        } catch {
            guard !Task.isCancelled, startup.phase == .ready(library) else { return }
            page = .failed
        }
    }

    private nonisolated static func loadArtists(from store: AlbumStore) async throws -> [LibraryArtist] {
        try await LibraryArtist.grouped(store.summaries())
    }
}
