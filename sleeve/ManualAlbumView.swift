import SwiftUI

@MainActor
struct ManualAlbumView: View {
    let artists: [LibraryArtist]
    let isSaving: Bool
    let cancel: () -> Void
    let submit: (StoredAlbum) -> Void

    @State private var draft = ManualAlbumDraft()
    @State private var creatingArtist = false
    @State private var choosingArtist = false
    @FocusState private var focus: ManualFocus?

    var body: some View {
        GeometryReader { proxy in
            let stacked = proxy.size.width < 880
            let compact = proxy.size.width < 520
            VStack(spacing: 0) {
                header(compact: compact)
                editor(stacked: stacked, compact: compact, inline: stacked && proxy.size.width >= 800)
                footer(narrow: proxy.size.width < 650)
            }
        }
        .frame(minWidth: 360, minHeight: 320)
        .background(Color(red: 0.12, green: 0.12, blue: 0.13))
        .disabled(isSaving)
        .onAppear { focus = .title }
    }

    private func header(compact: Bool) -> some View {
        let discs = draft.discs.count
        let tracks = draft.discs.reduce(0) { $0 + $1.tracks.count }
        let discCount = discs == 1 ? "1 disc" : "\(discs) discs"
        return HStack(spacing: 12) {
            if !compact {
                HStack(spacing: 9) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: 17))
                        .accessibilityHidden(true)
                    Text("sleeve").font(.system(size: 20, weight: .bold))
                }
                Divider().frame(height: 18)
            }
            Text("Add album")
                .font(.system(size: 16, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Text("\(discCount) \u{00B7} \(ManualTrackList.countLabel(tracks))")
                .font(.system(size: 14, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, compact ? 16 : 24)
        .frame(height: compact ? 44 : 55)
        .background(.white.opacity(0.04))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func editor(stacked: Bool, compact: Bool, inline: Bool) -> some View {
        let layout = stacked
            ? AnyLayout(VStackLayout(spacing: 0))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
        return ScrollViewReader { reader in
            ScrollView {
                layout {
                    details(stacked: stacked, compact: compact, inline: inline)
                        .padding(compact ? 16 : 24)
                        .frame(width: stacked ? nil : 344)
                        .overlay(alignment: .bottom) {
                            if stacked { Divider() }
                        }
                    ManualTrackList(discs: $draft.discs, focus: $focus, stacked: stacked, compact: compact)
                        .padding(compact ? 16 : 24)
                }
            }
            .background(alignment: .leading) {
                if !stacked {
                    Color.white.opacity(0.025)
                        .frame(width: 344)
                        .overlay(alignment: .trailing) {
                            Rectangle()
                                .fill(.separator)
                                .frame(width: 1)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                }
            }
            .onChange(of: focus) {
                if let focus {
                    reader.scrollTo(focus, anchor: focus == .artistName ? .center : nil)
                }
            }
            .onChange(of: stacked) {
                if let focus { reader.scrollTo(focus) }
            }
        }
    }

    private func details(stacked: Bool, compact: Bool, inline: Bool) -> some View {
        let layout = stacked
            ? AnyLayout(HStackLayout(alignment: .top, spacing: compact ? 12 : 20))
            : AnyLayout(VStackLayout(spacing: 20))
        let coverSize: CGFloat = stacked ? (compact ? 56 : 122) : 182
        return layout {
            AlbumCover(image: nil)
                .frame(width: coverSize, height: coverSize)
            VStack(alignment: .leading, spacing: stacked ? 16 : 20) {
                albumFields(compact: compact)
                if !stacked { Divider() }
                ManualArtistCredits(
                    artists: artists, credits: $draft.credits, creating: $creatingArtist, choosing: $choosingArtist,
                    focus: $focus, stacked: stacked, inline: inline
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func albumFields(compact: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Album title").foregroundStyle(.secondary)
                ManualTextField(text: $draft.title, focus: $focus, field: .title, label: "Album title",
                                identifier: "manual.title", prompt: "Album title")
                    .onSubmit { focus = .year }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Year").foregroundStyle(.secondary)
                ManualTextField(text: $draft.year, focus: $focus, field: .year, label: "Release year, optional",
                                identifier: "manual.year", prompt: "Optional")
                    .onSubmit {
                        if creatingArtist {
                            focus = .artistName
                        } else if let track = draft.discs.first?.tracks.first {
                            focus = .track(track.id)
                        }
                    }
            }
            .frame(width: compact ? 82 : 100)
        }
        .font(.system(size: 13, weight: .semibold))
    }

    private func footer(narrow: Bool) -> some View {
        let layout = narrow
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 16))
        let issue = creatingArtist ? "Create or cancel the new artist." : draft.validationError
        return layout {
            Text(isSaving ? "Saving album…" : issue ?? "")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Cancel", action: cancel)
                    .keyboardShortcut(creatingArtist || choosingArtist ? nil : .cancelAction)
                    .accessibilityIdentifier("manual.cancel")
                Button("Add to library") {
                    guard !isSaving, !creatingArtist, let album = try? draft.makeAlbum() else { return }
                    submit(album)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("manual.save")
                .disabled(issue != nil)
            }
            .controlSize(.large)
            .fixedSize()
        }
        .padding(.horizontal, narrow ? 16 : 24)
        .padding(.vertical, narrow ? 10 : 14)
        .background(.white.opacity(0.04))
        .overlay(alignment: .top) { Divider() }
    }
}

enum ManualFocus: Hashable {
    case title
    case year
    case artistName
    case track(UUID)
    case duration(UUID)
}

struct ManualTextField: View {
    @Binding var text: String
    @FocusState.Binding var focus: ManualFocus?
    let field: ManualFocus
    let label: String
    let identifier: String
    let prompt: String
    var plain = false
    var centered = false

    var body: some View {
        let active = focus == field
        let shape = RoundedRectangle(cornerRadius: 5)
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .focused($focus, equals: field)
            .multilineTextAlignment(centered ? .center : .leading)
            .foregroundStyle(.primary)
            .frame(minWidth: 0, maxWidth: .infinity)
            .background(alignment: centered ? .center : .leading) {
                if text.isEmpty {
                    Text(prompt)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .font(.system(size: 15))
            .padding(.horizontal, 9)
            .frame(height: 34)
            .background {
                shape.fill(.black.opacity(plain && !active ? 0 : 0.24))
                    .contentShape(Rectangle())
                    .onTapGesture { focus = field }
            }
            .overlay {
                if active || !plain {
                    shape.strokeBorder(active ? Color.primary : Color(white: 0.33), lineWidth: active ? 2 : 1)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
            .id(field)
    }
}
