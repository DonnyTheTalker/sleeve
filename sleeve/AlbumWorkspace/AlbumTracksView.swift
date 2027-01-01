import SwiftUI

@MainActor
struct AlbumTracksView: View {
    let model: AlbumWorkspaceModel
    let compact: Bool

    private enum RowID: Hashable {
        case header(Grade?)
        case track(AlbumRating.Position)
    }

    private enum Row: Identifiable {
        case header(Grade?)
        case track(StoredAlbum.Track, Grade?)

        var id: RowID {
            switch self {
            case let .header(grade): .header(grade)
            case let .track(track, _): .track(track.slot)
            }
        }
    }

    @State private var position = ScrollPosition(idType: RowID.self)

    var body: some View {
        let albumID = model.album.id
        let sections = model.sections
        let grades = sections.map(\.grade)
        // Keep the same button and keyboard focus when a track moves between tiers.
        let rows = sections.flatMap { section in
            [Row.header(section.grade)] + section.tracks.map { .track($0, section.grade) }
        }
        VStack(spacing: 0) {
            heading
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        switch row {
                        case let .header(grade):
                            header(grade)
                        case let .track(track, grade):
                            AlbumTrackRow(track: track, grade: grade, grades: grades) { selection in
                                Task { await model.setTrackGrade(selection, for: track, albumID: albumID) }
                            }
                        }
                    }
                }
                .scrollTargetLayout()
                .padding(.bottom, 14)
            }
            .scrollPosition($position, anchor: .top)
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { old, new in
                // Only re-anchor on reflow. An offset-only change can be the user scrolling away.
                guard old.containerSize != new.containerSize || old.contentSize != new.contentSize,
                      old.containerSize.height > 0, old.contentSize.height > old.containerSize.height,
                      old.visibleRect.maxY >= old.contentSize.height - 1 else { return }
                position.scrollTo(y: max(0, new.contentSize.height - new.containerSize.height))
            }
            .accessibilityIdentifier("album.tracks")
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

    private func header(_ grade: Grade?) -> some View {
        Text(grade?.rawValue ?? "?")
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background(bandColor(grade))
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel(grade?.rawValue ?? "Unrated tracks")
            .accessibilityHint("Track grade", isEnabled: grade != nil)
    }

    private func bandColor(_ grade: Grade?) -> Color {
        switch grade {
        case .tierS: Color(red: 0.82, green: 0.23, blue: 0.14)
        case .tierA: Color(red: 0.74, green: 0.35, blue: 0.03)
        case .tierB: Color(red: 0.13, green: 0.52, blue: 0.30)
        case .tierC: Color(red: 0.13, green: 0.45, blue: 0.75)
        case .tierD: Color(red: 0.34, green: 0.36, blue: 0.56)
        case nil: Color(red: 0.42, green: 0.42, blue: 0.44)
        }
    }
}

private struct AlbumTrackRow: View {
    let track: StoredAlbum.Track
    let grade: Grade?
    let grades: [Grade?]
    let choose: (Grade?) -> Void

    @Environment(\.pixelLength) private var pixelLength
    @State private var showsPicker = false
    @State private var restoreFocus = false
    @FocusState private var isFocused: Bool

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
        .accessibilityIdentifier("album.track.\(track.disc).\(track.position)")
        .accessibilityLabel(track.recording.title)
        .accessibilityValue("Disc \(track.disc), track \(track.position), \(grade?.rawValue ?? "Unrated")")
        .accessibilityHint("Choose a track grade")
        .popover(isPresented: $showsPicker) {
            TrackGradePicker(grades: grades, currentGrade: grade) { selection, viaKeyboard in
                restoreFocus = viaKeyboard
                showsPicker = false
                choose(selection)
            }
            .onExitCommand {
                restoreFocus = true
                showsPicker = false
            }
        }
        .onChange(of: showsPicker) {
            if !showsPicker { isFocused = restoreFocus }
        }
    }

    private func openPicker() {
        restoreFocus = false
        isFocused = true
        showsPicker = true
    }
}

private extension StoredAlbum.Track {
    var slot: AlbumRating.Position {
        .init(disc: disc, position: position)
    }
}
