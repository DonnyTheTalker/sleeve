import SwiftUI

struct TrackGradePicker: View {
    let grades: [Grade?]
    let currentGrade: Grade?
    let choose: (_ grade: Grade?, _ viaKeyboard: Bool) -> Void

    @State private var cursor: Grade?
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            ForEach(grades, id: \.self) { grade in
                gradeButton(grade)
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
            cursor = currentGrade
            isFocused = true
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard let index = grades.firstIndex(of: cursor) else { return .ignored }
            let next = index + (press.key == .leftArrow ? -1 : 1)
            if grades.indices.contains(next) { cursor = grades[next] }
            return .handled
        }
        .onKeyPress(.space, phases: .down) { _ in
            choose(cursor, true)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Track grade")
    }

    private func gradeButton(_ grade: Grade?) -> some View {
        let value = grade?.rawValue ?? "?"
        let selected = grade == currentGrade
        let label = grade == nil ? "Clear track grade" : "Track grade \(value)"
        return Button { choose(grade, false) } label: {
            GradeChip(grade: grade, size: 32, active: selected)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .overlay {
            if isFocused, cursor == grade {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(.white, lineWidth: 2)
                    .padding(-1.5)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("track.grade.\(value)")
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(label)
    }
}
