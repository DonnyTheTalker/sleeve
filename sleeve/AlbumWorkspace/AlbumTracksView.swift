import SwiftUI

@MainActor
struct AlbumTracksView: View {
    let model: AlbumWorkspaceModel
    let compact: Bool

    private enum RowID: Hashable {
        case empty(Grade?)
        case track(AlbumRating.Position)
    }

    @State private var position = ScrollPosition(idType: RowID.self)

    var body: some View {
        VStack(spacing: 0) {
            heading
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.sections, id: \.grade) { section in
                        if section.tracks.isEmpty {
                            row(in: section, track: nil)
                                .id(RowID.empty(section.grade))
                        } else {
                            ForEach(section.tracks, id: \.slot) { track in
                                row(in: section, track: track)
                                    .id(RowID.track(track.slot))
                            }
                        }
                    }
                }
                .scrollTargetLayout()
                .padding(.bottom, 20)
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

    private func row(in section: AlbumTrackSection, track: StoredAlbum.Track?) -> some View {
        let first = section.tracks.first?.slot == track?.slot
        let last = section.tracks.last?.slot == track?.slot
        // Keep the same vertical rhythm across breakpoints so earlier tiers don't move the reading position.
        let size: CGFloat = 32
        let gap: CGFloat = compact ? 16 : 23
        return HStack(alignment: .top, spacing: gap) {
            if first {
                GradeChip(grade: section.grade, size: size)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityHint(section.grade == nil ? "Unrated tracks" : "Track grade")
            }
            if let track {
                Text(track.recording.title)
                    .font(.system(size: 15, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: size, alignment: .leading)
                    .padding(.leading, first ? 0 : size + gap)
                    .padding(.trailing, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, first ? 12 : 8)
        .padding(.bottom, last ? 12 : 0)
        .overlay(alignment: .bottom) {
            if last { Divider() }
        }
    }
}

private extension StoredAlbum.Track {
    var slot: AlbumRating.Position {
        .init(disc: disc, position: position)
    }
}
