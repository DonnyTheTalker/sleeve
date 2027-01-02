import SwiftUI

@MainActor
struct ManualAlbumView: View {
    struct Submission {
        let album: StoredAlbum
        let cover: ArtworkOriginal?
    }

    let artists: [LibraryArtist]
    let isSaving: Bool
    var readPaste: () -> String = { "" }
    let cancel: () -> Void
    let submit: (Submission) -> Void

    @State private var draft = ManualAlbumDraft()
    @State private var cover = ArtworkDraft()
    @State private var creatingArtist = false
    @State private var artistName = ""
    @State private var choosingArtist = false
    @State private var removingDisc: UUID?
    @State private var pasting: ManualPasteRequest?
    @State private var confirmingDiscard = false
    @State private var confirmingDuplicate = false
    @FocusState private var focus: ManualFocus?

    private var showingDialog: Bool {
        choosingArtist || removingDisc != nil || confirmingDiscard || confirmingDuplicate ||
            pasting != nil || cover.choosing
    }

    var body: some View {
        GeometryReader { proxy in
            let stacked = proxy.size.width < 880
            let compact = proxy.size.width < 520
            VStack(spacing: 0) {
                header(compact: compact)
                editor(stacked: stacked, compact: compact, inline: stacked && proxy.size.width >= 800)
                footer(narrow: proxy.size.width < 650)
            }
            .disabled(pasting != nil)
            .allowsHitTesting(pasting == nil)
            .accessibilityHidden(pasting != nil)
            .opacity(pasting == nil ? 1 : 0)
            .overlay {
                if let pasting {
                    pasteEditor(pasting)
                        .id(pasting.id)
                }
            }
            .background {
                ManualPasteShortcut(isPresenting: pasting != nil, perform: pasteFromKeyboard)
            }
        }
        .frame(minWidth: 360, minHeight: 320)
        .background(Color(red: 0.12, green: 0.12, blue: 0.13))
        .disabled(isSaving)
        .onAppear { focus = .title }
        .onDisappear { cover.cancelImport() }
        .onChange(of: cover.error) {
            if let error = cover.error { AccessibilityNotification.Announcement(error).post() }
        }
        .alert("Discard changes?", isPresented: $confirmingDiscard) {
            Button("Keep Editing", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
            Button("Discard", role: .destructive, action: cancel)
        } message: {
            Text("Unsaved changes to this album will be lost.")
        }
        .alert("Add as a separate album?", isPresented: $confirmingDuplicate) {
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
            Button("Add Anyway", action: save)
        } message: {
            Text("An album with this title by the same artist is already in your library.")
        }
    }

    private func header(compact: Bool) -> some View {
        let discs = draft.discs.count
        let tracks = draft.discs.reduce(0) { $0 + $1.trackCount }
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
                    ManualTrackList(
                        discs: $draft.discs, removingDisc: $removingDisc, focus: $focus,
                        stacked: stacked, compact: compact
                    ) { disc, number in
                        guard !isSaving, !showingDialog else { return }
                        pasting = ManualPasteRequest(disc: disc, number: number, source: readPaste(),
                                                     previousFocus: .disc(disc.id))
                    }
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
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { old, new in
                guard let focus, old.containerSize != new.containerSize || old.contentSize != new.contentSize else {
                    return
                }
                reader.scrollTo(focus)
            }
        }
    }

    private func details(stacked: Bool, compact: Bool, inline: Bool) -> some View {
        let layout = stacked
            ? AnyLayout(HStackLayout(alignment: .top, spacing: compact ? 12 : 20))
            : AnyLayout(VStackLayout(spacing: 20))
        let coverSize: CGFloat = stacked ? (compact ? 56 : 122) : 182
        return layout {
            ManualCoverField(draft: cover, side: coverSize)
                .disabled(showingDialog && !cover.choosing)
            VStack(alignment: .leading, spacing: stacked ? 16 : 20) {
                albumFields(compact: compact)
                if !stacked { Divider() }
                ManualArtistCredits(
                    artists: artists, credits: $draft.credits, creating: $creatingArtist, choosing: $choosingArtist,
                    name: $artistName, focus: $focus, stacked: stacked, inline: inline, showingDialog: showingDialog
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
        let shortcuts = !creatingArtist && !showingDialog
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                if let error = cover.error, !isSaving {
                    Text(error).foregroundStyle(.orange).accessibilityIdentifier("manual.artworkError")
                }
                Text(isSaving ? "Saving album…" : issue ?? "").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Cancel", action: requestCancel)
                    .keyboardShortcut(shortcuts ? .cancelAction : nil)
                    .accessibilityIdentifier("manual.cancel")
                ManualSaveButton(action: requestSave)
                    .disabled(issue != nil || showingDialog || cover.busy)
            }
            .controlSize(.large)
            .fixedSize()
        }
        .padding(.horizontal, narrow ? 16 : 24)
        .padding(.vertical, narrow ? 10 : 14)
        .background(.white.opacity(0.04))
        .overlay(alignment: .top) { Divider() }
    }

    private func pasteFromKeyboard() -> Bool {
        guard !isSaving, !showingDialog,
              let request = ManualPasteRequest.fromKeyboard(discs: draft.discs, focus: focus, readPaste: readPaste)
        else { return false }
        pasting = request
        return true
    }

    private func pasteEditor(_ request: ManualPasteRequest) -> some View {
        ManualPasteView(request: request, album: draft, cover: cover.preview) {
            request.cancel(current: &pasting, focus: &focus)
        } apply: { preview, mode in
            guard pasting?.id == request.id, draft.apply(preview, to: request.disc.id, mode: mode),
                  let disc = draft.discs.first(where: { $0.id == request.disc.id }) else { return }
            pasting = nil
            focus = disc.tracks.suffix(preview.rows.count).first.map { .track($0.id) }
        }
    }
}

private extension ManualAlbumView {
    func requestCancel() {
        guard !isSaving, !showingDialog else { return }
        cover.cancelImport()
        if draft.hasChanges || !artistName.isEmpty || cover.replacement != nil {
            confirmingDiscard = true
        } else {
            cancel()
        }
    }

    func requestSave() {
        guard !isSaving, !showingDialog, !cover.busy, !creatingArtist, draft.validationError == nil else { return }
        if draft.isDuplicate(in: artists) {
            confirmingDuplicate = true
        } else {
            save()
        }
    }

    func save() {
        guard !isSaving, !creatingArtist, !cover.busy, pasting == nil, let album = try? draft.makeAlbum()
        else { return }
        submit(Submission(album: album, cover: cover.replacement))
    }
}

struct ManualSaveButton: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context _: Context) -> SaveButton {
        let button = SaveButton(frame: .zero)
        button.title = "Add to library"
        button.bezelStyle = .push
        button.target = button
        button.action = #selector(SaveButton.activate)
        button.controlSize = .large
        button.bezelColor = .controlAccentColor
        button.focusRingType = .exterior
        button.setAccessibilityLabel(button.title)
        button.setAccessibilityIdentifier("manual.save")
        return button
    }

    func updateNSView(_ button: SaveButton, context: Context) {
        button.isEnabled = context.environment.isEnabled
        button.onSave = action
    }

    final class SaveButton: NSButton {
        var onSave: (() -> Void)?

        /// Allow direct focus without overriding the system Tab order.
        override var acceptsFirstResponder: Bool { isEnabled }

        @objc func activate() {
            onSave?()
        }

        override func keyDown(with event: NSEvent) {
            if window?.firstResponder === self, handleReturn(event, modifiers: []) { return }
            super.keyDown(with: event)
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            // A Return key equivalent would make this the window's default button.
            handleReturn(event, modifiers: .command) || super.performKeyEquivalent(with: event)
        }

        private func handleReturn(_ event: NSEvent, modifiers: NSEvent.ModifierFlags) -> Bool {
            guard isEnabled, window?.isKeyWindow == true, !isHiddenOrHasHiddenAncestor,
                  event.type == .keyDown, event.charactersIgnoringModifiers == "\r",
                  event.modifierFlags.intersection([.command, .option, .control, .shift]) == modifiers
            else { return false }
            if !event.isARepeat { performClick(nil) }
            return true
        }
    }
}

enum ManualFocus: Hashable {
    case title
    case year
    case artistName
    case disc(UUID)
    case track(UUID)
    case duration(UUID)

    func belongsToDisc(_ disc: ManualAlbumDraft.Disc) -> Bool {
        switch self {
        case let .disc(id): disc.id == id
        case let .track(id), let .duration(id): disc.tracks.contains { $0.id == id }
        default: false
        }
    }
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
