import SwiftUI

struct ManualTrackList: View {
    @Binding var discs: [ManualAlbumDraft.Disc]
    @Binding var removingDisc: UUID?
    @FocusState.Binding var focus: ManualFocus?
    let stacked: Bool
    let compact: Bool
    let paste: (ManualAlbumDraft.Disc, Int) -> Void

    static func countLabel(_ count: Int) -> String {
        count == 1 ? "1 track" : "\(count) tracks"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Tracklist")
                    .font(.system(size: 19, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Add disc", systemImage: "plus") {
                    let disc = ManualAlbumDraft.Disc()
                    discs.append(disc)
                    if let first = disc.tracks.first { focus = .track(first.id) }
                }
                .accessibilityIdentifier("manual.addDisc")
            }
            columns
            ForEach($discs) { $disc in
                if let index = discs.firstIndex(where: { $0.id == disc.id }) {
                    ManualDisc(
                        disc: $disc, confirmingRemoval: removalBinding(for: disc.id),
                        focus: $focus, number: index + 1, stacked: stacked,
                        compact: compact, canRemove: discs.count > 1,
                        paste: { paste(disc, index + 1) },
                        remove: { discs.remove(at: index) }
                    )
                }
            }
        }
        .font(.system(size: 14, weight: .medium))
        .buttonStyle(.borderless)
    }

    private func removalBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { removingDisc == id },
            set: { removingDisc = $0 ? id : nil }
        )
    }

    private var columns: some View {
        HStack(spacing: compact ? 6 : 12) {
            Text("#").frame(width: 20)
            Text("Track title")
                .padding(.leading, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(compact ? "Duration" : "Duration (optional)")
                .frame(width: compact ? 72 : 116)
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, compact ? 30 : 36)
        .accessibilityHidden(true)
    }
}

private struct ManualDisc: View {
    @Binding var disc: ManualAlbumDraft.Disc
    @Binding var confirmingRemoval: Bool
    @FocusState.Binding var focus: ManualFocus?
    let number: Int
    let stacked: Bool
    let compact: Bool
    let canRemove: Bool
    let paste: () -> Void
    let remove: () -> Void

    private var gap: CGFloat { compact ? 6 : 12 }

    var body: some View {
        let indices = Dictionary(uniqueKeysWithValues: zip(disc.tracks.map(\.id), disc.tracks.indices))
        VStack(alignment: .leading, spacing: stacked ? 0 : 10) {
            header
            ForEach($disc.tracks) { $track in
                if let index = indices[track.id] {
                    row($track, at: index)
                        .padding(.vertical, stacked ? 2 : 0)
                        .overlay(alignment: .bottom) {
                            if stacked, index + 1 < disc.tracks.count {
                                Divider().padding(.leading, 28)
                            }
                        }
                }
            }
            if !stacked {
                addTrack.padding(.leading, 56)
            }
        }
        .padding(.bottom, stacked ? 0 : 8)
    }

    private var header: some View {
        HStack(spacing: compact ? 6 : 10) {
            if !compact {
                Image(systemName: "opticaldisc")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text("Disc \(number)")
                .fontWeight(.semibold)
                .accessibilityAddTraits(.isHeader)
                .focusable(interactions: .edit)
                .focused($focus, equals: .disc(disc.id))
                .onTapGesture { focus = .disc(disc.id) }
                .accessibilityIdentifier("manual.disc.\(number)")
                .id(ManualFocus.disc(disc.id))
            Text(ManualTrackList.countLabel(disc.trackCount))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button("Paste…", systemImage: "doc.on.clipboard", action: paste)
                .accessibilityLabel("Paste tracks on disc \(number)")
                .accessibilityIdentifier("manual.paste.\(number)")
            if stacked {
                if compact {
                    addTrack.labelStyle(.iconOnly).help("Add track")
                } else {
                    addTrack
                }
            }
            if canRemove {
                ManualRemoveButton(label: "Remove disc \(number)") {
                    if disc.tracks.contains(where: { !$0.title.isEmpty || !$0.duration.isEmpty }) {
                        confirmingRemoval = true
                    } else {
                        remove()
                    }
                }
                .confirmationDialog(
                    "Remove disc \(number) and its tracks?", isPresented: $confirmingRemoval, titleVisibility: .visible
                ) {
                    Button("Remove disc", role: .destructive, action: remove)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 34)
        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
    }

    private var addTrack: some View {
        Button("Add track", systemImage: stacked ? "plus" : "plus.circle") {
            let track = ManualAlbumDraft.Track()
            disc.tracks.append(track)
            focus = .track(track.id)
        }
        .frame(minHeight: 28)
        .accessibilityLabel("Add track to disc \(number)")
        .accessibilityIdentifier("manual.addTrack.\(number)")
    }

    private func row(_ track: Binding<ManualAlbumDraft.Track>, at index: Int) -> some View {
        let position = index + 1
        let trackID = track.wrappedValue.id
        let label = "track \(position) on disc \(number)"
        let identifier = "manual.track.\(number).\(position)"
        return HStack(spacing: gap) {
            ManualMoveButtons(label: label, index: index, count: disc.tracks.count) {
                disc.tracks.swapAt(index, $0)
            }
            Text(String(position))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .frame(width: 20)
                .accessibilityHidden(true)
            ManualTextField(text: track.title, focus: $focus, field: .track(trackID), label: "Title of \(label)",
                            identifier: "\(identifier).title", prompt: "Track title", plain: stacked)
                .onSubmit {
                    if !track.wrappedValue.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        focus = .duration(trackID)
                    }
                }
            ManualTextField(text: track.duration, focus: $focus, field: .duration(trackID),
                            label: "Duration of \(label), optional, minutes and seconds",
                            identifier: "\(identifier).duration", prompt: "m:ss", plain: stacked, centered: true)
                .frame(width: compact ? 72 : 116)
                .onSubmit {
                    if let next = disc.advance(after: trackID) {
                        focus = .track(next)
                    }
                }
            ManualRemoveButton(label: "Remove \(label)") {
                disc.tracks.remove(at: index)
            }
        }
    }
}

struct ManualMoveButtons: View {
    let label: String
    let index: Int
    let count: Int
    let move: (Int) -> Void

    var body: some View {
        VStack(spacing: 0) {
            button("chevron.up", label: "Move \(label) up", to: index - 1)
            button("chevron.down", label: "Move \(label) down", to: index + 1)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    private func button(_ symbol: String, label: String, to destination: Int) -> some View {
        Button { move(destination) } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 17)
                .contentShape(Rectangle())
        }
        .disabled(!(0 ..< count).contains(destination))
        .accessibilityLabel(label)
        .help(label)
    }
}

struct ManualRemoveButton: View {
    let label: String
    let remove: () -> Void

    var body: some View {
        Button(action: remove) {
            Image(systemName: "minus.circle")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}
