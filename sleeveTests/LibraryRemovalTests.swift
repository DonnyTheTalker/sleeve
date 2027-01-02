import Foundation
import GRDB
import Observation
@testable import sleeve
import Testing

@MainActor
final class LibraryRemovalTests {
    private let root = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    private let startup: LibraryStartup
    private let library: LibraryPackage.Descriptor
    private var store: AlbumStore
    private let album: StoredAlbum
    private var artist: UUID { album.credits[1].id }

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
        let credits = ["West", "East"].map { StoredAlbum.Artist(id: UUID(), name: $0) }
        let shared = StoredAlbum.Recording(id: UUID(), title: "Signal", durationSeconds: nil, credits: [])
        let separate = StoredAlbum.Recording(id: UUID(), title: "Signal", durationSeconds: nil, credits: [])
        let tracks = [shared, separate, shared].enumerated().map {
            StoredAlbum.Track(disc: 1, position: $0.offset + 1, recording: $0.element)
        }
        album = StoredAlbum(id: UUID(), title: "Waves", year: 2005, credits: credits,
                            edition: .init(id: UUID(), title: nil, tracks: tracks))
        try await store.insert(album)
        startup.selectAlbum(album.id, in: library, artistID: artist)
    }

    deinit {
        do {
            try store.writer.close()
            try FileManager.default.removeItem(at: root)
        } catch { Issue.record(error) }
    }

    @discardableResult
    private func add(_ title: String, _ year: Int?, credits: [Int] = [1]) async throws -> StoredAlbum {
        let other = StoredAlbum(id: UUID(), title: title, year: year, credits: credits.map { album.credits[$0] },
                                edition: .init(id: UUID(), title: nil, tracks: [album.edition.tracks[0]]))
        try await store.insert(other)
        return other
    }

    private func open(_ item: StoredAlbum? = nil) async throws -> AlbumRemoval {
        let request = try #require(startup.beginRemoval(of: item ?? album, page: startup.pageID))
        #expect(!request.canConfirm)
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
    func cancelAndReenterLeaveRepeatedSongsAndScoresIntact() async throws {
        try await add("Reprise", nil, credits: [0, 1])
        let ratings = RatingStore(writer: store.writer)
        try await ratings.setAlbumScore(.tierA, albumID: album.id, at: .now)
        for track in album.edition.tracks.prefix(2) {
            try await ratings.setRecordingScore(.tierS, recordingID: track.recording.id, albumID: album.id, at: .now)
        }
        let before = try await ratings.rating(for: album.id)
        let request = try await open()
        let summary = try #require(request.summary)
        #expect(summary.title == "Waves")
        #expect(summary.details == "West, East \u{00B7} 2005 \u{00B7} 2 songs")
        #expect(summary.lost == "1 album and 1 song")
        #expect(summary.scores == "2 scores")
        #expect(summary.shared == "1 shared song")
        #expect(summary.joint == "1 joint album")
        #expect(summary.isJoint)
        #expect(summary.hasSharedSongs)
        startup.endRemoval(request)
        #expect(!request.canConfirm)
        #expect(request.summary == nil)
        let fresh = try await open()
        startup.endRemoval(request)
        #expect(startup.removal === fresh)
        #expect(startup.submitRemoval(request) == nil)
        #expect(try await store.album(id: album.id) == album)
        #expect(try await ratings.rating(for: album.id) == before)
    }

    @Test
    func jointRemovalFollowsSecondArtistAcrossQuitAndReopen() async throws {
        try await add("Before", 2004)
        try await add("Earlier", 2006, credits: [0])
        try await add("Unknown", nil)
        let next = try await add("Zenith", 2006)
        let ratings = RatingStore(writer: store.writer)
        let song = album.edition.tracks[0].recording.id
        try await ratings.setRecordingScore(.tierB, recordingID: song, albumID: album.id, at: .now)
        let page = startup.pageID
        let request = try await open()
        let task = try #require(startup.submitRemoval(request))
        #expect(startup.isSaving)
        #expect(!request.canConfirm)
        startup.endRemoval(request)
        #expect(startup.removal === request)
        #expect(startup.submitRemoval(request) == nil)
        #expect(await quit())
        #expect(await task.value)
        #expect(startup.pageID != page)
        #expect(startup.removal == nil)
        #expect(startup.selectedAlbumID == next.id)
        #expect(startup.selectedArtistID == artist)
        store = try await startup.albumStore(for: library)
        #expect(try await store.album(id: album.id) == nil)
        let grid = try await startup.artists(in: library)
        let choices = try await store.manualArtists()
        for artists in [grid, choices] {
            let rows = artists.flatMap(\.albums)
            #expect(rows.count == 4)
            #expect(rows.allSatisfy { $0.id != album.id && $0.ratedCount == 1 })
        }
        let survivor = try await RatingStore(writer: store.writer).rating(for: next.id)
        #expect(survivor?.tracks.first?.score == .tierB)
    }

    @Test
    func previousThenArtistsWithNoRemainingAlbumForThePresentingArtist() async throws {
        try await add("Other", nil, credits: [0])
        let previous = try await add("Echo", 2005)
        let first = try await open()
        let save = try #require(startup.submitRemoval(first))
        #expect(await save.value)
        #expect(startup.selectedAlbumID == previous.id)
        #expect(startup.selectedArtistID == artist)
        let last = try await open(previous)
        #expect(last.summary?.lost == "1 album and 0 songs")
        #expect(last.summary?.scores == "0 scores")
        #expect(last.summary?.joint == "0 joint albums")
        let finish = try #require(startup.submitRemoval(last))
        #expect(await finish.value)
        #expect(startup.selectedAlbumID == nil)
        #expect(startup.selectedArtistID == nil)
        let grid = try await startup.artists(in: library)
        #expect(grid.map(\.id) == [album.credits[0].id])
        #expect(LibraryArtist.matching(grid, filter: "East").isEmpty)
        let choices = try await store.manualArtists()
        #expect(Set(choices.map(\.id)) == Set(album.credits.map(\.id)))
        #expect(choices.first { $0.id == artist }?.albums.isEmpty == true)
    }

    @Test
    func jointWithoutAnOriginDoesNotAssumeTheFirstArtist() async throws {
        try await add("Survivor", 2006, credits: [0])
        startup.selectAlbum(album.id, in: library)
        let request = try await open()
        let task = try #require(startup.submitRemoval(request))
        #expect(await task.value)
        #expect(startup.selectedAlbumID == nil)
        #expect(startup.selectedArtistID == nil)
    }
}

extension LibraryRemovalTests {
    @Test
    func pendingScoresOldPagesWrongOwnersAndCompetingEditorsCannotRace() async throws {
        let page = startup.pageID
        let saves = startup.ratingSaves(for: album.id, in: library)
        try #require(saves.begin())
        #expect(startup.beginRemoval(of: album, page: page) == nil)
        saves.end(nil)
        let other = try await add("Other", 2006)
        #expect(startup.beginRemoval(of: other, page: page) == nil)
        startup.selectAlbum(album.id, in: library, artistID: UUID())
        #expect(startup.beginRemoval(of: album, page: startup.pageID) == nil)
        startup.selectAlbum(album.id, in: library, artistID: artist)
        #expect(startup.beginRemoval(of: album, page: page) == nil)
        let current = startup.ratingSaves(for: album.id, in: library)
        let owner = ArtworkStore.Owner.cover(edition: album.edition.id, album: album.id)
        let key = try #require(startup.artworkRequest(for: owner, in: library, longestEdge: 8))
        let image = try #require(await startup.loadArtwork(key))
        let request = try await open()
        #expect(!current.begin())
        #expect(startup.beginArtworkEdit(image, name: album.title) == nil)
        #expect(startup.beginTitleEdit(on: album, page: startup.pageID, track: nil) == nil)
        startup.chooseAnother()
        startup.selectAlbum(other.id, in: library)
        #expect(startup.selectedAlbumID == album.id)
        let save = try #require(startup.submitRemoval(request))
        #expect(await save.value)
        #expect(startup.beginArtworkEdit(image, name: album.title) == nil)
    }

    @Test
    func staleEditionOrChangedImpactRequiresANewPreviewAndRefusesPendingQuit() async throws {
        let stale = StoredAlbum(id: album.id, title: album.title, year: album.year, credits: album.credits,
                                edition: .init(id: UUID(), title: nil, tracks: album.edition.tracks))
        let wrong = try await open(stale)
        #expect(wrong.error != nil)
        #expect(startup.submitRemoval(wrong) == nil)
        startup.endRemoval(wrong)
        #expect(startup.selectedAlbumID == album.id)
        #expect(startup.selectedArtistID == artist)
        let old = startup.ratingSaves(for: album.id, in: library)
        let page = startup.pageID
        let request = try await open()
        #expect(request.summary?.shared == "0 shared songs")
        try await add("New link", 2010)
        let task = try #require(startup.submitRemoval(request))
        #expect(await !quit())
        #expect(await !task.value)
        #expect(request.error != nil)
        await startup.loadRemoval(request)
        #expect(!request.canConfirm)
        #expect(startup.submitRemoval(request) == nil)
        #expect(try await store.album(id: album.id) == album)
        startup.endRemoval(request)
        #expect(startup.pageID != page)
        #expect(!old.begin())
        let fresh = try await open()
        #expect(fresh.summary?.shared == "1 shared song")
    }

    @Test
    func finderWaitsForConfirmationAndOldCallbacksCannotTargetReopenedSession() async throws {
        let next = try await add("Next", nil)
        let page = startup.pageID
        let request = try await open()
        startup.openFromFinder(library.url)
        #expect(startup.phase == .ready(library))
        let save = try #require(startup.submitRemoval(request))
        #expect(await save.value)
        while startup.phase == .busy {
            await withCheckedContinuation { reply in
                withObservationTracking { _ = startup.phase } onChange: { reply.resume() }
            }
        }
        store = try await startup.albumStore(for: library)
        #expect(startup.selectedAlbumID == next.id)
        #expect(startup.selectedArtistID == artist)
        #expect(startup.pageID != page)
        #expect(startup.submitRemoval(request) == nil)
        #expect(try await store.album(id: next.id) == next)
        #expect(try await store.album(id: album.id) == nil)
    }

    @Test
    func disappearanceBetweenPreviewAndAlbumReadReturnsToArtistsOnCancel() async throws {
        let writer = store.writer
        // Queue the deletion after the preview transaction and before the next read.
        try await writer.writeWithoutTransaction { database in
            database.trace(options: .profile) { [weak writer] event in
                guard case let .profile(statement, _) = event, statement.sql.hasPrefix("COMMIT") else { return }
                writer?.asyncWrite { database in
                    database.trace()
                    try database.execute(sql: """
                    DELETE FROM track;
                    DELETE FROM edition;
                    DELETE FROM album_credit;
                    DELETE FROM rating_session;
                    DELETE FROM album;
                    """)
                } completion: { _, result in
                    if case let .failure(error) = result { Issue.record(error) }
                }
            }
        }
        let request = try await open()
        try #require(try await store.album(id: album.id) == nil)
        #expect(request.error != nil)
        #expect(!request.canConfirm)
        #expect(startup.submitRemoval(request) == nil)
        startup.endRemoval(request)
        #expect(startup.selectedAlbumID == nil)
        #expect(startup.selectedArtistID == nil)
    }

    @Test
    func missingAlbumNeverReappearsAfterDismissingAStaleConfirmation() async throws {
        let request = try await open()
        try await store.removeAlbum(confirming: store.previewRemoval(of: album.id))
        let save = try #require(startup.submitRemoval(request))
        #expect(await !save.value)
        #expect(request.error != nil)
        #expect(startup.submitRemoval(request) == nil)
        startup.endRemoval(request)
        #expect(startup.selectedAlbumID == nil)
        #expect(startup.selectedArtistID == nil)
        #expect(try await store.summaries().isEmpty)
        #expect(try await startup.artists(in: library).isEmpty)
        let choices = try await store.manualArtists()
        #expect(Set(choices.map(\.id)) == Set(album.credits.map(\.id)))
        #expect(choices.allSatisfy { $0.albums.isEmpty })
    }

    @Test
    func quittingWithPreviewDoesNotRemoveOrAuthorizeTheSameAlbumOnReopen() async throws {
        let old = try await open()
        #expect(await quit())
        #expect(!old.canConfirm)
        #expect(startup.removal == nil)
        store = try await startup.albumStore(for: library)
        let current = try await open()
        #expect(startup.submitRemoval(old) == nil)
        startup.endRemoval(old)
        #expect(startup.removal === current)
        #expect(try await store.album(id: album.id) == album)
    }

    @Test
    func rollbackDoesNotLeakDetailsOrPermitBlindRetry() async throws {
        let request = try await open()
        try await store.writer.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_removal BEFORE DELETE ON album
            BEGIN SELECT RAISE(ABORT, 'internal detail'); END
            """)
        }
        let task = try #require(startup.submitRemoval(request))
        #expect(await !task.value)
        let error = try #require(request.error)
        #expect(!error.contains("internal detail"))
        #expect(startup.submitRemoval(request) == nil)
        #expect(startup.removal === request)
        #expect(startup.saveFailure == nil)
        #expect(try await store.album(id: album.id) == album)
    }
}
