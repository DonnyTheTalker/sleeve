import Foundation

struct LibraryArtist: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let albums: [AlbumStore.Summary]

    static func grouped(
        _ albums: [AlbumStore.Summary],
        including artists: [(artist: StoredAlbum.Artist, albumID: UUID?)] = []
    ) -> [LibraryArtist] {
        var groups: [UUID: (name: String, albums: [UUID: AlbumStore.Summary])] = [:]
        var guests: [UUID: [StoredAlbum.Artist]] = [:]
        for (artist, albumID) in artists {
            groups[artist.id] = (artist.name, [:])
            if let albumID { guests[albumID, default: []].append(artist) }
        }
        for album in albums {
            for artist in album.credits + (guests[album.id] ?? []) {
                groups[artist.id, default: (artist.name, [:])].albums[album.id] = album
            }
        }

        return groups.map { id, group in
            let albums = group.albums.values.sorted(by: releaseOrder)
            let artist = LibraryArtist(id: id, name: group.name, albums: albums)
            return (key: sortName(group.name), artist: artist)
        }.sorted { lhs, rhs in
            let order = lhs.key.localizedCaseInsensitiveCompare(rhs.key)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.artist.id.uuidString < rhs.artist.id.uuidString
        }.map(\.artist)
    }

    static func matching(_ artists: [LibraryArtist], filter: String) -> [LibraryArtist] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return artists }
        return artists.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private static func sortName(_ name: String) -> String {
        let parts = name.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard parts.count == 2, ["a", "an", "the"].contains(parts[0].lowercased()) else { return name }
        return String(parts[1])
    }

    private static func releaseOrder(_ lhs: AlbumStore.Summary, _ rhs: AlbumStore.Summary) -> Bool {
        if lhs.year != rhs.year { return (lhs.year ?? .max) < (rhs.year ?? .max) }
        let order = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        if order != .orderedSame { return order == .orderedAscending }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
