import Foundation
import GRDB
@testable import sleeve
import Testing

final class AlbumRemovalTests {
    typealias Artist = StoredAlbum.Artist
    typealias Recording = StoredAlbum.Recording
    typealias Rows = [String: [[DatabaseValue]]]

    let package: URL
    private(set) var session: LibraryPackage.Session
    var queue: DatabaseQueue { session.writer }
    var store: AlbumStore { AlbumStore(writer: queue) }
    var ratings: RatingStore { RatingStore(writer: queue) }
    let lead = Artist(id: UUID(), name: "Circuit")
    let partner = Artist(id: UUID(), name: "Circuit")
    let guest = Artist(id: UUID(), name: "Echo")
    let shared = Recording(id: UUID(), title: "Loop", durationSeconds: 100, credits: [])
    let other = Recording(id: UUID(), title: "Loop", durationSeconds: 100, credits: [])
    let start = Date(timeIntervalSince1970: 100)

    init() async throws {
        package = URL.temporaryDirectory.appending(component: UUID().uuidString + ".library")
        try await LibraryPackage.create(at: package)
        session = try await Self.open(package)
    }

    deinit {
        try? queue.close()
        try? FileManager.default.removeItem(at: package)
    }

    private static func open(_ package: URL) async throws -> LibraryPackage.Session {
        let library = try await LibraryPackage.open(at: package)
        return try await LibraryPackage.session(for: library, access: .init {})
    }

    func reopen() async throws {
        try queue.close()
        session = try await Self.open(package)
    }

    func title(on album: StoredAlbum, track: StoredAlbum.Track? = nil) async throws -> AlbumStore.SavedTitle {
        let loaded = try #require(try await store.album(id: album.id))
        try #require(loaded.edition.id == album.edition.id)
        guard let track else { return try await store.title(for: loaded) }
        let current = try #require(loaded.edition.tracks.first {
            $0.disc == track.disc && $0.position == track.position && $0.recording.id == track.recording.id
        })
        return try await store.title(for: loaded, track: current)
    }

    func insert(
        _ credits: [Artist], _ recordings: [Recording], cover: ArtworkOriginal? = nil, id: UUID = UUID()
    ) async throws -> StoredAlbum {
        let tracks = recordings.enumerated().map { index, recording in
            StoredAlbum.Track(disc: index / 2 + 1, position: index % 2 + 1, recording: recording)
        }
        let edition = StoredAlbum.Edition(id: UUID(), title: nil, tracks: tracks)
        let album = StoredAlbum(id: id, title: "Set", year: 2005, credits: credits, edition: edition)
        try await session.artwork.insert(album, cover: cover)
        return album
    }

    @Test
    func previewCountsDistinctLossesAndRetainedJointAlbumsWithoutWriting() async throws {
        let target = try await insert([lead, partner], [shared, shared, other, other])
        let first = try await insert([lead, partner, lead], [shared])
        _ = try await insert([guest, lead], [shared])
        _ = try await insert([lead, lead], [shared])
        _ = try await insert([guest, .init(id: UUID(), name: "Circuit")], [shared])
        let edit = try await title(on: target)
        try await store.saveTitle("Local", replacing: edit)
        try await ratings.setAlbumScore(.tierA, albumID: target.id, at: start)
        try await ratings.setRecordingScore(.tierS, recordingID: shared.id, albumID: first.id, at: start)
        try await ratings.setRecordingScore(.tierA, recordingID: other.id, albumID: target.id, at: start)
        try await ratings.setRecordingScore(.tierB, recordingID: other.id, albumID: target.id, at: start)
        let before = try await snapshot()
        let preview = try await store.previewRemoval(of: target.id)
        #expect(preview.albumID == target.id)
        #expect(preview.title == "Local")
        #expect(preview.year == 2005)
        #expect(preview.credits == [lead, partner])
        #expect(preview.removedAlbumCount == 1)
        #expect(preview.removedRecordingCount == 1)
        #expect(preview.removedScoreCount == 2)
        #expect(preview.retainedRecordingCount == 1)
        #expect(preview.retainedJointAlbumCount == 2)
        await #expect(throws: AlbumStore.RemovalError.missingAlbum) {
            try await store.previewRemoval(of: UUID())
        }
        try await reopen()
        try await expectRows(before)
    }

    @Test
    func removingJointAlbumPreservesExactSharedJournalTitlesOrderCreditsAndImages() async throws {
        let cleared = Recording(id: UUID(), title: "Cleared", durationSeconds: nil, credits: [partner])
        let exclusive = Recording(id: UUID(), title: "Loop", durationSeconds: nil, credits: [guest])
        let cover = try ArtworkOriginal(data: sampleArtwork())
        let target = try await insert([lead, partner], [shared, exclusive, cleared, exclusive], cover: cover,
                                      id: shared.id)
        let keptCover = try ArtworkOriginal(data: sampleArtwork(0.9))
        let kept = try await insert([lead, lead], [shared, other, shared, cleared], cover: keptCover)
        try await prepareScores(target, kept, exclusive: exclusive, cleared: cleared)
        for artist in [guest, lead, partner] {
            let edit = try await session.artwork.selection(for: .portrait(artist: artist.id))
            try await session.artwork.replace(edit, with: cover)
        }
        try await store.saveTitle("Edited", replacing: title(on: kept))
        try await store.saveTitle("Edited", replacing: title(on: kept, track: kept.edition.tracks[2]))
        try await store.saveTitle("Edited", replacing: title(on: target, track: target.edition.tracks[3]))
        let files = try images()
        #expect(files.count == 5)
        let before = try await snapshot()
        let expected = try survivingRows(before, removing: target, exclusive: exclusive)
        let savedRating = try await ratings.rating(for: kept.id)
        let preview = try await store.previewRemoval(of: target.id)
        #expect(preview.retainedRecordingCount == 2)
        #expect(preview.removedRecordingCount == 1)
        #expect(preview.removedScoreCount == 2)
        try await store.removeAlbum(confirming: preview)
        try await reopen()
        try await expectRows(expected)
        #expect(try images() == files)
        #expect(try await store.album(id: target.id) == nil)
        #expect(try await ratings.rating(for: kept.id) == savedRating)
        let saved = try #require(try await store.album(id: kept.id))
        #expect(saved.title == "Edited")
        #expect(saved.edition.tracks.map(\.recording.title) == ["Edited", "Loop", "Edited", "Cleared"])
        try await ratings.setRecordingScore(.tierC, recordingID: shared.id, albumID: kept.id, at: start)
        try await reopen()
        #expect(try await ratings.score(for: shared.id) == .tierC)
    }

    @Test
    func removingLastAlbumLeavesUnrelatedOrphansAndClearedArtworkFilesAlone() async throws {
        let cover = try ArtworkOriginal(data: sampleArtwork())
        let target = try await insert([lead], [other], cover: cover)
        let owner = ArtworkStore.Owner.cover(edition: target.edition.id, album: target.id)
        let choice = try await session.artwork.selection(for: owner)
        try await session.artwork.clear(choice)
        try await queue.write { [shared, guest] database in
            try database.execute(sql: "INSERT INTO recording (id, title) VALUES (?, ?)",
                                 arguments: [shared.id, shared.title])
            try database.execute(sql: "INSERT INTO artist VALUES (?, ?)", arguments: [guest.id, guest.name])
        }
        try await ratings.setRecordingScore(.tierB, recordingID: shared.id, at: start)
        let files = try images()
        let preview = try await store.previewRemoval(of: target.id)
        #expect(preview.removedScoreCount == 0)
        #expect(preview.retainedRecordingCount == 0)
        try await store.removeAlbum(confirming: preview)
        try await reopen()
        #expect(try await store.summaries().isEmpty)
        #expect(try await ratings.score(for: shared.id) == .tierB)
        let choices = try await store.manualArtists()
        #expect(Set(choices.map(\.id)) == [lead.id, guest.id])
        #expect(choices.allSatisfy { $0.albums.isEmpty })
        let rows = try await snapshot()
        #expect(rows["recording"]?.count == 1)
        #expect(rows["edition_cover"]?.isEmpty == true)
        #expect(try images() == files)
        try await expectStale(preview)
    }

    @Test
    func lastAlbumKeepsBothAlbumAndRecordingArtistsAndTheirPortraitsForReuse() async throws {
        let solo = Recording(id: UUID(), title: "Loop", durationSeconds: nil, credits: [partner])
        let target = try await insert([lead], [solo])
        let photos = try [lead.id: sampleArtwork(), partner.id: sampleArtwork(0.9)]
        for (id, data) in photos {
            let empty = try await session.artwork.selection(for: .portrait(artist: id))
            try await session.artwork.replace(empty, with: ArtworkOriginal(data: data))
        }
        let before = try await snapshot()
        let preview = try await store.previewRemoval(of: target.id)
        try await store.removeAlbum(confirming: preview)
        try await reopen()

        let after = try await snapshot()
        #expect(after["artist"] == before["artist"])
        #expect(after["artist_portrait"] == before["artist_portrait"])
        let albums = try await store.summaries()
        #expect(LibraryArtist.grouped(albums).isEmpty)
        let choices = try await store.manualArtists()
        try #require(Set(choices.map(\.id)) == [lead.id, partner.id])
        #expect(choices.allSatisfy { $0.albums.isEmpty })

        let credits = choices.map { Artist(id: $0.id, name: $0.name) }
        let added = try await insert(credits, [shared])
        try await reopen()
        for (id, data) in photos {
            let owner = ArtworkStore.Owner.portrait(artist: id, album: added.id)
            let selection = try await session.artwork.selection(for: owner)
            let original = try await session.artwork.original(for: selection)
            #expect(original?.data == data)
        }
    }

    @Test
    func lateFailureRollsBackEveryTableAndKeepsOriginals() async throws {
        let cover = try ArtworkOriginal(data: sampleArtwork())
        let target = try await insert([lead], [shared, other], cover: cover)
        _ = try await insert([partner], [shared])
        try await ratings.setAlbumScore(.tierB, albumID: target.id, at: start)
        try await ratings.setRecordingScore(.tierA, recordingID: shared.id, albumID: target.id, at: start)
        try await ratings.setRecordingScore(.tierS, recordingID: other.id, at: start)
        let preview = try await store.previewRemoval(of: target.id)
        let before = try await snapshot()
        let files = try images()
        try await queue.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_removal AFTER DELETE ON recording
            BEGIN SELECT RAISE(ABORT, 'Deletion unavailable'); END
            """)
        }
        let error = await #expect(throws: DatabaseError.self) {
            try await store.removeAlbum(confirming: preview)
        }
        #expect(error?.extendedResultCode == .SQLITE_CONSTRAINT_TRIGGER)
        try await reopen()
        try await expectRows(before)
        #expect(try images() == files)
    }
}

extension AlbumRemovalTests {
    @Test
    func removingSoloKeepsJointCreditsAndReAddingInheritsTheSharedScore() async throws {
        let target = try await insert([lead], [shared, other])
        let kept = try await insert([partner, lead, lead], [shared, shared])
        let before = try await title(on: kept, track: kept.edition.tracks[1])
        try await store.saveTitle("Retained", replacing: before)
        try await ratings.setRecordingScore(.tierS, recordingID: shared.id, albumID: target.id, at: start)
        let oldEdit = try await title(on: kept, track: kept.edition.tracks[1])
        #expect(oldEdit.affectedAlbumCount == 2)
        let preview = try await store.previewRemoval(of: target.id)
        #expect(preview.retainedJointAlbumCount == 1)
        #expect(preview.retainedRecordingCount == 1)
        #expect(preview.removedScoreCount == 0)
        try await store.removeAlbum(confirming: preview)
        await #expect(throws: AlbumStore.TitleError.stale) {
            try await store.saveTitle("Outdated", replacing: oldEdit)
        }
        try await reopen()
        let album = try #require(try await store.album(id: kept.id))
        #expect(album.credits == kept.credits)
        #expect(album.edition.tracks.map(\.recording.title) == ["Retained", "Retained"])
        let added = try await insert([lead], [shared])
        try await reopen()
        let score = try #require(try await ratings.rating(for: added.id))
        #expect(score.startedAt == nil)
        #expect(score.tracks.first?.score == .tierS)
        let restored = try await title(on: added, track: added.edition.tracks[0])
        #expect(restored.affectedAlbumCount == 2)
        #expect(restored.current == "Retained")
    }

    @Test
    func unrelatedAlbumDoesNotPreventDeletionAndSharedRecordingKeepsUndatedSession() async throws {
        let target = try await insert([lead], [shared])
        let kept = try await insert([partner], [shared])
        try await ratings.setRecordingScore(.tierA, recordingID: shared.id, albumID: target.id, at: start)
        let preview = try await store.previewRemoval(of: target.id)
        _ = try await insert([guest], [other])
        try await store.removeAlbum(confirming: preview)
        try await reopen()
        let saved = try #require(try await ratings.rating(for: kept.id))
        #expect(saved.startedAt == nil)
        #expect(saved.tracks.first?.score == .tierA)
        let final = try await store.previewRemoval(of: kept.id)
        #expect(final.removedScoreCount == 1)
        try await store.removeAlbum(confirming: final)
        try await reopen()
        let rows = try await snapshot()
        #expect(rows["grade_change"]?.isEmpty == true)
        #expect(rows["recording_grade"]?.isEmpty == true)
    }
}

extension AlbumRemovalTests {
    private func prepareScores(
        _ target: StoredAlbum, _ kept: StoredAlbum, exclusive: Recording, cleared: Recording
    ) async throws {
        try await ratings.setAlbumScore(.tierA, albumID: target.id, at: start)
        try await ratings.setAlbumScore(.tierB, albumID: kept.id, at: start)
        try await ratings.setRecordingScore(.tierC, recordingID: exclusive.id, at: start)
        try await ratings.setRecordingScore(.tierD, recordingID: exclusive.id, albumID: target.id, at: start)
        try await ratings.setRecordingScore(.tierA, recordingID: cleared.id, albumID: target.id, at: start)
        try await ratings.setRecordingScore(nil, recordingID: cleared.id, at: start)
        try await ratings.setRecordingScore(.tierB, recordingID: shared.id, albumID: target.id, at: start)
        try await ratings.setRecordingScore(.tierA, recordingID: shared.id, albumID: kept.id, at: start + 10)
        try await ratings.setRecordingScore(.tierS, recordingID: shared.id, albumID: target.id, at: start + 20)
        try await ratings.setRecordingScore(.tierS, recordingID: other.id, albumID: kept.id, at: start)
        let order = [AlbumRating.Position(disc: 2, position: 1), .init(disc: 1, position: 2),
                     .init(disc: 1, position: 1)]
        try await ratings.setOrder(order, for: .tierS, albumID: kept.id)
    }

    private func images() throws -> [URL: Data] {
        var result: [URL: Data] = [:]
        for folder in ["Covers", "Portraits"] {
            let url = package.appending(component: folder)
            for item in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                result[item] = try Data(contentsOf: item)
            }
        }
        return result
    }

    func snapshot() async throws -> Rows {
        try await queue.read { database in
            let tables = ["album", "artist", "recording", "edition", "rating_session", "recording_grade",
                          "edition_cover", "artist_portrait", "album_credit", "recording_credit", "rating_order",
                          "track", "grade_change", "library_metadata"]
            var result: Rows = [:]
            for table in tables {
                let order = switch table {
                case "album_credit", "recording_credit": "1, 2"
                case "track", "rating_order": "1, 2, 3"
                default: "1"
                }
                let bytes = switch table {
                case "album", "recording": ", CAST(title AS BLOB), CAST(local_title AS BLOB)"
                case "edition": ", CAST(title AS BLOB)"
                case "artist": ", CAST(name AS BLOB)"
                default: ""
                }
                let sql = "SELECT *\(bytes) FROM \(table) ORDER BY \(order)"
                result[table] = try Row.fetchAll(database, sql: sql).map { $0.map(\.1) }
            }
            return result
        }
    }

    func expectRows(_ expected: Rows) async throws {
        let actual = try await snapshot()
        for (table, rows) in expected {
            let unchanged = actual[table] == rows
            #expect(unchanged, "Unexpected change in \(table)")
        }
    }

    /// Independent row oracle for the joint album fixture, including events ending in a cleared score.
    private func survivingRows(_ rows: Rows, removing target: StoredAlbum, exclusive: Recording) throws -> Rows {
        var expected = rows
        let album = target.id.databaseValue
        let edition = target.edition.id.databaseValue
        let session = try #require(rows["rating_session"]?.first { $0[1] == album }?.first)
        let recording = exclusive.id.databaseValue
        let removed = ["album": album, "album_credit": album, "rating_order": album, "rating_session": session,
                       "edition": edition, "edition_cover": edition, "track": edition, "recording": recording,
                       "recording_grade": recording, "recording_credit": recording]
        for (table, key) in removed {
            expected[table]?.removeAll { $0[0] == key }
        }
        expected["grade_change"] = rows["grade_change"]?.compactMap { row in
            if row[5] == recording { return nil }
            guard row[4] == session else { return row }
            guard row[5] != .null else { return nil }
            var event = row
            event[4] = .null
            return event
        }
        return expected
    }
}
