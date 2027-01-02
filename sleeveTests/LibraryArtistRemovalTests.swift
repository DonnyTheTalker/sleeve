import Foundation
import GRDB
import Observation
@testable import sleeve
import Testing

@MainActor
final class LibraryArtistRemovalTests {
    private let root = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    private let startup: LibraryStartup
    private let library: LibraryPackage.Descriptor
    private var store: AlbumStore
    private let artist = StoredAlbum.Artist(id: UUID(), name: "Circuit")
    private let other = StoredAlbum.Artist(id: UUID(), name: "Circuit")
    private let solo: StoredAlbum

    init() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        startup = LibraryStartup(bookmarks: LibraryBookmarks(
            file: root.appending(component: "selection.plist"),
            musicDirectory: root.appending(component: "Music", directoryHint: .isDirectory),
            make: { try JSONEncoder().encode($0) }, resolve: { try (JSONDecoder().decode(URL.self, from: $0), false) },
            beginAccess: { _ in {} }
        ))
        await startup.start()
        await startup.create(in: root)
        do {
            guard case let .ready(opened) = startup.phase else { throw LibraryPackage.OpenError.inaccessible }
            library = opened
            store = try await startup.albumStore(for: opened)
        } catch {
            try FileManager.default.removeItem(at: root)
            throw error
        }
        let first = StoredAlbum.Recording(id: UUID(), title: "Signal", durationSeconds: nil, credits: [artist])
        let last = StoredAlbum.Recording(id: UUID(), title: "Signal", durationSeconds: nil, credits: [])
        let tracks = [first, last, first].enumerated().map {
            StoredAlbum.Track(disc: 1, position: $0.offset + 1, recording: $0.element)
        }
        solo = StoredAlbum(id: UUID(), title: "Pulse", year: 2005, credits: [artist, artist],
                           edition: .init(id: UUID(), title: nil, tracks: tracks))
        try await store.insert(solo)
    }

    deinit {
        do {
            try store.writer.close()
            try FileManager.default.removeItem(at: root)
        } catch { Issue.record(error) }
    }

    @discardableResult
    private func add(_ year: Int?, _ credits: [StoredAlbum.Artist]) async throws -> StoredAlbum {
        let tracks = Array(solo.edition.tracks.prefix(credits == [artist] ? 2 : 1))
        let album = StoredAlbum(id: UUID(), title: solo.title, year: year, credits: credits,
                                edition: .init(id: UUID(), title: nil, tracks: tracks))
        try await store.insert(album)
        return album
    }

    private func menu(_ album: StoredAlbum? = nil, for id: UUID? = nil) async throws -> ArtistRemoval {
        let artists = try await startup.artists(in: library)
        let owner = try #require(artists.first { $0.id == (id ?? artist.id) })
        return try #require(ArtistRemoval(artist: owner, page: startup.pageID, album: album))
    }

    private func open(_ action: ArtistRemoval) async throws -> AlbumRemoval {
        let request = try #require(startup.beginRemoval(of: action))
        #expect(startup.submitRemoval(request) == nil)
        await startup.loadRemoval(request)
        return request
    }

    private func quit() async -> Bool {
        await withCheckedContinuation { reply in
            if !startup.deferTermination({ reply.resume(returning: $0) }) { reply.resume(returning: false) }
        }
    }

    @Test
    func repeatedCreditsAreSoloAndCancelLeavesEverythingUntouched() async throws {
        let action = try await menu()
        #expect(action.menuTitle == "Remove Artist\u{2026}")
        let request = try await open(action)
        #expect(request.heading == "Remove artist?")
        #expect(request.confirmTitle == "Remove Artist")
        #expect(request.summary?.details == "1 album \u{00B7} 2 songs")
        #expect(request.summary?.lost == "1 album and 2 songs")
        #expect(request.summary?.removedAlbums == ["Pulse (2005)"])
        #expect(request.summary?.retained == nil)
        startup.endRemoval(request)
        #expect(!request.canConfirm)
        let fresh = try await open(action)
        startup.endRemoval(request)
        #expect(startup.submitRemoval(request) == nil)
        #expect(startup.removal === fresh)
        #expect(try await store.album(id: solo.id) == solo)
        let save = try #require(startup.submitRemoval(fresh))
        #expect(await save.value)
        #expect(try await store.manualArtists().isEmpty)
        #expect(startup.selectedAlbumID == nil)
    }

    @Test
    func gridCountsAcrossEntireSelectionAndPreservesBothJointTilesOnReopen() async throws {
        try await add(2006, [artist])
        let joint = try await add(2007, [other, artist])
        let ratings = RatingStore(writer: store.writer)
        try await ratings.setAlbumScore(.tierA, albumID: solo.id, at: .now)
        for track in solo.edition.tracks.prefix(2) {
            try await ratings.setRecordingScore(.tierS, recordingID: track.recording.id, albumID: solo.id, at: .now)
        }
        let action = try await menu()
        #expect(action.menuTitle == "Remove Solo Albums\u{2026}")
        let request = try await open(action)
        #expect(request.heading == "Remove solo albums?")
        #expect(request.confirmTitle == "Remove Solo Albums")
        let summary = try #require(request.summary)
        #expect(summary.title == artist.name)
        #expect(summary.details == "2 solo albums \u{00B7} 2 songs")
        #expect(summary.lost == "2 solo albums and 1 song")
        #expect(summary.removedAlbums == ["Pulse (2005)", "Pulse (2006)"])
        #expect(summary.scores == "2 scores")
        #expect(summary.shared == "1 shared song")
        #expect(summary.joint == "1 joint album")
        #expect(summary.retained == "Circuit stays in your library.")
        startup.beginManualEntry(in: library)
        #expect(startup.manualEntry == nil)
        let task = try #require(startup.submitRemoval(request))
        #expect(startup.isSaving)
        #expect(startup.submitRemoval(request) == nil)
        startup.endRemoval(request)
        #expect(startup.removal === request)
        #expect(await quit())
        #expect(await task.value)
        #expect(startup.selectedAlbumID == nil)
        store = try await startup.albumStore(for: library)
        #expect(try await store.album(id: joint.id) == joint)
        let tiles = try await startup.artists(in: library)
        #expect(tiles.count == 2)
        for tile in tiles {
            #expect(tile.albums.map(\.id) == [joint.id])
            #expect(tile.albums.first?.ratedCount == 1)
            #expect(ArtistRemoval(artist: tile, page: startup.pageID) == nil)
        }
    }

    @Test(arguments: [false, true])
    func deletedAlbumSkipsOtherSolosThenUsesNextOrPreviousJoint(hasNext: Bool) async throws {
        let previous = try await add(2002, [other, artist])
        try await add(2006, [artist])
        let expected = hasNext ? try await add(nil, [artist, other]) : previous
        startup.selectAlbum(solo.id, in: library, artistID: artist.id)
        let request = try await open(menu(solo))
        let task = try #require(startup.submitRemoval(request))
        #expect(await task.value)
        #expect(startup.selectedAlbumID == expected.id)
        #expect(startup.selectedArtistID == artist.id)
    }

    @Test
    func openJointStaysSelectedAndOldScoresAndMenusAreInvalidated() async throws {
        let joint = try await add(2006, [other, artist])
        try await add(2007, [artist, other])
        let grid = try await menu()
        startup.selectAlbum(joint.id, in: library, artistID: other.id)
        #expect(startup.beginRemoval(of: grid) == nil)
        let wrong = try await menu(joint)
        #expect(startup.beginRemoval(of: wrong) == nil)
        startup.selectAlbum(joint.id, in: library, artistID: artist.id)
        let action = try await menu(joint)
        let scores = startup.ratingSaves(for: joint.id, in: library)
        try #require(scores.begin())
        #expect(startup.beginRemoval(of: action) == nil)
        scores.end(nil)
        let request = try await open(action)
        #expect(!scores.begin())
        #expect(startup.beginRemoval(of: joint, page: startup.pageID) == nil)
        let task = try #require(startup.submitRemoval(request))
        #expect(await task.value)
        #expect(startup.selectedAlbumID == joint.id)
        #expect(startup.selectedArtistID == artist.id)
        #expect(try await store.album(id: joint.id) == joint)
        #expect(!scores.begin())
        #expect(startup.beginRemoval(of: action) == nil)
    }

    @Test
    func survivingRecordingCreditAloneDoesNotCreateAnAlbumTile() async throws {
        let guest = try await add(nil, [other])
        startup.selectAlbum(solo.id, in: library, artistID: artist.id)
        let request = try await open(menu(solo))
        #expect(request.confirmTitle == "Remove Artist")
        #expect(request.summary?.retained == "Circuit stays credited on saved songs.")
        let task = try #require(startup.submitRemoval(request))
        #expect(await task.value)
        #expect(startup.selectedAlbumID == nil)
        let tiles = try await startup.artists(in: library)
        #expect(tiles.map(\.id) == [other.id])
        let choices = try await store.manualArtists()
        let preserved = try #require(choices.first { $0.id == artist.id })
        #expect(preserved.albums.map(\.id) == [guest.id])
        #expect(ArtistRemoval(artist: preserved, page: startup.pageID) == nil)
    }
}

extension LibraryArtistRemovalTests {
    @Test
    func jointNamesakesWithEqualCountsShowOnlyTheirOwnSoloTitle() async throws {
        try await store.saveTitle("North", replacing: store.title(for: solo))
        try await store.insert(StoredAlbum(id: UUID(), title: "South", year: nil, credits: [other],
                                           edition: .init(id: UUID(), title: nil, tracks: solo.edition.tracks)))
        let joint = try await add(2008, [artist, other])
        for (id, title) in [(artist.id, "North (2005)"), (other.id, "South")] {
            startup.selectAlbum(joint.id, in: library, artistID: id)
            let request = try await open(menu(joint, for: id))
            #expect(request.summary?.details == "1 solo album \u{00B7} 2 songs")
            #expect(request.summary?.removedAlbums == [title])
            startup.endRemoval(request)
        }
    }

    @Test
    func unreferencedNamesakeGuestRemainsAvailableAfterReopenButNotAsATile() async throws {
        let recording = StoredAlbum.Recording(id: UUID(), title: "Guest", durationSeconds: nil, credits: [other])
        let track = StoredAlbum.Track(disc: 1, position: 1, recording: recording)
        let release = StoredAlbum(id: UUID(), title: "Guest Mix", year: nil, credits: [artist],
                                  edition: .init(id: UUID(), title: nil, tracks: [track]))
        try await store.insert(release)
        let before = try await startup.artists(in: library)
        let filter = "circuit"
        let matches = LibraryArtist.matching(before, filter: filter)
        #expect(matches.map(\.id) == [artist.id])
        let tile = try #require(matches.first)
        let action = try #require(ArtistRemoval(artist: tile, page: startup.pageID))
        let request = try await open(action)
        let save = try #require(startup.submitRemoval(request))
        try #require(await save.value)
        try #require(await quit())
        store = try await startup.albumStore(for: library)
        let after = try await startup.artists(in: library)
        #expect(LibraryArtist.matching(after, filter: filter).isEmpty)
        let choices = try await store.manualArtists()
        #expect(choices.map(\.id) == [other.id])
        let guest = try #require(choices.first)
        #expect(guest.albums.isEmpty)
        #expect(ArtistRemoval(artist: guest, page: startup.pageID) == nil)
    }

    @Test
    func menuFromTileUsesLatestScoreAndRejectsSubsequentScoreChanges() async throws {
        let tiles = try await startup.artists(in: library)
        let source = try #require(tiles.first)
        startup.selectAlbum(solo.id, in: library, artistID: artist.id)
        let selected = try await ArtistRemoval.forAlbum(
            solo, artist: artist.id, page: startup.pageID, store: store, source: source
        )
        let action = try #require(selected)
        let ratings = RatingStore(writer: store.writer)
        try await ratings.setAlbumScore(.tierA, albumID: solo.id, at: .now)
        let request = try await open(action)
        #expect(request.summary?.scores == "1 score")
        try await ratings.setAlbumScore(.tierB, albumID: solo.id, at: .now)
        let save = try #require(startup.submitRemoval(request))
        #expect(await !save.value)
        #expect(startup.submitRemoval(request) == nil)
        #expect(try await ratings.rating(for: solo.id)?.score == .tierB)
    }

    @Test
    func uncertainInsertionBlocksArtistRemovalUntilReload() async throws {
        let tile = try await menu()
        startup.beginManualEntry(in: library)
        let entry = try #require(startup.manualEntry)
        let extra = try await add(2008, [artist])
        try await #require(startup.submitManualAlbum(extra, from: entry)).value
        #expect(startup.saveFailure != nil)
        startup.acknowledgeSaveFailure()
        startup.cancelManualEntry(entry)
        #expect(startup.needsArtistReload)
        try #require(startup.beginRemoval(of: tile) == nil)
        let fresh = try await menu()
        #expect(!startup.needsArtistReload)
        #expect(fresh.soloIDs == [solo.id, extra.id])
        let request = try await open(fresh)
        #expect(request.canConfirm)
        startup.endRemoval(request)
        #expect(try await store.summaries().count == 2)
    }

    @Test
    func renamedReleaseWithSameIDCannotBeRemovedFromAnOutdatedTile() async throws {
        let action = try await menu()
        try await store.saveTitle("Another title", replacing: store.title(for: solo))
        let request = try await open(action)
        #expect(request.error != nil)
        #expect(!request.canConfirm)
        startup.endRemoval(request)
        let fresh = try await open(menu())
        #expect(fresh.canConfirm)
        #expect(try await store.album(id: solo.id)?.title == "Another title")
    }

    @Test(arguments: [false, true])
    func lostSecondCreditRejectsRemovalAndReturnsToArtists(afterPreview: Bool) async throws {
        let joint = try await add(2008, [other, artist])
        startup.selectAlbum(joint.id, in: library, artistID: artist.id)
        let action = try await menu(joint)
        let request = try #require(startup.beginRemoval(of: action))
        if afterPreview { await startup.loadRemoval(request) }
        let removed = artist.id
        try await store.writer.write { database in
            try database.execute(sql: "DELETE FROM album_credit WHERE album_id = ? AND artist_id = ?",
                                 arguments: [joint.id, removed])
        }
        if afterPreview {
            let save = try #require(startup.submitRemoval(request))
            #expect(await !save.value)
        } else {
            await startup.loadRemoval(request)
        }
        #expect(request.error != nil)
        #expect(startup.submitRemoval(request) == nil)
        startup.endRemoval(request)
        #expect(startup.selectedAlbumID == nil)
        #expect(startup.selectedArtistID == nil)
        #expect(try await store.album(id: joint.id)?.credits == [other])
        #expect(try await store.album(id: solo.id) == solo)
    }

    @Test
    func albumMenuUsesPresentingIDAndRefusesAnObsoleteSoloSelection() async throws {
        let joint = try await add(2008, [other, artist])
        startup.selectAlbum(joint.id, in: library, artistID: artist.id)
        let page = startup.pageID
        let coauthor = try await ArtistRemoval.forAlbum(joint, artist: other.id, page: page, store: store)
        #expect(coauthor == nil)
        let selected = try await ArtistRemoval.forAlbum(joint, artist: artist.id, page: page, store: store)
        let action = try #require(selected)
        #expect(action.soloIDs == [solo.id])
        try await store.removeAlbum(confirming: store.previewRemoval(of: solo.id))
        let request = try await open(action)
        #expect(request.error != nil)
        #expect(startup.submitRemoval(request) == nil)
        startup.endRemoval(request)
        #expect(startup.selectedAlbumID == joint.id)
        #expect(try await store.album(id: joint.id) == joint)
        let fresh = try await ArtistRemoval.forAlbum(joint, artist: artist.id, page: startup.pageID, store: store)
        #expect(fresh == nil)
    }

    @Test
    func changedScopeBeforeAndAfterPreviewRequiresNewConsent() async throws {
        let old = try await menu()
        try await add(2007, [artist, other])
        let stale = try await open(old)
        #expect(stale.error != nil)
        #expect(startup.submitRemoval(stale) == nil)
        startup.endRemoval(stale)
        #expect(startup.beginRemoval(of: old) == nil)
        let current = try await open(menu())
        try await add(2008, [artist])
        let save = try #require(startup.submitRemoval(current))
        #expect(await !quit())
        #expect(await !save.value)
        #expect(current.error != nil)
        await startup.loadRemoval(current)
        #expect(startup.submitRemoval(current) == nil)
        #expect(try await store.summaries().count == 3)
        startup.endRemoval(current)
        let fresh = try await open(menu())
        #expect(fresh.summary?.lost == "2 solo albums and 1 song")
    }

    @Test
    func finderWaitsForDismissalAfterFailedWriteAndOldRequestCannotRetry() async throws {
        let request = try await open(menu())
        try await store.writer.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_solos BEFORE DELETE ON album
            BEGIN SELECT RAISE(ABORT, 'internal detail'); END
            """)
        }
        startup.openFromFinder(library.url)
        let save = try #require(startup.submitRemoval(request))
        #expect(await !save.value)
        let error = try #require(request.error)
        #expect(!error.contains("internal detail"))
        #expect(startup.phase == .ready(library))
        startup.endRemoval(request)
        while startup.phase == .busy {
            await withCheckedContinuation { reply in
                withObservationTracking { _ = startup.phase } onChange: { reply.resume() }
            }
        }
        store = try await startup.albumStore(for: library)
        #expect(startup.submitRemoval(request) == nil)
        #expect(try await store.album(id: solo.id) == solo)
    }
}
