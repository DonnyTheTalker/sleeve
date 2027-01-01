import Foundation
@testable import sleeve
import Testing

struct LibraryArtistTests {
    @Test
    func jointAlbumsAppearOncePerArtistEvenWithRepeatedCreditsAndNames() {
        let first = StoredAlbum.Artist(id: UUID(), name: "Circuit")
        let second = StoredAlbum.Artist(id: UUID(), name: "Circuit")
        let joint = album("Signals", year: 2005, credits: [first, second, first])
        let solo = album("Signals", year: 2006, credits: [second])
        let guest = LibraryArtist(id: first.id, name: first.name, albums: [joint])
        let lead = LibraryArtist(id: second.id, name: second.name, albums: [joint, solo])
        let expected = [guest, lead].sorted { $0.id.uuidString < $1.id.uuidString }

        #expect(LibraryArtist.grouped([solo, joint, joint]) == expected)
        #expect(LibraryArtist.grouped([joint, solo]) == expected)
        #expect(LibraryArtist.grouped([]).isEmpty)
    }

    @Test
    func nameOrderIgnoresOnlyLeadingArticlesAndBreaksTiesByIdentity() {
        let names = ["The Zeros", "An Echo", "Theatre", "a Signal", "echo", "Circuit", "Amber"]
        let artists = names.map { StoredAlbum.Artist(id: UUID(), name: $0) }
        let joint = album("Signals", credits: artists)
        let ordered = LibraryArtist.grouped([joint])

        #expect(ordered.prefix(2).map(\.name) == ["Amber", "Circuit"])
        let echoes = [artists[1].id, artists[4].id].sorted { $0.uuidString < $1.uuidString }
        #expect(ordered.dropFirst(2).prefix(2).map(\.id) == echoes)
        #expect(ordered.dropFirst(4).map(\.name) == ["a Signal", "Theatre", "The Zeros"])
    }

    @Test
    func originalYearThenTitleThenIdentityWithUnknownYearsLast() {
        let artist = StoredAlbum.Artist(id: UUID(), name: "Circuit")
        let debut = album("Zenith", year: 1999, credits: [artist])
        let later = album("Lights", year: 2005, credits: [artist])
        let twin = album("Lights", year: 2005, credits: [artist])
        let earlierTitle = album("echo", year: 2005, credits: [artist])
        let unknown = album("Amber", credits: [artist])
        let otherUnknown = album("Beyond", credits: [artist])
        let albums = [otherUnknown, earlierTitle, unknown, later, debut, twin]
        let ties = [later, twin].sorted { $0.id.uuidString < $1.id.uuidString }
        let expected = [debut, earlierTitle] + ties + [unknown, otherUnknown]

        #expect(LibraryArtist.grouped(albums).first?.albums == expected)
        #expect(LibraryArtist.grouped(albums.reversed()).first?.albums == expected)
    }

    @Test
    func filterMatchesOnlyDisplayNamesPreservingOrderAndAlbums() {
        let first = StoredAlbum.Artist(id: UUID(), name: "The Circuit")
        let second = StoredAlbum.Artist(id: UUID(), name: "Relay")
        let third = StoredAlbum.Artist(id: UUID(), name: "Short Circuit")
        let joint = album("Signals", credits: [first, second, third])
        let solo = album("Relay", year: 2005, credits: [first])
        let circuit = LibraryArtist(id: first.id, name: first.name, albums: [solo, joint])
        let relay = LibraryArtist(id: second.id, name: second.name, albums: [joint])
        let short = LibraryArtist(id: third.id, name: third.name, albums: [joint])
        let artists = [short, relay, circuit]

        #expect(LibraryArtist.matching(artists, filter: " \t\n") == artists)
        #expect(LibraryArtist.matching(artists, filter: "\n cIRc \t") == [short, circuit])
        #expect(LibraryArtist.matching(artists, filter: "the") == [circuit])
        #expect(LibraryArtist.matching(artists, filter: "Relay") == [relay])
        #expect(LibraryArtist.matching(artists, filter: "Signals").isEmpty)
    }

    private func album(_ title: String, year: Int? = nil, credits: [StoredAlbum.Artist]) -> AlbumStore.Summary {
        AlbumStore.Summary(id: UUID(), editionID: UUID(), title: title, year: year, credits: credits,
                           score: nil, ratedCount: 1, trackCount: 3)
    }
}
