import Foundation
@testable import sleeve
import Testing

struct ManualAlbumDraftTests {
    @Test
    func startsWithOneEditableRowAndKeepsItsIdentity() throws {
        var draft = ManualAlbumDraft()
        #expect(draft.title.isEmpty)
        #expect(draft.year.isEmpty)
        #expect(draft.credits.isEmpty)
        try #require(draft.discs.count == 1)
        try #require(draft.discs[0].tracks.count == 1)
        let disc = draft.discs[0]
        let track = disc.tracks[0]
        #expect(track.title.isEmpty)
        #expect(track.duration.isEmpty)

        draft.discs[0].tracks[0].title = "First"
        draft.discs[0].tracks[0].duration = "2:03"
        draft.discs[0].tracks.append(.init())
        draft.discs.append(.init())
        #expect(draft.discs[0].id == disc.id)
        #expect(draft.discs[0].tracks[0].id == track.id)
        #expect(draft.discs[1].id != disc.id)
        #expect(draft.discs[0].tracks[1].id != track.id)
    }

    @Test
    func submissionTrimsTitlesButPreservesSelectedCreditsAndNumericTitles() throws {
        var draft = validDraft()
        draft.title = "\t 12  34 \n"
        draft.year = " \n"
        draft.credits = [.init(id: UUID(), name: " Circuit \t")]
        draft.discs[0].tracks[0].title = " 1979 "
        draft.discs[0].tracks[0].duration = "\t"
        let original = draft

        #expect(draft.validationError == nil)
        let album = try draft.makeAlbum()
        #expect(draft == original)
        #expect(album.title == "12  34")
        #expect(album.year == nil)
        #expect(album.credits == original.credits)
        #expect(album.edition.title == nil)
        try #require(album.edition.tracks.count == 1)
        let recording = album.edition.tracks[0].recording
        #expect(recording.title == "1979")
        #expect(recording.durationSeconds == nil)
        #expect(recording.credits == album.credits)
    }

    @Test
    func orderedCreditsAndDiscPositionsDoNotMergeMatchingNamesOrTitles() throws {
        var draft = validDraft()
        let second = StoredAlbum.Artist(id: UUID(), name: draft.credits[0].name)
        draft.credits.insert(second, at: 0)
        draft.year = " 2005 "
        draft.discs[0].tracks.append(.init(title: "Relay", duration: " 123:59 "))
        draft.discs.append(.init(tracks: [.init(title: "Drift", duration: "0:00")]))

        #expect(draft.validationError == nil)
        let album = try draft.makeAlbum()
        let tracks = album.edition.tracks
        #expect(album.year == 2005)
        #expect(album.credits == draft.credits)
        #expect(tracks.map(\.disc) == [1, 1, 2])
        #expect(tracks.map(\.position) == [1, 2, 1])
        #expect(tracks.map(\.recording.title) == ["Drift", "Relay", "Drift"])
        #expect(tracks.map(\.recording.durationSeconds) == [nil, 7439, 0])
        #expect(tracks.allSatisfy { $0.recording.credits == draft.credits })

        let next = try draft.makeAlbum()
        #expect(next.credits == draft.credits)
        let recordings = (tracks + next.edition.tracks).map(\.recording.id)
        let releases = [album.id, album.edition.id, next.id, next.edition.id]
        #expect(Set(recordings + releases).count == 10)
    }

    @Test(arguments: ["", " \t\n", "\u{00A0}"])
    func rejectsBlankAlbumArtistOrTrack(_ blank: String) {
        var draft = validDraft()
        draft.title = blank
        expectInvalid(draft)

        draft = validDraft()
        draft.credits.append(.init(id: UUID(), name: blank))
        expectInvalid(draft)

        draft = validDraft()
        draft.discs.append(.init(tracks: [.init(title: "Relay"), .init(title: blank)]))
        expectInvalid(draft)
        draft.discs[1].tracks.removeLast()
        #expect(draft.validationError == nil)
    }

    @Test
    func requiresAnArtistAndAtLeastOneTrackOnEveryDisc() {
        var draft = validDraft()
        draft.credits = []
        expectInvalid(draft)

        draft = validDraft()
        draft.discs.append(.init(tracks: []))
        expectInvalid(draft)
        draft.discs = []
        expectInvalid(draft)
    }

    @Test
    func rejectsRepeatedArtistDiscOrTrackIDs() {
        var draft = validDraft()
        let artist = draft.credits[0]
        draft.credits.append(.init(id: artist.id, name: "Other"))
        expectInvalid(draft)

        draft = validDraft()
        var copy = draft.discs[0]
        copy.tracks = [.init(title: "Other")]
        draft.discs.append(copy)
        expectInvalid(draft)

        draft = validDraft()
        let track = draft.discs[0].tracks[0]
        draft.discs.append(.init(tracks: [track]))
        expectInvalid(draft)
    }

    @Test(arguments: ["0", "-1", "10000", "20.5", "2 005", "year", "99999999999999999999"])
    func rejectsInvalidYear(_ year: String) {
        var draft = validDraft()
        draft.year = year
        expectInvalid(draft)
    }

    @Test(arguments: ["1", "1:2", ":03", "1:", "1:60", "1:000", "1:02:03", "-1:23", "+1:23", "1:+2",
                      "1: 2", "1 :02", "x:02", "0:ab", "\(Int.max):00", "\(Int.max / 60):08"])
    func rejectsInvalidOrOverflowingDuration(_ duration: String) {
        var draft = validDraft()
        draft.discs[0].tracks.append(.init(title: "Relay", duration: duration))
        expectInvalid(draft)
    }

    @Test(arguments: [1, 9999])
    func acceptsYearLimitsAndLargestRepresentableDuration(_ year: Int) throws {
        var draft = validDraft()
        draft.year = String(year)
        draft.discs[0].tracks[0].duration = "\(Int.max / 60):07"
        #expect(draft.validationError == nil)
        let album = try draft.makeAlbum()
        #expect(album.year == year)
        #expect(album.edition.tracks.first?.recording.durationSeconds == Int.max)
    }

    private func validDraft() -> ManualAlbumDraft {
        var draft = ManualAlbumDraft()
        draft.title = "Signals"
        draft.credits = [.init(id: UUID(), name: "Circuit")]
        draft.discs[0].tracks[0].title = "Drift"
        return draft
    }

    private func expectInvalid(_ draft: ManualAlbumDraft) {
        #expect(draft.validationError?.isEmpty == false)
        #expect(throws: (any Error).self) { try draft.makeAlbum() }
    }
}
