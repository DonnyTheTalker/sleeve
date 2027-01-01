import SwiftUI

@MainActor
struct AlbumWorkspaceView: View {
    let model: AlbumWorkspaceModel
    let cover: (Int) -> Image?
    let portrait: Image?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let narrow = size.width < 720
            let hasSidebar = size.width >= 1080
            let compact = !hasSidebar || size.height < 720
            VStack(spacing: 0) {
                brand(compact: compact)
                if model.rating(at: model.selectedIndex) != nil {
                    if !hasSidebar {
                        artistHeader(narrow: narrow)
                    }
                    workspace(size: size, narrow: narrow, compact: compact, hasSidebar: hasSidebar)
                } else if let message = model.errorMessage {
                    ContentUnavailableView {
                        Label("Ratings unavailable", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Retry") { Task { await model.load() } }
                            .disabled(model.isBusy)
                    }
                } else {
                    ProgressView("Loading ratings")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .foregroundStyle(Color(white: 0.96))
        .background(Color(red: 0.12, green: 0.12, blue: 0.13))
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Album workspace")
        .task { await model.load() }
        .onChange(of: model.errorMessage) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
    }

    private func brand(compact: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 17))
                .accessibilityHidden(true)
            Text("sleeve")
                .font(.system(size: 20, weight: .bold))
                .fixedSize()
            Spacer(minLength: 8)
            if let message = model.errorMessage, model.rating(at: model.selectedIndex) != nil {
                Text(message)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, compact ? 16 : 22)
        .frame(minHeight: compact ? 50 : 60)
        .background(.white.opacity(0.04))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func workspace(size: CGSize, narrow: Bool, compact: Bool, hasSidebar: Bool) -> some View {
        let sidebarWidth = hasSidebar ? min(320, (size.width / 5).rounded()) : 0
        let gap: CGFloat = compact ? 18 : 32
        let columns = size.width - sidebarWidth - 3 * gap
        let availableHeight = size.height - (hasSidebar ? 248 : 340)
        let albumWidth = min((columns * 0.523).rounded(), max(304, availableHeight))
        // Keep the track scroll view's identity across the layout breakpoint.
        let layout = narrow ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            if hasSidebar {
                sidebar
                    .frame(width: sidebarWidth)
                    .background(.white.opacity(0.03))
                    .overlay(alignment: .trailing) { Divider() }
            }
            AlbumGradeView(model: model, image: cover(model.selectedIndex), narrow: narrow, compact: compact)
                .frame(width: narrow ? nil : albumWidth)
                .padding(narrow ? [] : [.leading, .vertical], gap)
            AlbumTracksView(model: model, compact: compact)
                .id(model.album.id)
                .padding(.horizontal, narrow ? 16 : gap)
                .padding(.top, narrow ? 12 : gap)
        }
    }

    private func artistHeader(narrow: Bool) -> some View {
        HStack(spacing: 10) {
            artistPortrait.frame(width: narrow ? 72 : 90)
            artistName(narrow: true).layoutPriority(1)
            if narrow || model.albums.count == 1 {
                Spacer(minLength: 0)
            }
            if model.albums.count > 1, narrow {
                Menu("Albums") {
                    ForEach(model.albums.indices, id: \.self) { index in
                        Button(model.albums[index].title) { select(index) }
                            .accessibilityIdentifier("album.select.\(index)")
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(model.isBusy)
            } else if model.albums.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(model.albums.indices, id: \.self) { index in
                            albumRow(index, horizontal: true)
                                .frame(width: 248)
                        }
                    }
                    .disabled(model.isBusy)
                }
                .defaultScrollAnchor(.trailing, for: .alignment)
                .frame(height: 60)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: narrow ? 64 : 78)
        .background(.white.opacity(0.03))
        .overlay(alignment: .bottom) { Divider() }
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                artistPortrait.padding(.horizontal, 8)
                artistName(narrow: false).padding(.horizontal, 11)
                if model.albums.count > 1 {
                    VStack(spacing: 0) {
                        ForEach(model.albums.indices, id: \.self) { index in
                            albumRow(index)
                        }
                    }
                    .disabled(model.isBusy)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var artistPortrait: some View {
        if let portrait {
            Color.clear
                .aspectRatio(1.65, contentMode: .fit)
                .overlay { portrait.resizable().scaledToFill().saturation(0) }
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .accessibilityHidden(true)
        }
    }

    private func artistName(narrow: Bool) -> some View {
        let name = model.album.credits.map(\.name).joined(separator: ", ")
        let rated = model.ratedSongCount
        let count = model.albums.count
        let songs = rated == 1 ? "1 song" : "\(rated) songs"
        let summary = count == 1 ? "\(songs) rated on this album" : "\(count) albums \u{00B7} \(songs) rated"
        return VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(.system(size: narrow ? 19 : 23, weight: .bold))
                .lineLimit(narrow ? 1 : 2)
                .accessibilityAddTraits(.isHeader)
                .help(name)
            Text(summary)
                .font(.system(size: narrow ? 12 : 14))
                .foregroundStyle(.white.opacity(0.74))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    private func albumRow(_ index: Int, horizontal: Bool = false) -> some View {
        let album = model.albums[index]
        let selected = model.selectedIndex == index
        return Button { select(index) } label: {
            HStack(spacing: 0) {
                AlbumCover(image: cover(index))
                    .frame(width: 43, height: 43)
                    .padding(.trailing, 12)
                VStack(alignment: .leading, spacing: 3) {
                    Text(album.title)
                        .font(.system(size: 15, weight: .medium))
                        .lineLimit(horizontal && album.year == nil ? 2 : 1)
                    if let year = album.year {
                        Text(String(year)).foregroundStyle(.white.opacity(0.74))
                    }
                }
                Spacer(minLength: 6)
                if let rating = model.rating(at: index) {
                    if let grade = rating.grade {
                        GradeChip(grade: grade, size: 23)
                    } else {
                        Text("\(model.ratedCount(at: index))/\(rating.tracks.count)")
                            .foregroundStyle(.white.opacity(0.74))
                            .fixedSize()
                    }
                }
            }
            .font(.system(size: 14))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.white.opacity(selected ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("album.select.\(index)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(album.title)
    }

    private func select(_ index: Int) {
        Task { await model.select(index) }
    }
}
