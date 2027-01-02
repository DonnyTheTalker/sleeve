import SwiftUI

struct ManualPasteRequest {
    let id = UUID()
    let disc: ManualAlbumDraft.Disc
    let number: Int
    let source: String
    let previousFocus: ManualFocus
}

struct ManualPastePreview {
    private(set) var source: String
    private(set) var revision = 0
    private(set) var tracks: TrackPaste?
    private(set) var rejected: Bool

    init(_ input: String) {
        rejected = input.utf8.count > TrackPaste.maximumBytes || Self.tooManyLines(input)
        source = rejected ? "" : input
    }

    /// Bound the initial editor without parsing titles or allocating a list of lines.
    private static func tooManyLines(_ input: String) -> Bool {
        var count = 0
        var blank = true
        for character in input {
            if character.isNewline {
                blank = true
            } else if blank, !character.isWhitespace {
                count += 1
                if count > TrackPaste.maximumTracks { return true }
                blank = false
            }
        }
        return false
    }

    mutating func edit(_ text: String) {
        // Canonically equivalent strings can have different UTF-8 byte counts.
        revision += 1
        source = text
        rejected = text.utf8.count > TrackPaste.maximumBytes
        tracks = nil
    }

    mutating func publish(_ result: TrackPaste, for revision: Int) {
        guard revision == self.revision, !rejected else { return }
        tracks = result
    }

    func limitMessage(on disc: ManualAlbumDraft.Disc, mode: TrackPaste.Mode) -> String? {
        if rejected || tracks?.exceedsLimit == true {
            return "Paste limit: \(TrackPaste.maximumTracks) tracks, \(TrackPaste.maximumBytes / 1024) KiB."
        }
        if let tracks, disc.pasteOffset(for: mode) + tracks.rows.count > TrackPaste.maximumTracks {
            return "Disc limit: \(TrackPaste.maximumTracks) tracks."
        }
        return nil
    }

    func applicableTracks(on disc: ManualAlbumDraft.Disc, mode: TrackPaste.Mode) -> TrackPaste? {
        guard source.utf8.count <= TrackPaste.maximumBytes, let tracks, tracks.canApply,
              limitMessage(on: disc, mode: mode) == nil else { return nil }
        return tracks
    }
}

struct ManualPasteView: View {
    private enum Pane { case source, preview }

    let request: ManualPasteRequest
    let album: ManualAlbumDraft
    let cover: ArtworkPreview?
    let cancel: () -> Void
    let apply: (TrackPaste, TrackPaste.Mode) -> Void

    @State private var preview: ManualPastePreview
    @State private var selection = PasteSourceEditor.Selection()
    @State private var sourceFocused = false
    @State private var pane = Pane.source
    @State private var mode = TrackPaste.Mode.append

    init(
        request: ManualPasteRequest, album: ManualAlbumDraft, cover: ArtworkPreview?,
        cancel: @escaping () -> Void, apply: @escaping (TrackPaste, TrackPaste.Mode) -> Void
    ) {
        self.request = request
        self.album = album
        self.cover = cover
        self.cancel = cancel
        self.apply = apply
        _preview = State(initialValue: ManualPastePreview(request.source))
    }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 880
            let narrow = proxy.size.width < 520
            let gap: CGFloat = narrow || proxy.size.height < 440 ? 10 : 24
            VStack(spacing: 0) {
                header(compact: compact, narrow: narrow)
                VStack(spacing: gap) {
                    if compact { tabs(narrow: narrow) }
                    if request.disc.pasteOffset() > 0 { modePicker(narrow: narrow) }
                    HStack(spacing: gap) {
                        if !compact || pane == .source { editor(compact: compact) }
                        if !compact { Divider() }
                        if !compact || pane == .preview { rows(preview.tracks?.rows ?? [], compact: compact) }
                    }
                }
                .padding(gap)
                footer(narrow: narrow)
            }
        }
        .background(Color(red: 0.12, green: 0.12, blue: 0.13))
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Paste tracks")
        .accessibilityAddTraits(.isModal)
        .task(id: preview.revision) {
            guard !preview.rejected else { return }
            let revision = preview.revision
            let result = await Self.parse(preview.source)
            if !Task.isCancelled { preview.publish(result, for: revision) }
        }
    }

    private nonisolated static func parse(_ text: String) async -> TrackPaste {
        TrackPaste(text)
    }

    private func header(compact: Bool, narrow: Bool) -> some View {
        HStack(spacing: 12) {
            if !narrow {
                Image(systemName: "square.stack.3d.up").font(.system(size: 17)).accessibilityHidden(true)
                Text("sleeve").font(.system(size: 20, weight: .bold))
                Divider().frame(height: 18)
            }
            Text("Paste tracks")
                .font(.system(size: 16, weight: .bold))
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if !compact, !album.title.isEmpty {
                Text(album.title + " \u{00B7}").lineLimit(1).foregroundStyle(.secondary)
            }
            Text("Disc \(request.number)").fixedSize().foregroundStyle(.secondary)
                .accessibilityIdentifier("manual.paste.disc")
        }
        .font(.system(size: 14, weight: .medium))
        .padding(.horizontal, narrow ? 16 : 24)
        .frame(height: narrow ? 44 : 55)
        .background(.white.opacity(0.04))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func tabs(narrow: Bool) -> some View {
        HStack(spacing: 12) {
            if !narrow {
                let info = album.credits.map(\.name) + [album.year]
                AlbumCover(image: cover?.image).frame(width: 50, height: 50).artworkLabel("paste.cover", preview: cover)
                VStack(alignment: .leading, spacing: 4) {
                    Text(album.title).font(.system(size: 16, weight: .bold))
                    Text(info.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            Picker("Paste view", selection: $pane) {
                Text("Source").tag(Pane.source)
                Text("Preview").tag(Pane.preview)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: narrow ? nil : 192)
            .accessibilityIdentifier("manual.paste.pane")
        }
    }

    private func modePicker(narrow: Bool) -> some View {
        let last = request.disc.tracks.prefix(request.disc.pasteOffset()).last?.title ?? ""
        return Picker("Paste mode", selection: $mode) {
            Text(narrow || last.isEmpty || last.count > 20 ? "Append" : "Append after \(last)")
                .lineLimit(1)
                .tag(TrackPaste.Mode.append)
            Text("Replace disc").tag(TrackPaste.Mode.replace)
        }
        .labelsHidden()
        .pickerStyle(.radioGroup)
        .horizontalRadioGroupLayout()
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("manual.paste.mode")
    }

    private func editor(compact: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        return VStack(alignment: .leading, spacing: 18) {
            if !compact { Text("Pasted text").font(.system(size: 19, weight: .bold)) }
            PasteSourceEditor(source: preview.source, selection: selection, focused: $sourceFocused) {
                preview.edit($0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(2)
            .background(.black.opacity(0.24), in: shape)
            .overlay {
                shape.strokeBorder(sourceFocused ? Color.primary : Color(white: 0.33), lineWidth: sourceFocused ? 2 : 1)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func rows(_ tracks: [TrackPaste.Row], compact: Bool) -> some View {
        let offset = request.disc.pasteOffset(for: mode)
        let count = Text(ManualTrackList.countLabel(tracks.count))
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("manual.paste.count")
        return VStack(spacing: 0) {
            if !compact {
                HStack {
                    Text("Preview").font(.system(size: 19, weight: .bold))
                    Spacer()
                    count
                }.padding(.bottom, 18)
            }
            HStack(spacing: 12) {
                Text("#").frame(width: 28)
                Text("Track title")
                Spacer()
                if compact { count } else { Text("Duration") }
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.element.sourceLine) { index, row in
                        previewRow(row, position: offset + index + 1)
                        Divider()
                    }
                }
            }
            .accessibilityIdentifier("manual.paste.preview")
        }
        .frame(maxWidth: .infinity)
    }

    private func previewRow(_ row: TrackPaste.Row, position: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(String(position))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: 28)
                Text(row.title).frame(maxWidth: .infinity, alignment: .leading)
                Text(row.duration.isEmpty ? "\u{2013}" : row.duration)
                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
            }
            if let message = row.errorLabel {
                Text(message).foregroundStyle(.orange).padding(.leading, 40)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("manual.paste.row.\(row.sourceLine)")
    }

    private var applicableTracks: TrackPaste? {
        preview.applicableTracks(on: request.disc, mode: mode)
    }

    private func footer(narrow: Bool) -> some View {
        let verb = request.disc.pasteOffset() == 0 ? "Add" : "Append"
        let count = ManualTrackList.countLabel(preview.tracks?.rows.count ?? 0)
        let title = mode == .replace ? "Replace disc" : "\(verb) \(count)"
        let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return layout {
            if let limit = preview.limitMessage(on: request.disc, mode: mode) {
                Text(limit).foregroundStyle(.orange).accessibilityIdentifier("manual.paste.issue")
            } else if let bad = preview.tracks?.rows.first(where: { $0.issue != nil }) {
                Text(bad.errorLabel ?? "").foregroundStyle(.orange).accessibilityIdentifier("manual.paste.issue")
            }
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("manual.paste.cancel")
                Button(title) {
                    if let applicableTracks { apply(applicableTracks, mode) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(applicableTracks == nil)
                .accessibilityIdentifier("manual.paste.apply")
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.white.opacity(0.04))
        .overlay(alignment: .top) { Divider() }
    }
}

private struct PasteSourceEditor: NSViewRepresentable {
    final class Selection {
        var range: NSRange?
    }

    let source: String
    let selection: Selection
    @Binding var focused: Bool
    let onChange: (String) -> Void

    func makeNSView(context _: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true

        let editor = Editor(frame: .zero)
        editor.isRichText = false
        editor.drawsBackground = false
        editor.allowsUndo = true
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = .width
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 8, height: 8)
        editor.font = .systemFont(ofSize: 15)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 8
        editor.defaultParagraphStyle = paragraph
        editor.string = source
        editor.setAccessibilityLabel("Pasted text")
        editor.setAccessibilityIdentifier("manual.paste.source")
        editor.savedSelection = selection
        editor.onChange = onChange
        editor.onFocus = { active in
            DispatchQueue.main.async { focused = active }
        }
        scroll.documentView = editor
        return scroll
    }

    /// The source is seeded before mounting. Only native edits change it thereafter.
    func updateNSView(_: NSScrollView, context _: Context) {}

    final class Editor: NSTextView {
        var savedSelection: Selection?
        var onChange: ((String) -> Void)?
        var onFocus: ((Bool) -> Void)?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window != nil, newWindow == nil { savedSelection?.range = selectedRange() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window.makeFirstResponder(self) else { return }
            let saved = savedSelection?.range.flatMap { Range($0, in: string) != nil ? $0 : nil }
            let range = saved ?? NSRange(location: string.utf16.count, length: 0)
            setSelectedRange(range)
            scrollRangeToVisible(range)
        }

        override func didChangeText() {
            super.didChangeText()
            onChange?(string)
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            onFocus?(true)
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            onFocus?(false)
            return true
        }
    }
}

private extension TrackPaste.Row {
    var errorLabel: String? {
        guard let issue else { return nil }
        let reason = switch issue {
        case .missingTitle: "Missing title"
        case .invalidDuration: "Invalid duration"
        case .unexpectedColumns: "Unexpected columns"
        }
        return "Line \(sourceLine): \(reason)"
    }
}
