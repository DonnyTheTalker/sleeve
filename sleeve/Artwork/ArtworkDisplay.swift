import SwiftUI

struct ArtworkLibrary {
    let startup: LibraryStartup
    let library: LibraryPackage.Descriptor
}

extension EnvironmentValues {
    @Entry var artworkLibrary: ArtworkLibrary?
    #if DEBUG
        @Entry var artworkFixture: ArtworkFixture?
    #endif
}

enum ArtworkRead<Key: Equatable, Value> {
    case loading
    case failed(Key)
    case verified(Key, Value)

    func value(for request: Key?) -> Value? {
        if case let .verified(key, value) = self, request == key { value } else { nil }
    }

    func failed(for request: Key?) -> Bool {
        if case let .failed(key) = self { request == key } else { false }
    }

    mutating func retry(_ request: Key?) {
        if failed(for: request) { self = .loading }
    }

    @MainActor
    static func load(
        _ key: Key, current: () -> Key?, read: @MainActor (Key) async -> Value?
    ) async -> Self? {
        guard !Task.isCancelled, current() == key else { return nil }
        for _ in 0 ..< 2 {
            let value = await read(key)
            guard !Task.isCancelled, current() == key else { return nil }
            if let value { return .verified(key, value) }
        }
        return .failed(key)
    }
}

/// The picture, its drop target and its menu must use the same physical selection.
struct ArtworkDisplay<Content: View>: View {
    let owner: ArtworkStore.Owner?
    let name: String
    let longestEdge: Int
    @ViewBuilder let content: (DisplayedArtwork?) -> Content

    @Environment(\.artworkLibrary) private var library
    @Environment(\.isEnabled) private var enabled
    @State private var read = ArtworkRead<ArtworkRequest, ArtworkSnapshot>.loading

    private var request: ArtworkRequest? {
        owner.flatMap { owner in
            library.flatMap { $0.startup.artworkRequest(for: owner, in: $0.library, longestEdge: longestEdge) }
        }
    }

    var body: some View {
        let key = request
        let visible = read.value(for: key)
        let failed = read.failed(for: key)
        let pending = enabled && !failed && visible == nil ? key : nil
        let item = library.flatMap { library in
            owner.map {
                DisplayedArtwork(owner: $0, name: name, snapshot: visible, startup: library.startup,
                                 retry: failed ? { read.retry(key) } : nil)
            }
        }
        // A failed request stays idle until Retry restores its task key.
        content(item)
            .task(id: pending) {
                guard let pending, let library, !Task.isCancelled else { return }
                read = .loading
                let result = await ArtworkRead.load(pending, current: { request }, read: { request in
                    let loaded = await library.startup.loadArtwork(request)
                    return loaded?.request == request ? loaded : nil
                })
                if let result, !Task.isCancelled { read = result }
            }
    }
}

@MainActor
struct DisplayedArtwork {
    let owner: ArtworkStore.Owner
    let name: String
    let snapshot: ArtworkSnapshot?
    let startup: LibraryStartup
    let retry: (() -> Void)?

    var image: Image? { snapshot?.preview?.image }

    private var fallback: String {
        guard let snapshot else { return retry == nil ? "Loading" : "Could not load artwork" }
        return snapshot.selection.hasOriginal ? "Unavailable" : "Placeholder"
    }

    private func open() -> ArtworkDraft? {
        guard let snapshot, snapshot.selection.owner == owner else { return nil }
        return startup.beginArtworkEdit(snapshot, name: name)
    }

    var menu: some View { menu(forJointAlbum: false) }

    func menu(forJointAlbum joint: Bool) -> some View {
        ArtworkMenu(
            owner: owner, jointArtist: joint ? name : nil, retry: retry, hasSelection: snapshot != nil
        ) { _ = open() }
            .disabled(!startup.canChangeLibrary)
    }

    func portrait(ratio: CGFloat) -> some View {
        ArtistPortrait(name: name, image: image, ratio: ratio)
            .artworkLabel("artwork.portrait", portrait: true, preview: snapshot?.preview, fallback: fallback)
            .artworkDrop(open)
    }

    var cover: some View {
        AlbumCover(image: image)
            .artworkLabel("artwork.cover", preview: snapshot?.preview, fallback: fallback)
            .artworkDrop(open)
    }
}

@MainActor
extension View {
    func artworkLabel(
        _ identifier: String, portrait: Bool = false, preview: ArtworkPreview?, fallback: String = "Placeholder"
    ) -> some View {
        let value = preview.map { "\($0.width) × \($0.height) px" } ?? fallback
        return accessibilityElement(children: .ignore)
            .accessibilityHidden(false)
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel(portrait ? "Artist photo" : "Album cover")
            .accessibilityValue(value)
            .accessibilityIdentifier(identifier)
    }
}
