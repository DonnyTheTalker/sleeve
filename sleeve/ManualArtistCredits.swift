import SwiftUI

struct ManualArtistCredits: View {
    let artists: [LibraryArtist]
    @Binding var credits: [StoredAlbum.Artist]
    @Binding var creating: Bool
    @Binding var choosing: Bool
    @Binding var name: String
    @FocusState.Binding var focus: ManualFocus?
    let stacked: Bool
    let inline: Bool
    let showingDialog: Bool

    var body: some View {
        let horizontal = inline && credits.count <= 2 && !creating
        let layout = horizontal
            ? AnyLayout(HStackLayout(spacing: 10))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        VStack(alignment: .leading, spacing: stacked ? 4 : 12) {
            Text("Album artists")
                .font(.system(size: stacked ? 13 : 17, weight: .semibold))
                .foregroundStyle(stacked ? Color(white: 0.74) : .primary)
                .accessibilityAddTraits(.isHeader)
            layout {
                ForEach(Array(credits.enumerated()), id: \.element.id) { index, artist in
                    credit(artist, at: index)
                }
                if creating {
                    artistEntry
                } else {
                    actions
                }
            }
        }
    }

    private func credit(_ artist: StoredAlbum.Artist, at index: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        return HStack(spacing: 6) {
            if credits.count > 1 {
                ManualMoveButtons(label: "artist \(index + 1)", index: index, count: credits.count) {
                    credits.swapAt(index, $0)
                }
            }
            Text(String(index + 1))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityLabel("Artist \(index + 1)")
            if !stacked {
                initials(artist.name)
            }
            Text(artist.name)
                .font(.system(size: 15, weight: .medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(artist.name)
            ManualRemoveButton(label: "Remove artist \(index + 1), \(artist.name)") {
                credits.remove(at: index)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 36)
        .background(.white.opacity(0.05), in: shape)
        .overlay { shape.strokeBorder(.white.opacity(0.17)).allowsHitTesting(false) }
    }

    private func initials(_ name: String) -> some View {
        let words = name.split(maxSplits: 2, whereSeparator: \.isWhitespace)
        return Text(String(words.prefix(2).compactMap(\.first)).uppercased())
            .font(.system(size: 12, weight: .black))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(.horizontal, 3)
            .frame(width: 32, height: 24)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 3))
            .accessibilityHidden(true)
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { actionButtons }.fixedSize()
            VStack(alignment: .leading, spacing: 8) { actionButtons }
        }
        .labelStyle(.titleAndIcon)
        .font(.system(size: 14, weight: .medium))
        .buttonStyle(.borderless)
        .frame(minHeight: 32)
        .layoutPriority(1)
        .popover(isPresented: $choosing) {
            ManualArtistPicker(artists: artists, credits: credits) { artist in
                credits.append(StoredAlbum.Artist(id: artist.id, name: artist.name))
                choosing = false
            }
            .onExitCommand { choosing = false }
        }
    }

    @ViewBuilder private var actionButtons: some View {
        Button("Choose artist…", systemImage: "person.crop.circle") { choosing = true }
            .accessibilityIdentifier("manual.chooseArtist")
            .disabled(artists.isEmpty)
        Button("New artist…", systemImage: "person.badge.plus") { creating = true }
            .accessibilityIdentifier("manual.newArtist")
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var artistEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            ManualTextField(text: $name, focus: $focus, field: .artistName, label: "Artist name",
                            identifier: "manual.artistName", prompt: "Artist name")
            HStack(spacing: 10) {
                Button("Cancel") { closeEntry() }
                    .keyboardShortcut(showingDialog ? nil : .cancelAction)
                    .accessibilityLabel("Cancel new artist")
                Button("Create artist") {
                    credits.append(StoredAlbum.Artist(id: UUID(), name: trimmedName))
                    closeEntry()
                }
                .accessibilityIdentifier("manual.createArtist")
                .disabled(trimmedName.isEmpty)
            }
        }
        .onAppear { focus = .artistName }
    }

    private func closeEntry() {
        name = ""
        creating = false
    }
}

extension LibraryArtist {
    var manualCreditContext: String {
        albums.map { album in
            let title = album.year.map { "\(album.title) (\($0))" } ?? album.title
            let albumArtist = album.credits.contains { $0.id == id }
            return albumArtist ? title : "\(title) \u{00B7} Track credit"
        }.joined(separator: ", ")
    }
}

private struct ManualArtistPicker: View {
    let artists: [LibraryArtist]
    let credits: [StoredAlbum.Artist]
    let choose: (LibraryArtist) -> Void

    @State private var filter = ""

    var body: some View {
        let matches = LibraryArtist.matching(artists, filter: filter)
        VStack(spacing: 8) {
            TextField("Filter artists", text: $filter)
                .accessibilityLabel("Filter artists")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if matches.isEmpty {
                        Text("No matching artists")
                            .foregroundStyle(.secondary)
                            .padding(8)
                    }
                    ForEach(matches) { artist in
                        option(artist)
                        Divider()
                    }
                }
            }
        }
        .frame(width: 276, height: 200)
        .padding(12)
    }

    private func option(_ artist: LibraryArtist) -> some View {
        let context = artist.manualCreditContext
        let selected = credits.contains { $0.id == artist.id }
        return Button { choose(artist) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(artist.name).fontWeight(.semibold)
                    Text(context).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark") }
            }
            .padding(8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(selected)
        .accessibilityLabel(artist.name)
        .accessibilityValue(context)
    }
}
