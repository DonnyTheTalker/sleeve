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
    #if DEBUG
        @State private var fixture: ArtworkFixture?
    #endif

    init(startup: LibraryStartup, library: LibraryPackage.Descriptor) {
        self.startup = startup
        self.library = library
        #if DEBUG
            _fixture = State(initialValue: startup.lifecycle.map {
                ArtworkFixture($0, names: ProcessInfo.processInfo.environment["SLEEVE_UI_TEST_ARTWORK"])
            })
        #endif
    }

    private var editor: Binding<ArtworkEdit?> {
        let current = startup.artworkEdit
        return Binding(get: { startup.artworkEdit }, set: { value in
            if value == nil, let current { startup.endArtworkEdit(current) }
        })
    }

    var body: some View {
        ZStack {
            switch page {
            case .loading:
                if !startup.isIdle {
                    ProgressView("Saving changes")
                } else {
                    ProgressView("Loading library")
                        .task { await load() }
                }
            case let .artists(artists):
                ArtistsView(
                    artists: artists, filter: $artistFilter,
                    addAlbum: { startup.beginManualEntry(in: library) },
                    openAlbum: { startup.selectAlbum($0.albumID, in: library, artistID: $0.artistID) }
                )
                .manualAlbumSheet(for: startup.manualEntry) { entry in
                    ManualAlbumSheet(startup: startup, entry: entry)
                }
            case let .album(model):
                AlbumWorkspaceView(model: model, cover: { _ in nil }, portrait: nil, artistID: startup.selectedArtistID)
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
        .onChange(of: startup.selectedAlbumID) { page = .loading }
        .onChange(of: startup.needsArtistReload) {
            if startup.needsArtistReload { page = .loading }
        }
        .sheet(item: editor) { edit in
            ArtworkEditor(edit: edit) { _, change in
                startup.submitArtwork(change, from: edit)
            }
        }
        .environment(\.artworkLibrary, ArtworkLibrary(startup: startup, library: library))
        #if DEBUG
            .environment(\.artworkFixture, fixture)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("library.\(library.id.uuidString)", isEnabled: startup.lifecycle != nil)
        #endif
    }

    private func select(_ id: UUID?) {
        startup.selectAlbum(id, in: library)
    }

    private func load() async {
        let id = startup.selectedAlbumID
        do {
            let next: Page
            if let id {
                let albums = try await startup.albumStore(for: library)
                guard let album = try await albums.album(id: id) else { throw AlbumStore.StoreError.incompleteAlbum }
                let saves = startup.ratingSaves(for: id, in: library)
                next = .album(AlbumWorkspaceModel(albums: [album], ratings: RatingStore(writer: albums.writer),
                                                  saves: saves))
            } else {
                next = try await .artists(startup.artists(in: library))
            }
            guard !Task.isCancelled, startup.phase == .ready(library) else { return }
            page = next
        } catch {
            guard !Task.isCancelled, startup.phase == .ready(library) else { return }
            page = .failed
        }
    }
}

extension LibraryStartup {
    func artists(in library: LibraryPackage.Descriptor) async throws -> [LibraryArtist] {
        let store = try await albumStore(for: library)
        let session = artwork?.id
        let refreshing = needsArtistReload
        let artists = try await Self.loadArtists(from: store)
        guard !Task.isCancelled, phase == .ready(library), artwork?.id == session,
              refreshing == needsArtistReload else { throw CancellationError() }
        if refreshing { didReloadArtists() }
        return artists
    }

    private nonisolated static func loadArtists(from store: AlbumStore) async throws -> [LibraryArtist] {
        try await LibraryArtist.grouped(store.summaries())
    }
}

extension ArtistsView {
    /// Keep the grid and its independently scrolled album lists mounted under the sheet.
    func manualAlbumSheet(
        for entry: LibraryStartup.ManualEntry?, @ViewBuilder content: (LibraryStartup.ManualEntry) -> some View
    ) -> some View {
        disabled(entry != nil)
            .allowsHitTesting(entry == nil)
            .accessibilityHidden(entry != nil)
            .opacity(entry == nil ? 1 : 0)
            .overlay {
                if let entry {
                    content(entry)
                        .id(entry.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .focusSection()
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Add album")
                        .accessibilityAddTraits(.isModal)
                }
            }
    }
}

@MainActor
private struct ManualAlbumSheet: View {
    let startup: LibraryStartup
    let entry: LibraryStartup.ManualEntry

    private enum ArtistList {
        case loading
        case ready([LibraryArtist])
        case failed
    }

    @State private var list: ArtistList = .loading

    var body: some View {
        switch list {
        case .loading:
            VStack(spacing: 16) {
                ProgressView("Loading artists")
                cancelButton
            }
            .task { await loadArtists() }
        case .failed:
            VStack(spacing: 16) {
                Label("Could not load artists.", systemImage: "exclamationmark.triangle")
                HStack {
                    cancelButton
                    Button("Try Again") { list = .loading }
                }
            }
        case let .ready(artists):
            ManualAlbumView(
                artists: artists, isSaving: startup.isSaving, readPaste: pasteReader,
                cancel: { startup.cancelManualEntry(entry) },
                submit: { startup.submitManualAlbum($0.album, cover: $0.cover, from: entry) }
            )
            #if DEBUG
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("manual.paste.fixture", isEnabled: startup.lifecycle != nil)
            #endif
        }
    }

    private var pasteReader: () -> String {
        #if DEBUG
            if startup.lifecycle != nil { return { "1. 1979\n2. bay" } }
        #endif
        return { NSPasteboard.general.string(forType: .string) ?? "" }
    }

    private var cancelButton: some View {
        Button("Cancel") { startup.cancelManualEntry(entry) }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("manual.cancel")
    }

    private func loadArtists() async {
        do {
            let store = try await startup.albumStore(for: entry.library)
            let artists = try await store.manualArtists()
            guard !Task.isCancelled, startup.manualEntry == entry else { return }
            list = .ready(artists)
        } catch {
            guard !Task.isCancelled, startup.manualEntry == entry else { return }
            list = .failed
        }
    }
}
