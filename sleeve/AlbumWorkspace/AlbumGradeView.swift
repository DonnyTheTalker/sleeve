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

struct GradeChip: View {
    let grade: Grade?
    let size: CGFloat
    var active = true
    var width: CGFloat?

    var body: some View {
        Text(grade?.rawValue ?? "?")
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
        switch grade {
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
struct AlbumGradeView: View {
    let model: AlbumWorkspaceModel
    let image: Image?
    let narrow: Bool
    let compact: Bool

    @FocusState private var focusedGrade: String?

    var body: some View {
        if narrow {
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    artwork.frame(width: 106, height: 106)
                    VStack(alignment: .leading, spacing: 10) {
                        caption
                        arrows
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                selector
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .overlay(alignment: .bottom) { Divider() }
        } else {
            VStack(spacing: compact ? 12 : 20) {
                artwork.layoutPriority(-1)
                HStack(alignment: .top, spacing: 12) {
                    caption
                    Spacer(minLength: 0)
                    arrows
                }
                Divider()
                selector
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var artwork: some View {
        AlbumCover(image: image)
            .shadow(color: .black.opacity(0.22), radius: 10, y: 6)
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.album.title)
                .font(.system(size: compact ? 22 : 31, weight: .bold))
                .lineLimit(3)
                .minimumScaleFactor(0.83)
                .accessibilityAddTraits(.isHeader)
                .help(model.album.title)
            if let year = model.album.year {
                Text(String(year))
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.74))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var arrows: some View {
        if model.albums.count > 1 {
            HStack(spacing: 4) {
                if narrow || !compact {
                    Text(String(format: "%02d / %02d", model.selectedIndex + 1, model.albums.count))
                        .font(.system(size: 14).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.74))
                        .padding(.trailing, 6)
                }
                arrow(previous: true)
                arrow(previous: false)
            }
            .disabled(model.isBusy)
            .fixedSize()
        }
    }

    private func arrow(previous: Bool) -> some View {
        let label = previous ? "Previous album" : "Next album"
        return Button {
            let count = model.albums.count
            let index = (model.selectedIndex + (previous ? count - 1 : 1)) % count
            Task { await model.select(index) }
        } label: {
            Image(systemName: previous ? "chevron.left" : "chevron.right")
                .font(.system(size: 11, weight: .medium))
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    private var selector: some View {
        HStack(spacing: compact ? 4 : 6) {
            Text("Album grade")
                .font(.system(size: compact ? 13 : 15, weight: .semibold))
                .fixedSize()
            Spacer(minLength: 0)
            ForEach(model.sections, id: \.grade) { section in
                gradeButton(section.grade)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func gradeButton(_ grade: Grade?) -> some View {
        let value = grade?.rawValue ?? "?"
        let selected = grade == model.grade
        let label = grade == nil ? "Clear album grade" : "Album grade \(value)"
        let setGrade: () -> Void = {
            focusedGrade = value
            Task { await model.setGrade(grade) }
        }
        return Button(action: setGrade) {
            GradeChip(grade: grade, size: 33, active: selected, width: compact ? 32 : 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(interactions: .edit)
        .focused($focusedGrade, equals: value)
        .focusEffectDisabled()
        .overlay {
            if focusedGrade == value {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(.white, lineWidth: 2)
                    .padding(-1.5)
                    .allowsHitTesting(false)
            }
        }
        .onKeyPress(.space, phases: .down) { _ in
            setGrade()
            return .handled
        }
        .accessibilityIdentifier("album.grade.\(value)")
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(label)
    }
}
