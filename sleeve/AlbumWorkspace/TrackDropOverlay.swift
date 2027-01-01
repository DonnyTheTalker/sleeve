import SwiftUI

enum TrackBand {
    static func color(_ score: Score?) -> Color {
        switch score {
        case .tierS: Color(red: 0.82, green: 0.23, blue: 0.14)
        case .tierA: Color(red: 0.74, green: 0.35, blue: 0.03)
        case .tierB: Color(red: 0.13, green: 0.52, blue: 0.30)
        case .tierC: Color(red: 0.13, green: 0.45, blue: 0.75)
        case .tierD: Color(red: 0.34, green: 0.36, blue: 0.56)
        case nil: Color(red: 0.42, green: 0.42, blue: 0.44)
        }
    }
}

struct TrackDropOverlay: View {
    let drag: TrackDrag
    let scores: [Score?]
    @Binding var position: ScrollPosition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if drag.isInside, let source = drag.source, let scroll = drag.scroll {
            let hit = drag.hit(at: drag.location, scores: scores)
            let size = scroll.containerSize
            let listHeight = size.height - drag.barHeight
            let direction = scrollDirection(listHeight: listHeight)
            ZStack(alignment: .topLeading) {
                if let hit, let frame = hit.frame {
                    highlight(hit.target, frame: Self.highlightFrame(frame, listHeight: listHeight))
                }
                if let origin = Self.previewY(target: hit?.frame, pointerY: drag.location.y, listHeight: listHeight) {
                    preview(source.track.recording.title, size: size, origin: origin)
                }
                bar(hit)
                    .frame(height: drag.barHeight)
                    .offset(y: listHeight)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .task(id: direction) { await scrollAtEdge(direction) }
        }
    }

    static func highlightFrame(_ frame: CGRect, listHeight: CGFloat) -> CGRect {
        let list = CGRect(x: frame.minX, y: 0, width: frame.width, height: listHeight)
        return frame.intersection(list)
    }

    private func highlight(_ target: TrackDropTarget, frame: CGRect) -> some View {
        Rectangle()
            .fill(.white.opacity(0.13))
            .frame(width: frame.width, height: frame.height)
            .overlay {
                switch target {
                case .tier:
                    Rectangle().strokeBorder(.white, lineWidth: 2)
                case .before, .after:
                    Rectangle()
                        .fill(.white)
                        .frame(height: min(3, frame.height))
                        .frame(maxHeight: .infinity, alignment: target.isBefore ? .top : .bottom)
                }
            }
            .offset(x: frame.minX, y: frame.minY)
            .accessibilityHidden(true)
    }

    private func bar(_ hit: TrackDrag.Hit?) -> some View {
        HStack(spacing: 0) {
            ForEach(scores, id: \.self) { score in
                let active = hit?.frame == nil && hit?.target == .tier(score)
                let value = score?.rawValue ?? "?"
                Text(value)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(TrackBand.color(score))
                    .overlay {
                        if active {
                            Rectangle().strokeBorder(.white, lineWidth: 3)
                        }
                    }
                    .accessibilityIdentifier("album.drop.\(value)")
                    .accessibilityLabel(score == nil ? "Clear track score" : "Track score \(value)")
                    .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 5, y: -2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Track drop targets")
    }

    private static let previewHeight: CGFloat = 28

    static func previewY(target: CGRect?, pointerY: CGFloat, listHeight: CGFloat) -> CGFloat? {
        let top = target?.minY ?? min(pointerY, listHeight)
        let above = top - (previewHeight + 8)
        if above >= 0 { return above }
        let lastOrigin = listHeight - previewHeight
        let below = min((target?.maxY ?? pointerY) + 6, lastOrigin - 2)
        guard let target, below < target.maxY else { return below }

        // Sacrifice the margins before hiding the preview to keep the insertion cue clear.
        if top >= previewHeight { return 0 }
        return lastOrigin >= target.maxY ? lastOrigin : nil
    }

    private func preview(_ title: String, size: CGSize, origin: CGFloat) -> some View {
        let width = min(210, size.width * 0.65)
        let left = min(max(4, drag.location.x - 14), size.width - width - 4)
        return Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.black)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(maxWidth: width, minHeight: Self.previewHeight, maxHeight: Self.previewHeight, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: 6))
            .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
            .offset(x: left, y: origin)
            .accessibilityHidden(true)
    }

    private func scrollDirection(listHeight: CGFloat) -> CGFloat {
        let pointer = drag.location.y
        guard pointer < listHeight else { return 0 }
        if pointer < 14 { return -1 }
        if pointer > listHeight - 14 { return 1 }
        return 0
    }

    private func scrollAtEdge(_ direction: CGFloat) async {
        guard direction != 0 else { return }
        // Let quick drops near a boundary finish before moving the list.
        try? await Task.sleep(for: .milliseconds(350))
        while !Task.isCancelled, drag.isInside, let scroll = drag.scroll {
            let limit = max(0, scroll.contentSize.height - scroll.containerSize.height)
            let offset = scroll.contentOffset.y
            let next = max(0, min(limit, offset + direction * (reduceMotion ? 3 : 6)))
            guard next != offset else { return }
            position.scrollTo(y: next)
            try? await Task.sleep(for: .milliseconds(30))
        }
    }
}

private extension TrackDropTarget {
    var isBefore: Bool {
        if case .before = self { return true }
        return false
    }
}
