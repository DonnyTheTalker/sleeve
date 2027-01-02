import SwiftUI

@MainActor
struct AlbumTracksView: View {
    let model: AlbumWorkspaceModel
    let compact: Bool

    private enum Row: Identifiable {
        case header(Score?)
        case track(AlbumTrackSection, Int)

        var id: TrackRowID {
            switch self {
            case let .header(score): .header(score)
            case let .track(section, index): .track(section.tracks[index].slot)
            }
        }
    }

    @State private var position = ScrollPosition(idType: TrackRowID.self)
    @State private var drag = TrackDrag()

    var body: some View {
        let albumID = model.album.id
        let sections = model.sections
        let scores = sections.map(\.score)
        // Keep the same button and keyboard focus when a track moves between tiers.
        let rows = sections.flatMap { section in
            [Row.header(section.score)] + section.tracks.indices.map { .track(section, $0) }
        }
        VStack(spacing: 0) {
            heading
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        switch row {
                        case let .header(score):
                            header(score)
                                .trackDropRegion(row.id, score: score, in: drag)
                        case let .track(section, index):
                            let track = section.tracks[index]
                            AlbumTrackRow(
                                section: section, index: index, scores: scores, drag: drag,
                                model: model, position: $position
                            ) { selection in
                                model.submitTrackScore(selection, for: track, albumID: albumID)
                            }
                            .trackDropRegion(row.id, score: section.score, in: drag)
                            .modifier(TrackDragGesture(track: track, model: model, drag: drag))
                        }
                    }
                }
                .coordinateSpace(name: drag.content)
                .scrollTargetLayout()
                .padding(.bottom, 14)
            }
            .coordinateSpace(name: drag.space)
            .scrollPosition($position, anchor: .top)
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { old, new in
                drag.scroll = new
                // Only re-anchor on reflow. An offset-only change can be the user scrolling away.
                guard old.containerSize != new.containerSize || old.contentSize != new.contentSize,
                      old.containerSize.height > 0, old.contentSize.height > old.containerSize.height,
                      old.visibleRect.maxY >= old.contentSize.height - 1 else { return }
                position.scrollTo(y: max(0, new.contentSize.height - new.containerSize.height))
            }
            .accessibilityIdentifier("album.tracks")
            .overlay {
                TrackDropOverlay(drag: drag, scores: scores, position: $position)
                    .allowsHitTesting(false)
            }
            .onChange(of: model.isBusy) {
                if model.isBusy { drag.cancel() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                drag.cancel()
            }
            .onDisappear { drag.reset() }
        }
    }

    private var heading: some View {
        let total = model.album.edition.tracks.count
        let rated = model.ratedCount
        return HStack(spacing: 10) {
            Text("Track ratings")
                .font(.system(size: compact ? 19 : 21, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Text("\(rated)/\(total) rated")
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.74))
            ProgressView(value: Double(rated), total: Double(max(1, total)))
                .tint(.white.opacity(0.8))
                .frame(width: compact ? 48 : 64)
                .accessibilityHidden(true)
        }
        .padding(.bottom, compact ? 12 : 18)
    }

    private func header(_ score: Score?) -> some View {
        Text(score?.rawValue ?? "?")
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background(TrackBand.color(score))
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel(score?.rawValue ?? "Unrated tracks")
            .accessibilityHint("Track score", isEnabled: score != nil)
    }
}

private struct AlbumTrackRow: View {
    let section: AlbumTrackSection
    let index: Int
    let scores: [Score?]
    let drag: TrackDrag
    let model: AlbumWorkspaceModel
    @Binding var position: ScrollPosition
    let choose: (Score?) -> Void

    @Environment(\.pixelLength) private var pixelLength
    @Environment(\.titleActions) private var titles
    @State private var showsPicker = false
    @State private var restoreFocus = false
    @FocusState private var isFocused: Bool

    private var track: StoredAlbum.Track { section.tracks[index] }
    private var score: Score? { section.score }

    private var moveUp: TrackDropTarget? {
        guard let score, index > 0 else { return nil }
        return .before(score, section.tracks[index - 1].slot)
    }

    private var moveDown: TrackDropTarget? {
        guard let score, index + 1 < section.tracks.count else { return nil }
        return .after(score, section.tracks[index + 1].slot)
    }

    var body: some View {
        Button(action: openPicker) {
            Text(track.recording.title)
                .font(.system(size: 15, weight: .medium))
                .lineLimit(nil)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.04))
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(.separator)
                        .frame(height: pixelLength)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(drag.source?.track == track ? 0.45 : 1)
        .focusable(interactions: .edit)
        .focused($isFocused)
        .focusEffectDisabled()
        .overlay {
            if isFocused, !showsPicker {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(.white, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .onKeyPress(.space, phases: .down) { _ in
            openPicker()
            return .handled
        }
        .onKeyPress(keys: [.upArrow, .downArrow], phases: .down) { press in
            let modifiers = press.modifiers.intersection([.option, .command, .control, .shift])
            guard modifiers == .option, isFocused, !showsPicker else { return .ignored }
            if let target = press.key == .upArrow ? moveUp : moveDown { move(target) }
            return .handled
        }
        .accessibilityIdentifier("album.track.\(track.disc).\(track.position)")
        .accessibilityLabel(track.recording.title)
        .accessibilityValue("Disc \(track.disc), track \(track.position), \(score?.rawValue ?? "Unrated")")
        .accessibilityHint("Choose a track score")
        .accessibilityActions {
            if let moveUp { Button("Move up") { move(moveUp) } }
            if let moveDown { Button("Move down") { move(moveDown) } }
        }
        .contextMenu {
            if let titles {
                Button("Edit Track Title…", systemImage: "pencil") { titles.open(track: track) }
                    .disabled(showsPicker || drag.isTracking || model.isBusy || !titles.startup.canChangeLibrary)
            }
        }
        .popover(isPresented: $showsPicker) {
            TrackScorePicker(scores: scores, currentScore: score) { selection in
                dismissPicker()
                choose(selection)
            }
            .onExitCommand(perform: dismissPicker)
        }
        .onChange(of: showsPicker) {
            if !showsPicker { isFocused = restoreFocus }
        }
    }

    private func move(_ target: TrackDropTarget) {
        guard !showsPicker, !drag.isTracking, !model.isBusy, let score,
              let source = model.dropSource(for: track), source.score == score else { return }
        isFocused = true
        guard let move = model.submitDrop(source, on: target) else { return }
        Task {
            await move.value
            guard isFocused, model.album.id == source.albumID else { return }
            position.scrollTo(id: TrackRowID.track(source.track.slot))
        }
    }

    private func openPicker() {
        guard !drag.isTracking else { return }
        restoreFocus = false
        isFocused = true
        showsPicker = true
    }

    private func dismissPicker() {
        restoreFocus = true
        showsPicker = false
    }
}
