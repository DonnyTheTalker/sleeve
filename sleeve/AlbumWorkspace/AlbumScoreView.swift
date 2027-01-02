import SwiftUI

struct AlbumCover: View {
    let image: Image?

    var body: some View {
        Color.white.opacity(0.055)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    image.resizable().scaledToFit()
                } else {
                    Image(systemName: "opticaldisc")
                        .resizable()
                        .scaledToFit()
                        .padding(12)
                        .foregroundStyle(.white.opacity(0.2))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
    }
}

struct ScoreChip: View {
    let score: Score?
    let size: CGFloat
    var active = true
    var width: CGFloat?

    var body: some View {
        Text(score?.rawValue ?? "?")
            .font(.system(size: size == 23 ? 15 : 17, weight: .bold))
            .foregroundStyle(active ? Color(white: 0.1) : .white.opacity(0.73))
            .frame(width: width ?? size, height: size)
            .background(active ? tint : .white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if !active {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.05))
                }
            }
    }

    private var tint: Color {
        switch score {
        case .tierS: Color(red: 1.00, green: 0.61, blue: 0.61)
        case .tierA: Color(red: 1.00, green: 0.76, blue: 0.51)
        case .tierB: Color(red: 0.97, green: 0.85, blue: 0.50)
        case .tierC: Color(red: 0.66, green: 0.86, blue: 0.68)
        case .tierD: Color(red: 0.56, green: 0.79, blue: 0.94)
        case nil: Color(red: 0.76, green: 0.76, blue: 0.79)
        }
    }
}

@MainActor
struct AlbumScoreView: View {
    let model: AlbumWorkspaceModel
    let image: Image?
    let narrow: Bool
    let compact: Bool
    let saved: DisplayedArtwork?

    @FocusState private var focusedScore: String?

    var body: some View {
        if narrow {
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    artwork.frame(width: 106, height: 106)
                    caption
                }
                selector
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .overlay(alignment: .bottom) { Divider() }
        } else {
            VStack(spacing: compact ? 12 : 20) {
                artwork.layoutPriority(-1)
                caption
                Divider()
                selector
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var artwork: some View {
        Group {
            if let saved { saved.cover } else { AlbumCover(image: image) }
        }
        .shadow(color: .black.opacity(0.22), radius: 10, y: 6)
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Text(model.album.title)
                    .font(.system(size: compact ? 22 : 31, weight: .bold))
                    .lineLimit(3)
                    .minimumScaleFactor(0.83)
                    .accessibilityAddTraits(.isHeader)
                    .help(model.album.title)
                if let saved {
                    Spacer(minLength: 0)
                    saved.menu
                }
            }
            if let year = model.album.year {
                Text(String(year))
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.74))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var selector: some View {
        HStack(spacing: compact ? 4 : 6) {
            Text("Album score")
                .font(.system(size: compact ? 13 : 15, weight: .semibold))
                .fixedSize()
            Spacer(minLength: 0)
            ForEach(model.sections, id: \.score) { section in
                scoreButton(section.score)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: model.album.id) { focusedScore = nil }
    }

    private func scoreButton(_ score: Score?) -> some View {
        let value = score?.rawValue ?? "?"
        let selected = score == model.score
        let label = score == nil ? "Clear album score" : "Album score \(value)"
        let setScore: () -> Void = {
            focusedScore = value
            model.submitScore(score)
        }
        return Button(action: setScore) {
            ScoreChip(score: score, size: 33, active: selected, width: compact ? 32 : 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(interactions: .edit)
        .focused($focusedScore, equals: value)
        .focusEffectDisabled()
        .overlay {
            if focusedScore == value {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(.white, lineWidth: 2)
                    .padding(-1.5)
                    .allowsHitTesting(false)
            }
        }
        .onKeyPress(.space, phases: .down) { _ in
            setScore()
            return .handled
        }
        .accessibilityIdentifier("album.score.\(value)")
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(label)
    }
}
