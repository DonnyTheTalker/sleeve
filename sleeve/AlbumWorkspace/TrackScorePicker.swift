import SwiftUI

struct TrackScorePicker: View {
    let scores: [Score?]
    let currentScore: Score?
    let choose: (Score?) -> Void

    @State private var cursor: Score?
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            ForEach(scores, id: \.self) { score in
                scoreButton(score)
            }
        }
        .fixedSize()
        .padding(10)
        .preferredColorScheme(.dark)
        // One keyboard stop: the popover otherwise gives the first button focus on entry.
        .focusable(interactions: .edit)
        .focused($isFocused)
        .focusEffectDisabled()
        .onAppear {
            cursor = currentScore
            isFocused = true
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard let index = scores.firstIndex(of: cursor) else { return .ignored }
            let next = index + (press.key == .leftArrow ? -1 : 1)
            if scores.indices.contains(next) { cursor = scores[next] }
            return .handled
        }
        .onKeyPress(.space, phases: .down) { _ in
            choose(cursor)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Track score")
    }

    private func scoreButton(_ score: Score?) -> some View {
        let value = score?.rawValue ?? "?"
        let selected = score == currentScore
        let label = score == nil ? "Clear track score" : "Track score \(value)"
        return Button { choose(score) } label: {
            ScoreChip(score: score, size: 32, active: selected)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .overlay {
            if isFocused, cursor == score {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(.white, lineWidth: 2)
                    .padding(-1.5)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("track.score.\(value)")
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(label)
    }
}
