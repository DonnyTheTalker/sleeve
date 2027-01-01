import SwiftUI
import UniformTypeIdentifiers

extension ArtworkPreview {
    var image: Image { Image(decorative: bitmap, scale: 1) }
}

struct ArtistPortrait: View {
    let name: String
    let image: Image?
    let ratio: CGFloat
    var compact = false

    var body: some View {
        Color(white: 0.035)
            .aspectRatio(ratio, contentMode: .fit)
            .overlay {
                if let image {
                    image.resizable().scaledToFill()
                } else {
                    let words = name.split(maxSplits: 2, whereSeparator: \.isWhitespace)
                    Text(String(words.prefix(2).compactMap(\.first)).uppercased())
                        .font(.system(size: compact ? 12 : 150, weight: .black).width(.expanded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.1)
                        .foregroundStyle(Color(white: 0.84))
                        .padding(compact ? 3 : 12)
                }
            }
            .clipped()
            .grayscale(1)
            .accessibilityHidden(true)
    }
}

@MainActor
extension View {
    func artworkDrop(_ open: @escaping () -> ArtworkDraft?) -> some View {
        modifier(ArtworkDrop(open: open))
    }
}

private struct ArtworkDrop: ViewModifier {
    let open: () -> ArtworkDraft?
    @Environment(\.isEnabled) private var enabled
    #if DEBUG
        @Environment(\.artworkFixture) private var fixture
    #endif
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .overlay {
                if targeted, enabled {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
                #if DEBUG
                    guard fixture == nil, !ArtworkFixture.testing else { return false }
                #endif
                guard enabled, providers.count == 1, let provider = providers.first,
                      provider.canLoadObject(ofClass: URL.self),
                      let draft = open(), let ticket = draft.beginImport() else { return false }
                // Request the Finder URL itself, not a transcoded image or a temporary representation.
                _ = provider.loadObject(ofClass: URL.self) { @Sendable [weak draft] url, error in
                    let file = error == nil ? url : nil
                    Task { @MainActor in
                        draft?.receive(file, ticket: ticket)
                    }
                }
                return true
            }
    }
}

struct ArtworkFileButton: View {
    @Bindable var draft: ArtworkDraft
    var compact = false
    @State private var ticket: UUID?
    #if DEBUG
        @Environment(\.artworkFixture) private var fixture
    #endif

    var body: some View {
        #if DEBUG
            if fixture != nil || ArtworkFixture.testing {
                let ready = fixture?.available == true
                Button { fixture?.pick(into: draft) } label: { label }
                    .buttonStyle(.borderless)
                    .disabled(!ready || !draft.editable)
                    .accessibilityIdentifier(ready ? "artwork.fromFile.fixture" : "artwork.fromFile.unavailable")
            } else {
                chooser
            }
        #else
            chooser
        #endif
    }

    @ViewBuilder private var label: some View {
        if compact {
            Label("From file…", systemImage: "folder").labelStyle(.iconOnly)
        } else {
            Label("From file…", systemImage: "folder")
        }
    }

    private var chooser: some View {
        Button {
            guard let request = draft.beginImport() else { return }
            ticket = request
            draft.choosing = true
        } label: { label }
            .buttonStyle(.borderless)
            .disabled(!draft.editable)
            .help("From file…")
            .accessibilityIdentifier("artwork.fromFile")
            .fileImporter(
                isPresented: $draft.choosing, allowedContentTypes: [.image], allowsMultipleSelection: false
            ) { result in
                draft.choosing = false
                draft.receive(try? result.get().first, ticket: ticket)
                ticket = nil
            } onCancellation: {
                draft.cancelImport()
                ticket = nil
            }
    }
}

struct ManualCoverField: View {
    let draft: ArtworkDraft
    let side: CGFloat

    var body: some View {
        VStack(spacing: 8) {
            AlbumCover(image: draft.preview?.image)
                .frame(width: side, height: side)
                .artworkLabel("manual.cover", preview: draft.preview)
                .artworkDrop { draft }
                .overlay {
                    if draft.busy, !draft.choosing { ProgressView().controlSize(.small).allowsHitTesting(false) }
                }
            HStack(spacing: 6) {
                ArtworkFileButton(draft: draft, compact: side < 110)
                if draft.canClear {
                    Button("Clear Cover", systemImage: "xmark.circle", action: draft.clear)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(!draft.editable)
                        .help("Clear Cover")
                        .accessibilityIdentifier("manual.clearCover")
                }
            }
            .foregroundStyle(.secondary)
        }
        .frame(width: side)
    }
}
