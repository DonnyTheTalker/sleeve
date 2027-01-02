import Foundation

/// A menu describes the releases on its own page, not a future selection with the same artist name.
struct ArtistRemoval: Sendable {
    let artistID: UUID
    let name: String
    let page: UUID
    let album: StoredAlbum?
    let soloIDs: Set<UUID>
    private let releases: [AlbumStore.Summary]

    private var jointCount: Int { releases.count - soloIDs.count }
    var menuTitle: String { confirmTitle + "\u{2026}" }
    var heading: String { jointCount == 0 ? "Remove artist?" : "Remove solo albums?" }
    var confirmTitle: String { jointCount == 0 ? "Remove Artist" : "Remove Solo Albums" }

    init?(artist: LibraryArtist, page: UUID, album: StoredAlbum? = nil) {
        let releases = artist.albums.filter { $0.credits.contains { $0.id == artist.id } }
        let solos = releases.filter { $0.credits.allSatisfy { $0.id == artist.id } }
        guard !solos.isEmpty else { return nil }
        if let album {
            guard releases.contains(where: { $0.id == album.id && $0.editionID == album.edition.id }),
                  album.credits.contains(where: { $0.id == artist.id }) else { return nil }
        }
        artistID = artist.id
        name = artist.name
        self.page = page
        self.album = album
        soloIDs = Set(solos.map(\.id))
        self.releases = releases
    }

    static func forAlbum(
        _ album: StoredAlbum, artist: UUID, page: UUID, store: AlbumStore, source: LibraryArtist? = nil
    ) async throws -> ArtistRemoval? {
        guard let owner = album.credits.first(where: { $0.id == artist }) else { return nil }
        if let source, source.id == artist, source.albums.contains(where: { $0.id == album.id }) {
            return ArtistRemoval(artist: source, page: page, album: album)
        }
        let releases = try await store.summaries()
        return ArtistRemoval(artist: LibraryArtist(id: artist, name: owner.name, albums: releases),
                             page: page, album: album)
    }

    func preview(in store: AlbumStore) async throws -> AlbumStore.ArtistRemovalPreview {
        guard let preview = try await store.previewArtistRemoval(of: artistID),
              preview.artistName.utf8.elementsEqual(name.utf8),
              preview.removedAlbumIDs == soloIDs, preview.retainedJointAlbumCount == jointCount,
              try await matchesPage(in: store)
        else { throw AlbumStore.RemovalError.stale }
        return preview
    }

    /// Scores can change on an open page. The preview supplies their current impact.
    private func matchesPage(in store: AlbumStore) async throws -> Bool {
        let current = try await store.summaries().filter { $0.credits.contains { $0.id == artistID } }
        guard current.count == releases.count else { return false }
        let byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        return releases.allSatisfy { row in
            guard let item = byID[row.id] else { return false }
            return item.editionID == row.editionID && item.title.utf8.elementsEqual(row.title.utf8) &&
                item.year == row.year && item.credits == row.credits && item.trackCount == row.trackCount
        }
    }
}
