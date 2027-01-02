import Foundation
import GRDB
@testable import sleeve
import Testing

final class TitleStoreTests {
    private let package: URL
    private var queue: DatabaseQueue
    private var store: AlbumStore { AlbumStore(writer: queue) }
    private let artist = StoredAlbum.Artist(id: UUID(), name: "Circuit")
    private let shared: StoredAlbum.Recording
    private let other: StoredAlbum.Recording

    init() async throws {
        shared = .init(id: UUID(), title: "Loop", durationSeconds: 100, credits: [artist])
        other = .init(id: UUID(), title: "Loop", durationSeconds: 100, credits: [artist])
        package = URL.temporaryDirectory.appending(component: UUID().uuidString + ".library")
        try await LibraryPackage.create(at: package)
        let library = try await LibraryPackage.open(at: package)
        queue = try await LibraryPackage.session(for: library, access: .init {}).writer
    }

    deinit {
        try? queue.close()
        try? FileManager.default.removeItem(at: package)
    }

    @Test
    func albumCorrectionsReachCardsAndDetailsWithoutMergingOrChangingEditionLabels() async throws {
        let first = try await insert("Zulu", shared)
        let second = try await insert("Middle", other)
        let before = try await fixedData()
        let edit = try await store.title(for: first)
        #expect(edit.original == "Zulu")
        #expect(edit.current == "Zulu")
        try await store.saveTitle("Alpha", replacing: edit)
        try await reopen()
        #expect(try await store.summaries().map(\.title) == ["Alpha", "Middle"])
        #expect(try await store.manualArtists().first?.albums.map(\.title) == ["Alpha", "Middle"])
        #expect(try await store.album(id: first.id)?.title == "Alpha")
        #expect(try await store.album(id: first.id)?.edition.title == "Standard")
        let revised = try await store.title(for: reload(first))
        try await store.saveTitle(second.title, replacing: revised)
        #expect(try await store.summaries().map(\.title) == ["Middle", "Middle"])
        let restore = try await store.title(for: reload(first))
        #expect(restore.original == first.title)
        #expect(restore.current == second.title)
        try await expectUnchanged(before)
        try await store.saveTitle(restore.original, replacing: restore)
        try await reopen()
        #expect(try await store.album(id: first.id)?.title == first.title)
        #expect(try await store.album(id: second.id)?.title == second.title)
        try await expectUnchanged(before)
        try await expectNoOverrides()
    }

    @Test
    func sharedCorrectionAndRestoreKeepIdentitiesScoresAndHistory() async throws {
        let first = try await insert("Set", shared, other, shared)
        let second = try await insert("Set", shared)
        try await scoreAndReorder(first)
        let before = try await fixedData()
        let edit = try await store.title(for: first, track: first.edition.tracks[2])
        #expect(edit.affectedAlbumCount == 2)
        #expect(try await store.title(for: first, track: first.edition.tracks[1]).affectedAlbumCount == 1)
        try await store.saveTitle("Reprise", replacing: edit)
        try await reopen()
        #expect(try await titles(first) == ["Reprise", "Loop", "Reprise"])
        #expect(try await titles(second) == ["Reprise"])
        let updated = try await reload(second)
        let restore = try await store.title(for: updated, track: updated.edition.tracks[0])
        #expect(restore.original == "Loop")
        #expect(restore.current == "Reprise")
        #expect(restore.affectedAlbumCount == 2)
        // Reading the original for a restore preview must not save it.
        #expect(try await titles(second) == ["Reprise"])
        try await expectUnchanged(before)
        try await store.saveTitle(restore.original, replacing: restore)
        try await reopen()
        #expect(try await titles(first) == ["Loop", "Loop", "Loop"])
        #expect(try await titles(second) == ["Loop"])
        try await expectUnchanged(before)
        try await expectNoOverrides()
    }

    @Test
    func blankAndMissingTargetsDoNotWrite() async throws {
        let first = try await insert("Set", shared)
        for track in [nil, first.edition.tracks[0]] {
            let edit = try await store.title(for: first, track: track)
            for blank in ["", " \t\n", "\u{A0}\u{200B}\u{3000}"] {
                await #expect(throws: AlbumStore.TitleError.blank) {
                    try await store.saveTitle(blank, replacing: edit)
                }
            }
        }
        let missing = StoredAlbum(id: UUID(), title: "Set", year: nil, credits: [artist], edition: first.edition)
        let absent = StoredAlbum.Track(disc: 1, position: 1, recording: other)
        await #expect(throws: AlbumStore.TitleError.missingTarget) { try await store.title(for: missing) }
        await #expect(throws: AlbumStore.TitleError.missingTarget) {
            try await store.title(for: first, track: absent)
        }
        try await reopen()
        #expect(try await store.album(id: first.id)?.title == first.title)
        #expect(try await titles(first) == ["Loop"])
    }

    @Test
    func staleEditsCannotOverwriteAnotherCorrectionOrReachUnpreviewedAlbums() async throws {
        let first = try await insert("Set", shared)
        let edit = try await store.title(for: first, track: first.edition.tracks[0])
        let second = try await insert("Encore", shared)
        await #expect(throws: AlbumStore.TitleError.stale) {
            try await store.saveTitle("Unconfirmed", replacing: edit)
        }
        let current = try await store.title(for: first, track: first.edition.tracks[0])
        try await store.saveTitle("Reprise", replacing: current)
        await #expect(throws: AlbumStore.TitleError.stale) {
            try await store.saveTitle("Obsolete", replacing: current)
        }
        #expect(try await titles(first) == ["Reprise"])
        #expect(try await titles(second) == ["Reprise"])
    }

    @Test
    func sameAlbumCountWithDifferentLinksRequiresNewConfirmation() async throws {
        let first = try await insert("Set", shared, shared)
        let second = try await insert("Set", shared)
        let third = try await insert("Set", other)
        let edit = try await store.title(for: first, track: first.edition.tracks[0])
        #expect(edit.affectedAlbumCount == 2)
        try await queue.write { [shared, other] database in
            try database.execute(sql: """
            UPDATE track SET recording_id = CASE WHEN edition_id = ? THEN ? ELSE ? END
            WHERE edition_id IN (?, ?)
            """, arguments: [second.edition.id, other.id, shared.id, second.edition.id, third.edition.id])
        }
        let updated = try await store.title(for: first, track: first.edition.tracks[0])
        #expect(updated.affectedAlbumCount == edit.affectedAlbumCount)
        await #expect(throws: AlbumStore.TitleError.stale) {
            try await store.saveTitle("Unconfirmed", replacing: edit)
        }
        try await expectNoOverrides()
        try await store.saveTitle("Confirmed", replacing: updated)
        try await reopen()
        #expect(try await titles(first) == ["Confirmed", "Confirmed"])
        #expect(try await titles(second) == ["Loop"])
        #expect(try await titles(third) == ["Confirmed"])
    }

    @Test
    func movedOccurrenceWithUnchangedAlbumMembershipRejectsTitleSave() async throws {
        let first = try await insert("Set", shared, other, shared, other)
        let second = try await insert("Encore", shared)
        let selected = first.edition.tracks[2]
        let edit = try await store.title(for: first, track: selected)
        #expect(edit.affectedAlbumCount == 2)
        try await queue.write { [shared, other] database in
            try database.execute(sql: """
            UPDATE track SET recording_id = CASE position WHEN 1 THEN ? ELSE ? END
            WHERE edition_id = ? AND disc = 2
            """, arguments: [other.id, shared.id, first.edition.id])
        }
        let moved = try await store.album(id: first.id)
        let swapped = moved?.edition.tracks.map(\.recording) == [shared, other, other, shared]
        #expect(swapped)
        await #expect(throws: AlbumStore.TitleError.stale) {
            try await store.saveTitle("Unconfirmed", replacing: edit)
        }
        try await expectNoOverrides()
        #expect(try await titles(second) == ["Loop"])
    }
}

extension TitleStoreTests {
    @Test
    func exactNamesAndArtworkSurviveEditsToAnAlbumAndRecordingWithEqualIDs() async throws {
        let artwork = try await reopen()
        let opening = StoredAlbum.Track(disc: 1, position: 1, recording: shared)
        let edition = StoredAlbum.Edition(id: UUID(), title: "Standard", tracks: [opening])
        let album = StoredAlbum(id: shared.id, title: "Caf\u{E9}", year: nil, credits: [artist], edition: edition)
        let cover = try ArtworkOriginal(data: sampleArtwork())
        let photo = try ArtworkOriginal(data: sampleArtwork(0.9))
        try await artwork.insert(album, cover: cover)
        let portrait = ArtworkStore.Owner.portrait(artist: artist.id, album: album.id)
        let selection = try await artwork.selection(for: portrait)
        try await artwork.replace(selection, with: photo)
        let before = try await fixedData()
        let rename = try await store.title(for: album)
        let correction = try await store.title(for: album, track: opening)
        let albumTitle = "Cafe\u{301}"
        let trackTitle = "  \u{97F3} 'Loop'  "
        try await store.saveTitle(albumTitle, replacing: rename)
        await #expect(throws: AlbumStore.TitleError.stale) {
            try await store.saveTitle(trackTitle, replacing: correction)
        }
        let refreshed = try await store.title(for: reload(album), track: opening)
        try await store.saveTitle(trackTitle, replacing: refreshed)
        let reopened = try await reopen()
        let summary = try #require(try await store.summaries().first)
        let sameEdition = summary.editionID == edition.id
        #expect(sameEdition)
        #expect(summary.title.utf8.elementsEqual(albumTitle.utf8))
        let saved = try #require(try await store.album(id: album.id))
        #expect(saved.title.utf8.elementsEqual(albumTitle.utf8))
        #expect(saved.edition.tracks.first?.recording.title == trackTitle)
        let original = try await store.title(for: saved)
        #expect(original.original.utf8.elementsEqual(album.title.utf8))
        let owner = ArtworkStore.Owner.cover(edition: summary.editionID, album: summary.id)
        for (target, image) in [(owner, cover), (portrait, photo)] {
            let current = try await reopened.selection(for: target)
            let unchanged = try await reopened.original(for: current)?.data == image.data
            #expect(unchanged)
        }
        try await expectUnchanged(before)
        try await store.saveTitle(original.original, replacing: original)
        let restored = try #require(try await store.album(id: album.id))
        #expect(restored.title.utf8.elementsEqual(album.title.utf8))
        #expect(restored.edition.tracks.first?.recording.title == trackTitle)
    }

    @Test
    func aNewWriterCannotApplyAnEditFromThePreviousSession() async throws {
        let first = try await insert("Set", shared)
        let edit = try await store.title(for: first)
        try await reopen()
        await #expect(throws: AlbumStore.TitleError.stale) {
            try await store.saveTitle("Obsolete", replacing: edit)
        }
        #expect(try await store.album(id: first.id)?.title == first.title)
    }

    @Test
    func inMemoryAlbumAndRatingSchemasSupportCorrectionsWithoutPackageMetadata() async throws {
        try queue.close()
        queue = try DatabaseQueue()
        try await queue.write { database in
            for statement in AlbumSchema.statements + RatingSchema.statements {
                try database.execute(sql: statement)
            }
        }
        let first = try await insert("Set", shared)
        let edit = try await store.title(for: first, track: first.edition.tracks[0])
        try await store.saveTitle("Reprise", replacing: edit)
        #expect(try await titles(first) == ["Reprise"])
    }

    @Test
    func reusingARecordingUsesOriginalMetadataEvenAfterAnotherCorrection() async throws {
        let first = try await insert("Set", shared)
        let edit = try await store.title(for: first, track: first.edition.tracks[0])
        try await store.saveTitle("Reprise", replacing: edit)
        let updated = try await reload(first)
        let saved = try #require(updated.edition.tracks.first)
        let revised = try await store.title(for: updated, track: saved)
        try await store.saveTitle("Encore", replacing: revised)
        let second = try await insert("Later", shared, saved.recording)
        #expect(try await titles(second) == ["Encore", "Encore"])
        let conflict = StoredAlbum.Recording(id: shared.id, title: "Encore", durationSeconds: 100, credits: [artist])
        await #expect(throws: AlbumStore.StoreError.conflictingRecording) {
            try await insert("Mismatch", conflict)
        }
        #expect(try await store.summaries().count == 2)
    }

    @Test
    func failedSavePreservesPreviousCorrection() async throws {
        let first = try await insert("Set", shared)
        let edit = try await store.title(for: first)
        try await store.saveTitle("Reprise", replacing: edit)
        let restore = try await store.title(for: reload(first))
        try await queue.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_title AFTER UPDATE ON album
            BEGIN SELECT RAISE(ABORT, 'Title unavailable'); END
            """)
        }
        try await store.saveTitle(restore.current, replacing: restore)
        await #expect(throws: DatabaseError.self) {
            try await store.saveTitle(restore.original, replacing: restore)
        }
        try await reopen()
        #expect(try await store.album(id: first.id)?.title == "Reprise")
    }
}

private extension TitleStoreTests {
    func reload(_ album: StoredAlbum) async throws -> StoredAlbum {
        try #require(try await store.album(id: album.id))
    }

    func insert(_ title: String, _ recordings: StoredAlbum.Recording...) async throws -> StoredAlbum {
        let tracks = recordings.enumerated().map { index, recording in
            StoredAlbum.Track(disc: index / 2 + 1, position: index % 2 + 1, recording: recording)
        }
        let edition = StoredAlbum.Edition(id: UUID(), title: "Standard", tracks: tracks)
        let album = StoredAlbum(id: UUID(), title: title, year: 2005, credits: [artist], edition: edition)
        try await store.insert(album)
        return album
    }

    func scoreAndReorder(_ album: StoredAlbum) async throws {
        let ratings = RatingStore(writer: queue)
        let start = Date(timeIntervalSince1970: 100)
        try await ratings.setAlbumScore(.tierA, albumID: album.id, at: start)
        for recording in [shared, other] {
            try await ratings.setRecordingScore(.tierS, recordingID: recording.id, albumID: album.id, at: start)
        }
        let order = album.edition.tracks.reversed().map { AlbumRating.Position(disc: $0.disc, position: $0.position) }
        try await ratings.setOrder(order, for: .tierS, albumID: album.id)
    }

    @discardableResult
    func reopen() async throws -> ArtworkStore {
        try queue.close()
        let library = try await LibraryPackage.open(at: package)
        let session = try await LibraryPackage.session(for: library, access: .init {})
        queue = session.writer
        return session.artwork
    }

    func titles(_ album: StoredAlbum) async throws -> [String]? {
        try await store.album(id: album.id)?.edition.tracks.map(\.recording.title)
    }

    /// Compare every persisted value except the two editable columns, including journal action IDs.
    func fixedData() async throws -> [[[DatabaseValue]]] {
        try await queue.read { database in
            let queries = ["SELECT id, title, year FROM album ORDER BY id",
                           "SELECT id, title, duration_seconds FROM recording ORDER BY id",
                           "SELECT * FROM edition ORDER BY id", "SELECT * FROM artist ORDER BY id",
                           "SELECT * FROM album_credit ORDER BY album_id, position",
                           "SELECT * FROM recording_credit ORDER BY recording_id, position",
                           "SELECT * FROM track ORDER BY edition_id, disc, position",
                           "SELECT * FROM rating_session ORDER BY id", "SELECT * FROM grade_change ORDER BY id",
                           "SELECT * FROM recording_grade ORDER BY recording_id",
                           "SELECT * FROM rating_order ORDER BY album_id, position",
                           "SELECT * FROM edition_cover ORDER BY owner_id",
                           "SELECT * FROM artist_portrait ORDER BY owner_id",
                           "SELECT * FROM library_metadata"]
            return try queries.map { query in
                try Row.fetchAll(database, sql: query).map { $0.map(\.1) }
            }
        }
    }

    func expectUnchanged(_ before: [[[DatabaseValue]]]) async throws {
        let unchanged = try await fixedData() == before
        #expect(unchanged)
    }

    func expectNoOverrides() async throws {
        try await queue.read { database in
            for table in ["album", "recording"] {
                let count = try Int.fetchOne(database, sql: "SELECT count(local_title) FROM \(table)")
                #expect(count == 0)
            }
        }
    }
}
