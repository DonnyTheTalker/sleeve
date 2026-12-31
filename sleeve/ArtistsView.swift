import SwiftUI

@MainActor
struct ArtistsView: View {
    @State private var filter = ""
    @FocusState private var isFilterFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Artists")
                        .font(.system(size: 34, weight: .semibold, design: .serif))
                        .accessibilityAddTraits(.isHeader)
                    Text("0")
                        .font(.system(.title3, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("0 artists")
                }
                .fixedSize()
                Spacer(minLength: 16)
                filterField
            }
            .padding(.vertical, 18)
            Divider()
            VStack(spacing: 20) {
                recordSleeve
                Text(ArtistsEmptyState(filter: filter) == .emptyLibrary ? "No artists yet" : "No matching artists")
                    .font(.title2.weight(.medium))
                    .multilineTextAlignment(.center)
            }
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 24)
        .frame(minWidth: 360, minHeight: 320)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var filterField: some View {
        let outline = RoundedRectangle(cornerRadius: 7)
        return HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("", text: $filter)
                .textFieldStyle(.plain)
                .focused($isFilterFocused)
                .frame(minWidth: 0, maxWidth: .infinity)
                // The native prompt can retain the horizontal scroll offset after clearing.
                .background(alignment: .leading) {
                    if filter.isEmpty {
                        Text("Filter artists")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("Filter artists")
                .onExitCommand {
                    if filter.isEmpty {
                        isFilterFocused = false
                    } else {
                        clearFilter()
                    }
                }
            if !filter.isEmpty {
                Button(action: clearFilter) {
                    Image(systemName: "xmark.circle.fill")
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear filter")
                .help("Clear filter")
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: 220, minHeight: 32)
        .background {
            outline.fill(.quaternary)
                .onTapGesture { isFilterFocused = true }
        }
        .overlay {
            outline.strokeBorder(
                isFilterFocused ? Color.primary : Color(white: 0.52),
                lineWidth: isFilterFocused ? 2 : 1
            )
            .allowsHitTesting(false)
        }
    }

    private func clearFilter() {
        filter = ""
        isFilterFocused = true
    }

    private var recordSleeve: some View {
        let cover = RoundedRectangle(cornerRadius: 4)
        return HStack(spacing: -44) {
            cover
                .fill(Color(nsColor: .windowBackgroundColor))
                .overlay { cover.strokeBorder(.secondary) }
                .overlay {
                    Image(systemName: "music.note")
                        .font(.system(size: 34, weight: .medium))
                }
                .frame(width: 90, height: 90)
                .zIndex(1)
            Image(systemName: "opticaldisc")
                .resizable()
                .scaledToFit()
                .fontWeight(.light)
                .foregroundStyle(.secondary)
                .frame(width: 86, height: 86)
        }
        .accessibilityHidden(true)
    }
}
