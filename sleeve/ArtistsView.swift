import SwiftUI

@MainActor
struct LibraryActions {
    let create: () -> Void
    let open: () -> Void
    let reveal: () -> Void
}

extension EnvironmentValues {
    @Entry var libraryActions: LibraryActions?
}

@MainActor
struct ArtistsView: View {
    struct Selection {
        let albumID: UUID
        let artistID: UUID
    }

    private let artists: [LibraryArtist]
    private let filter: Binding<String>?
    private let addAlbum: (() -> Void)?
    private let openAlbum: (Selection) -> Void
    @Environment(\.libraryActions) private var libraryActions
    @State private var localFilter = ""

    init() {
        artists = []
        filter = nil
        addAlbum = nil
        openAlbum = { _ in }
    }

    init(
        artists: [LibraryArtist], filter: Binding<String>,
        addAlbum: @escaping () -> Void, openAlbum: @escaping (Selection) -> Void
    ) {
        self.artists = artists
        self.filter = filter
        self.addAlbum = addAlbum
        self.openAlbum = openAlbum
    }

    var body: some View {
        let query = filter ?? $localFilter
        let matches = LibraryArtist.matching(artists, filter: query.wrappedValue)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        libraryMenu(compact: false)
                        Divider().frame(height: 18)
                        heading(matches.count)
                    }
                    .fixedSize()
                    HStack(spacing: 8) {
                        libraryMenu(compact: true)
                        heading(matches.count)
                    }
                    .fixedSize()
                    HStack(spacing: 8) {
                        libraryMenu(compact: true)
                        artistCount(matches.count)
                    }
                    .fixedSize()
                }
                .layoutPriority(1)
                Spacer(minLength: 10)
                ArtistFilterField(filter: query)
                    .frame(minWidth: 130, maxWidth: 220)
                if let addAlbum {
                    Button("Add album…", systemImage: "plus", action: addAlbum)
                        .labelStyle(.iconOnly)
                        .controlSize(.large)
                        .accessibilityLabel("Add album")
                        .accessibilityIdentifier("manual.add")
                        .help("Add album…")
                        .padding(.leading, 10)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            .background(Color(red: 0.12, green: 0.12, blue: 0.13))
            .overlay(alignment: .bottom) { Divider() }
            if matches.isEmpty {
                VStack(spacing: 20) {
                    recordSleeve
                    Text(ArtistsEmptyState(filter: query.wrappedValue) == .emptyLibrary
                        ? "No artists yet" : "No matching artists")
                        .font(.title2.weight(.medium))
                        .multilineTextAlignment(.center)
                }
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    let column = GridItem(.adaptive(minimum: 298, maximum: 420), spacing: 20)
                    LazyVGrid(columns: [column], alignment: .leading, spacing: 20) {
                        ForEach(matches) { artist in
                            ArtistTile(artist: artist) { openAlbum(Selection(albumID: $0, artistID: artist.id)) }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .frame(minWidth: 360, minHeight: 320)
        .background(Color(white: 0.045))
    }

    private func libraryMenu(compact: Bool) -> some View {
        Menu {
            Button("New Library…", systemImage: "plus") { libraryActions?.create() }
            Button("Open Library…", systemImage: "folder") { libraryActions?.open() }
            Divider()
            Button("Show in Finder", systemImage: "magnifyingglass") { libraryActions?.reveal() }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 17))
                if !compact {
                    Text("sleeve")
                        .font(.system(size: 20, weight: .bold))
                }
            }
            .frame(minHeight: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .disabled(libraryActions == nil)
        .help("Library")
        .accessibilityLabel("Library")
        .accessibilityIdentifier("library.actions")
    }

    private func heading(_ count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("Artists")
                .font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            artistCount(count)
        }
        .fixedSize()
    }

    private func artistCount(_ count: Int) -> some View {
        Text(String(count))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .accessibilityLabel(count == 1 ? "1 artist" : "\(count) artists")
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

private struct ArtistFilterField: View {
    @Binding var filter: String
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFilterFocused: Bool

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: 6)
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
                .onChange(of: isEnabled) {
                    if !isEnabled { isFilterFocused = false }
                }
                .onExitCommand {
                    guard isEnabled else { return }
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
        .frame(minHeight: 30)
        .background {
            outline.fill(.quaternary)
                .onTapGesture { isFilterFocused = true }
        }
        .overlay {
            outline.strokeBorder(
                isFilterFocused ? Color.primary : Color(white: 0.32),
                lineWidth: isFilterFocused ? 2 : 1
            )
            .allowsHitTesting(false)
        }
    }

    private func clearFilter() {
        filter = ""
        isFilterFocused = true
    }
}
