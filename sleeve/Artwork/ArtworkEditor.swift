import SwiftUI

extension EnvironmentValues {
    @Entry var artistRemovals: [UUID: ArtistRemoval] = [:]
}

private extension ArtworkStore.Owner {
    var isPortrait: Bool {
        if case .portrait = self { true } else { false }
    }
}

struct ArtworkMenu: View {
    let owner: ArtworkStore.Owner
    var jointArtist: String?
    var retry: (() -> Void)?
    var hasSelection = true
    let edit: () -> Void
    @Environment(\.titleActions) private var titles

    @Environment(\.artworkLibrary) private var library
    @Environment(\.artistRemovals) private var removals

    private var artistRemoval: ArtistRemoval? {
        guard library != nil, case let .portrait(artist, album) = owner,
              let action = removals[artist], action.album?.id == album else { return nil }
        return action
    }

    var menuLabel: String {
        guard owner.isPortrait else { return "Album actions" }
        return jointArtist.map { "Artist actions for \($0)" } ?? "Artist actions"
    }

    var actionTitle: String {
        guard owner.isPortrait else { return "Change Cover…" }
        return jointArtist.map { "Change Artist Photo for \($0)…" } ?? "Change Artist Photo…"
    }

    var body: some View {
        let rename = renameAction(for: titles)
        if let retry {
            ArtworkReadWarning(title: failureTitle, retry: retry)
        }
        if retry == nil || rename != nil || artistRemoval != nil {
            menu(rename: rename)
                .disabled(!hasSelection && rename == nil && artistRemoval == nil)
        }
    }

    func renameAction(for titles: TitleActions?) -> (() -> Void)? {
        guard case let .cover(edition, album) = owner, let titles,
              titles.album.id == album, titles.album.edition.id == edition else { return nil }
        return { titles.open(track: nil) }
    }

    var failureTitle: String {
        guard owner.isPortrait else { return "Could not load the cover" }
        return jointArtist.map { "Could not load the photo for \($0)" } ?? "Could not load the artist photo"
    }

    private func menu(rename: (() -> Void)?) -> some View {
        Menu {
            if let rename {
                Button("Rename Album…", systemImage: "pencil", action: rename)
            }
            Button(actionTitle, systemImage: "photo", action: edit)
                .accessibilityLabel(actionTitle)
                .disabled(!hasSelection)
            if rename != nil, let titles {
                Divider()
                Button("Remove Album…", systemImage: "trash", role: .destructive) {
                    titles.startup.beginRemoval(of: titles.album, page: titles.page)
                }
            } else if let artistRemoval, let library {
                Divider()
                Button(artistRemoval.menuTitle, systemImage: "trash", role: .destructive) {
                    library.startup.beginRemoval(of: artistRemoval)
                }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(menuLabel)
        .accessibilityLabel(menuLabel)
        .accessibilityIdentifier(owner.isPortrait ? "artist.actions" : "album.actions")
    }
}

private struct ArtworkReadWarning: View {
    let title: String
    let retry: () -> Void
    @State private var showing = false

    var body: some View {
        let message = "If retrying fails, check access and reopen the library."
        Button { showing = true } label: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.borderless)
        .help("\(title). \(message)")
        .accessibilityLabel(title)
        .accessibilityHint(message)
        .accessibilityIdentifier("artwork.readError")
        .alert(title, isPresented: $showing) {
            Button("Retry", action: retry)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(message)
        }
    }
}

/// One value per presentation. Never resolve a different target from current navigation on submit.
@MainActor
struct ArtworkEdit: Identifiable {
    let id = UUID()
    let selection: ArtworkStore.Selection
    let name: String
    let draft: ArtworkDraft

    init(selection: ArtworkStore.Selection, name: String, preview: ArtworkPreview?) {
        self.selection = selection
        self.name = name
        draft = ArtworkDraft(current: preview, hasOriginal: selection.hasOriginal)
    }
}

extension ArtworkDraft {
    var cancelShortcut: KeyboardShortcut { isClearing ? .defaultAction : .cancelAction }
    var applyShortcut: KeyboardShortcut? { isClearing ? nil : .defaultAction }
}

struct ArtworkEditor: View {
    let edit: ArtworkEdit
    let start: (ArtworkStore.Selection, ArtworkChange) -> Task<Bool, Never>?
    @Environment(\.dismiss) private var dismiss

    private var draft: ArtworkDraft { edit.draft }
    private var portrait: Bool { edit.selection.owner.isPortrait }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "square.stack.3d.up").font(.system(size: 17)).accessibilityHidden(true)
                Text("sleeve").font(.system(size: 20, weight: .bold))
                Divider().frame(height: 18)
                Text(portrait ? "Change artist photo" : "Change cover")
                    .font(.system(size: 16, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, minHeight: 55, alignment: .leading)
            .background(.white.opacity(0.04))
            Divider()
            HStack(spacing: 20) {
                picture
                    .frame(minWidth: 140, idealWidth: 210, maxWidth: 210)
                    .artworkLabel("artwork.preview", portrait: portrait, preview: draft.preview,
                                  fallback: draft.unavailable ? "Unavailable" : "Placeholder")
                    .artworkDrop { draft }
                    .overlay {
                        if draft.busy, !draft.choosing { ProgressView().controlSize(.small) }
                    }
                VStack(alignment: .leading, spacing: 8) {
                    Text(edit.name)
                        .font(.system(size: 22, weight: .bold))
                        .lineLimit(3)
                        .help(edit.name)
                    if let image = draft.preview {
                        Text(verbatim: "\(image.width) × \(image.height) px")
                            .foregroundStyle(.secondary)
                    } else if draft.unavailable {
                        Text("Image unavailable").foregroundStyle(.secondary)
                    }
                    ArtworkFileButton(draft: draft)
                        .padding(.top, 20)
                }
                .frame(minWidth: 125, maxWidth: .infinity, alignment: .leading)
            }
            .padding(22)
            if let error = draft.error {
                Text(error)
                    .foregroundStyle(.orange)
                    .padding([.horizontal, .bottom])
                    .accessibilityIdentifier("artwork.error")
            }
            Divider()
            footer
        }
        .frame(minWidth: 360, idealWidth: 440, maxWidth: 440)
        .background(Color(red: 0.12, green: 0.12, blue: 0.13))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("artwork.editor")
        .interactiveDismissDisabled()
        .onExitCommand(perform: cancel)
        .onDisappear { draft.cancelImport() }
        .onChange(of: draft.error) {
            if let error = draft.error { AccessibilityNotification.Announcement(error).post() }
        }
    }

    @ViewBuilder private var picture: some View {
        if portrait {
            ArtistPortrait(name: edit.name, image: draft.preview?.image, ratio: 1)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        } else {
            AlbumCover(image: draft.preview?.image)
        }
    }

    private var applyLabel: String {
        if draft.isClearing { return portrait ? "Clear Photo" : "Clear Cover" }
        return portrait ? "Use Photo" : "Use Cover"
    }

    private func cancel() {
        guard draft.canDismiss else { return }
        draft.cancelImport()
        dismiss()
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Clear", action: draft.clear)
                .disabled(!draft.canClear || !draft.editable)
                .accessibilityIdentifier("artwork.clear")
            Spacer(minLength: 0)
            Button("Cancel", role: .cancel, action: cancel)
                .keyboardShortcut(draft.cancelShortcut)
                .disabled(!draft.canDismiss)
                .accessibilityIdentifier("artwork.cancel")
            Button(applyLabel) {
                guard let write = draft.submit({ start(edit.selection, $0) }) else { return }
                Task {
                    if await write.value { dismiss() }
                }
            }
            .keyboardShortcut(draft.applyShortcut)
            .onKeyPress(.return, phases: [.down, .repeat]) { _ in
                guard draft.isClearing else { return .ignored }
                cancel()
                return .handled
            }
            .disabled(!draft.canSubmit)
            .accessibilityIdentifier("artwork.apply")
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.white.opacity(0.04))
    }
}
