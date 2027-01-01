import SwiftUI

struct ArtistTile: View {
    let artist: LibraryArtist
    let openAlbum: (UUID) -> Void

    @Environment(\.pixelLength) private var pixel
    private let visibleRows = 5

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: 5)
        VStack(spacing: 0) {
            header
            Group {
                if artist.albums.count > visibleRows {
                    ScrollView {
                        LazyVStack(spacing: 0) { rows }
                    }
                } else {
                    VStack(spacing: 0) { rows }
                }
            }
            .padding(.vertical, 3)
            .frame(height: CGFloat(visibleRows) * ArtistAlbumRow.height + 6, alignment: .top)
        }
        .background(Color(white: 0.075))
        .clipShape(outline)
        .overlay { outline.strokeBorder(.white.opacity(0.14), lineWidth: pixel).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.artist.\(artist.id.uuidString)")
    }

    private var header: some View {
        ArtworkDisplay(owner: .portrait(artist: artist.id), name: artist.name, longestEdge: 840) { artwork in
            VStack(spacing: 0) {
                if let artwork {
                    artwork.portrait(ratio: 2)
                } else {
                    ArtistPortrait(name: artist.name, image: nil, ratio: 2)
                }
                HStack(spacing: 6) {
                    Text(artist.name)
                        .font(.system(size: 22, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                        .help(artist.name)
                    artwork?.menu
                }
                .padding(.horizontal, 15)
                .frame(height: 42)
                .background(Color(white: 0.11))
                .overlay(alignment: .bottom) { Divider() }
            }
        }
    }

    private var rows: some View {
        ForEach(artist.albums, id: \.id) { album in
            ArtistAlbumRow(album: album, openAlbum: openAlbum)
                .overlay(alignment: .bottom) {
                    if album.id != artist.albums.last?.id {
                        Divider().padding(.leading, 60).padding(.trailing, 15)
                    }
                }
        }
    }
}

private struct ArtistAlbumRow: View {
    static let height: CGFloat = 38
    let album: AlbumStore.Summary
    let openAlbum: (UUID) -> Void

    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        let label = album.year.map { "\(album.title), \($0)" } ?? album.title
        let value = album.score?.rawValue ?? "\(album.ratedCount)/\(album.trackCount)"
        Button { openAlbum(album.id) } label: {
            HStack(spacing: 12) {
                thumbnail
                Text(album.title)
                    .font(.system(size: 15))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let year = album.year {
                    Text(String(year))
                        .font(.system(size: 14).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.72))
                        .fixedSize()
                }
                rating.frame(width: 20, height: 20)
            }
            .padding(.horizontal, 15)
            .frame(height: Self.height)
            .background(.white.opacity(hovered ? 0.07 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .focusable(interactions: .edit)
        .focused($focused)
        .focusEffectDisabled()
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(.white, lineWidth: 2)
                    .padding(.horizontal, 2)
                    .allowsHitTesting(false)
            }
        }
        .onKeyPress(.space, phases: .down) { _ in
            openAlbum(album.id)
            return .handled
        }
        .accessibilityIdentifier("library.album.\(album.id.uuidString)")
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .help(album.score == nil ? "\(album.title): \(value) tracks rated" : "\(album.title): \(value)")
    }

    private var thumbnail: some View {
        ArtworkDisplay(
            owner: .cover(edition: album.editionID, album: album.id), name: album.title, longestEdge: 64
        ) { artwork in
            if let image = artwork?.image {
                AlbumCover(image: image)
            } else {
                Image(systemName: "opticaldisc")
                    .font(.system(size: 17))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 32, height: 32)
        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 2))
        .accessibilityHidden(true)
    }

    @ViewBuilder private var rating: some View {
        if let score = album.score {
            Text(score.rawValue)
                .font(.system(size: 17, weight: .heavy))
                .foregroundStyle(tint(for: score))
        } else {
            ZStack {
                Circle().strokeBorder(.white.opacity(0.35), lineWidth: 2)
                if album.trackCount == 0 {
                    Image(systemName: "minus").font(.caption2).foregroundStyle(.secondary)
                } else if album.ratedCount > 0 {
                    Circle()
                        .trim(from: 0, to: CGFloat(album.ratedCount) / CGFloat(album.trackCount))
                        .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .padding(1)
                        .rotationEffect(.degrees(-90))
                }
            }
            .frame(width: 19, height: 19)
        }
    }

    private func tint(for score: Score) -> Color {
        switch score {
        case .tierS: Color(red: 1.00, green: 0.33, blue: 0.25)
        case .tierA: Color(red: 1.00, green: 0.73, blue: 0.22)
        case .tierB: Color(red: 0.45, green: 0.87, blue: 0.65)
        case .tierC: Color(red: 0.45, green: 0.70, blue: 1.00)
        case .tierD: Color(red: 0.77, green: 0.63, blue: 1.00)
        }
    }
}
