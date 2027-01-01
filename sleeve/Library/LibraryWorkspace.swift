import SwiftUI

@MainActor
struct LibraryWorkspace: View {
    let startup: LibraryStartup
    let library: LibraryPackage.Descriptor

    private enum Page {
        case loading
        case artists([AlbumStore.Summary])
        case album(AlbumWorkspaceModel)
        case failed
    }

    @State private var page: Page = .loading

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
            case let .artists(albums):
                if albums.isEmpty {
                    ArtistsView()
                } else {
                    savedAlbums(albums)
                }
            case let .album(model):
                AlbumWorkspaceView(model: model, cover: { _ in nil }, portrait: nil)
                    .toolbar {
                        ToolbarItem(placement: .navigation) {
                            Button("Artists", systemImage: "chevron.left") { select(nil) }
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

    private func savedAlbums(_ albums: [AlbumStore.Summary]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Artists")
                .font(.system(size: 34, weight: .semibold, design: .serif))
                .accessibilityAddTraits(.isHeader)
                .padding(.vertical, 18)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(albums.indices, id: \.self) { index in
                        let album = albums[index]
                        Button { select(album.id) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(album.credits.map(\.name).joined(separator: ", "))
                                    .font(.headline)
                                HStack {
                                    Text(album.title)
                                    if let year = album.year {
                                        Text(String(year)).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("library.album.\(index)")
                        Divider()
                    }
                }
            }
        }
        .padding(.horizontal, 24)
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
                next = try await .artists(albums.summaries())
            }
            guard !Task.isCancelled, startup.phase == .ready(library) else { return }
            page = next
        } catch {
            guard !Task.isCancelled, startup.phase == .ready(library) else { return }
            page = .failed
        }
    }
}
