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
    func advanceRequiresAValidCurrentRowAndPrefersTheExistingNextTrack() {
        var disc = ManualAlbumDraft.Disc()
        let first = disc.tracks[0].id
        let next = ManualAlbumDraft.Track()
        disc.tracks.append(next)
        disc.tracks[0].title = " \t"
        let blank = disc.advance(after: first)
        #expect(blank == nil)
        disc.tracks[0].title = "Drift"
        disc.tracks[0].duration = "1:60"
        let invalid = disc.advance(after: first)
        #expect(invalid == nil)
        disc.tracks[0].duration = " 1:59 "
        let original = disc
        let missing = disc.advance(after: UUID())
        let destination = disc.advance(after: first)
        #expect(missing == nil)
        #expect(destination == next.id)
        #expect(disc == original)
        #expect(disc.trackCount == 2)
    }

    @Test
    func returnAppendsOnePlaceholderPerDiscWithoutSavingIt() throws {
        var draft = validDraft()
        draft.discs.append(.init(tracks: [.init(title: "Relay")]))
        for index in draft.discs.indices {
            let first = draft.discs[index].tracks[0].id
            let next = draft.discs[index].advance(after: first)
            let placeholder = try #require(next)
            let repeated = draft.discs[index].advance(after: first)
            let blocked = draft.discs[index].advance(after: placeholder)
            #expect(repeated == placeholder)
            #expect(blocked == nil)
            #expect(draft.discs[index].tracks.map(\.id) == [first, placeholder])
            #expect(draft.discs[index].trackCount == 1)
        }

        draft.discs[0].tracks[1].title = "Arc"
        draft.discs[0].tracks[1].duration = "0:03"
        #expect(draft.discs[0].trackCount == 2)
        let second = draft.discs[0].tracks[1].id
        _ = draft.discs[0].advance(after: second)
        #expect(draft.discs[0].trackCount == 2)
        let original = draft
        #expect(draft.validationError == nil)
        let tracks = try draft.makeAlbum().edition.tracks
        #expect(tracks.map(\.recording.title) == ["Drift", "Arc", "Relay"])
        #expect(tracks.map(\.recording.durationSeconds) == [nil, 3, nil])
        #expect(tracks.map(\.disc) == [1, 1, 2])
        #expect(tracks.map(\.position) == [1, 2, 1])
        #expect(draft == original)
    }

    @Test
    func onlyAnUntouchedAutomaticLastRowCanBeSkipped() throws {
        var draft = validDraft()
        let first = draft.discs[0].tracks[0].id
        let next = draft.discs[0].advance(after: first)
        try #require(next != nil)
        draft.discs[0].tracks[1].title = ""
        draft.discs[0].tracks[1].duration = ""
        #expect(draft.discs[0].trackCount == 1)
        #expect(draft.validationError == nil)
        draft.discs[0].tracks.swapAt(0, 1)
        #expect(draft.discs[0].trackCount == 2)
        expectInvalid(draft)
        draft.discs[0].tracks.swapAt(0, 1)
        #expect(draft.validationError == nil)
        draft.discs[0].tracks.append(.init(title: "Relay"))
        #expect(draft.discs[0].trackCount == 3)
        expectInvalid(draft)
        draft.discs[0].tracks.removeLast()
        draft.discs[0].tracks.removeFirst()
        #expect(draft.discs[0].trackCount == 0)
        expectInvalid(draft)
    }

    @Test(arguments: [true, false])
    func clearingEitherFieldKeepsTheEditedRowRequired(automatic: Bool) throws {
        var draft = validDraft()
        if automatic {
            let first = draft.discs[0].tracks[0].id
            let next = draft.discs[0].advance(after: first)
            try #require(next != nil)
        } else {
            draft.discs[0].tracks.append(.init())
            #expect(draft.discs[0].trackCount == 2)
            expectInvalid(draft)
        }

        var titled = draft
        titled.discs[0].tracks[1].title = "Relay"
        #expect(titled.validationError == nil)
        titled.discs[0].tracks[1].title = ""
        #expect(titled.discs[0].trackCount == 2)
        expectInvalid(titled)

        draft.discs[0].tracks[1].duration = "0:30"
        #expect(draft.discs[0].trackCount == 2)
        expectInvalid(draft)
        draft.discs[0].tracks[1].duration = ""
        #expect(draft.discs[0].trackCount == 2)
        expectInvalid(draft)
    }

    @Test
    func dirtyStateReflectsEnteredTextCreditsAndChangesToTheInitialLayout() {
        var draft = ManualAlbumDraft()
        #expect(!draft.hasChanges)
        draft.title = "Signal"
        #expect(draft.hasChanges)
        draft.title = ""
        draft.year = "2"
        #expect(draft.hasChanges)
        draft.year = ""
        draft.credits = [.init(id: UUID(), name: "Circuit")]
        #expect(draft.hasChanges)
        draft.credits = []
        draft.discs[0].tracks[0].title = "Drift"
        #expect(draft.hasChanges)
        draft.discs[0].tracks[0].title = ""
        draft.discs[0].tracks[0].duration = "0:"
        #expect(draft.hasChanges)
        draft.discs[0].tracks[0].duration = ""
        #expect(!draft.hasChanges)
        draft.discs.append(.init())
        #expect(draft.hasChanges)
        draft.discs.removeLast()
        draft.discs[0].tracks.append(.init())
        #expect(draft.hasChanges)
        draft.discs[0].tracks = []
        #expect(draft.hasChanges)
    }

    @Test
    func duplicateWarningRequiresAnAlbumCreditByIDAndNeverMerges() throws {
        var draft = validDraft()
        let lead = draft.credits[0]
        let guest = StoredAlbum.Artist(id: UUID(), name: lead.name)
        let other = StoredAlbum.Artist(id: UUID(), name: lead.name)
        let saved = AlbumStore.Summary(id: UUID(), editionID: UUID(), title: "  SiGnAls\n",
                                       year: 2005, credits: [other, lead],
                                       score: nil, ratedCount: 0, trackCount: 1)
        let artists = LibraryArtist.grouped([saved], including: [(guest, saved.id)])
        draft.title = " signals  "
        draft.credits = [guest]
        #expect(!draft.isDuplicate(in: artists))
        draft.credits = [.init(id: UUID(), name: lead.name)]
        #expect(!draft.isDuplicate(in: artists))
        draft.credits.append(lead)
        #expect(draft.isDuplicate(in: artists))
        #expect(draft.validationError == nil)
        let added = try draft.makeAlbum()
        #expect(added.id != saved.id)
        #expect(added.title == "signals")
        #expect(added.credits == draft.credits)
        draft.title = "Signal"
        #expect(!draft.isDuplicate(in: artists))
    }
}

extension ManualAlbumDraftTests {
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
