import Foundation
import GRDB
@testable import sleeve
import Testing

extension AlbumRemovalTests {
    @Test
    func previewSelectsByAlbumCreditOnlyAndCancelLeavesEverythingUntouched() async throws {
        let featured = Recording(id: UUID(), title: "Loop", durationSeconds: nil, credits: [guest])
        let first = try await insert([lead, lead], [shared, shared, other, featured])
        let second = try await insert([lead], [other, other])
        _ = try await insert([partner, lead, lead], [shared, shared])
        _ = try await insert([lead, partner], [shared])
        _ = try await insert([partner], [featured])
        try await ratings.setAlbumScore(.tierS, albumID: first.id, at: start)
        try await ratings.setRecordingScore(.tierS, recordingID: shared.id, albumID: first.id, at: start)
        try await ratings.setRecordingScore(.tierB, recordingID: other.id, albumID: first.id, at: start)
        try await ratings.setRecordingScore(.tierA, recordingID: other.id, albumID: second.id, at: start)
        let before = try await snapshot()
        let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
        #expect(preview.artistID == lead.id)
        #expect(preview.artistName == lead.name)
        #expect(preview.removedAlbumIDs == [first.id, second.id])
        #expect(preview.removedAlbumCount == 2)
        #expect(preview.removedRecordingCount == 1)
        #expect(preview.removedScoreCount == 2)
        #expect(preview.retainedRecordingCount == 2)
        #expect(preview.retainedJointAlbumCount == 2)
        #expect(preview.retainsArtist)
        try await reopen()
        try await expectRows(before)
        try await expectStaleArtist(preview)
    }

    @Test
    func jointOnlyGuestOnlyAndMissingArtistOfferNoDestructiveAction() async throws {
        let featured = Recording(id: UUID(), title: "Loop", durationSeconds: nil, credits: [guest])
        _ = try await insert([partner, lead, lead], [featured])
        _ = try await insert([partner], [featured, shared])
        let before = try await snapshot()
        for id in [lead.id, guest.id, UUID()] {
            let empty = try await store.previewArtistRemoval(of: id) == nil
            #expect(empty)
        }
        try await reopen()
        try await expectRows(before)
    }

    @Test
    func bulkRemovalDetachesBothSessionsAndPreservesExactJointDataAndClearedHistory() async throws {
        let lost = Recording(id: UUID(), title: "Lost", durationSeconds: nil, credits: [guest])
        let cleared = Recording(id: UUID(), title: "Reset", durationSeconds: nil, credits: [lead])
        let cover = try ArtworkOriginal(data: sampleArtwork())
        let first = try await insert([lead], [shared, lost, shared, cleared], cover: cover, id: shared.id)
        let second = try await insert([lead, lead], [cleared, lost, shared], cover: cover)
        let joint = try await insert([partner, lead, partner], [shared, other, shared, cleared], cover: cover)
        try await seedArtistScores(first, second, joint, lost: lost, cleared: cleared)
        for artist in [lead, partner, guest] {
            let selection = try await session.artwork.selection(for: .portrait(artist: artist.id))
            try await session.artwork.replace(selection, with: cover)
        }
        try await store.saveTitle("Edited", replacing: title(on: joint))
        try await store.saveTitle("Edited", replacing: title(on: joint, track: joint.edition.tracks[2]))
        try await store.saveTitle("Edited", replacing: title(on: joint, track: joint.edition.tracks[3]))
        let before = try await snapshot()
        let expected = try afterSoloRemoval(before, solos: [first, second], lost: lost)
        let files = try images()
        #expect(files.count == 6)
        let jointRating = try await ratings.rating(for: joint.id)
        let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
        #expect(preview.removedScoreCount == 2)
        #expect(preview.removedRecordingCount == 1)
        #expect(preview.retainedRecordingCount == 2)
        try await store.removeSoloAlbums(confirming: preview)
        try await reopen()
        try await expectRows(expected)
        #expect(try images() == files)
        #expect(try await ratings.rating(for: joint.id) == jointRating)
        #expect(try await store.summaries().map(\.id) == [joint.id])
        let saved = try #require(try await store.album(id: joint.id))
        #expect(saved.title == "Edited")
        #expect(saved.edition.tracks.map(\.recording.title) == ["Edited", "Loop", "Edited", "Edited"])
        try await expectStaleArtist(preview)
        try await ratings.setRecordingScore(.tierD, recordingID: cleared.id, albumID: joint.id, at: start + 40)
        try await reopen()
        #expect(try await ratings.score(for: cleared.id) == .tierD)
    }

    @Test
    func removeArtistDeletesOnlyTheSelectedIdentityAndKeepsGuestPortraits() async throws {
        let song = Recording(id: UUID(), title: "Loop", durationSeconds: nil, credits: [partner, guest, lead])
        let solo = try await insert([lead, lead], [song, song], id: partner.id)
        let photo = try ArtworkOriginal(data: sampleArtwork())
        for artist in [lead, partner, guest] {
            let empty = try await session.artwork.selection(for: .portrait(artist: artist.id))
            try await session.artwork.replace(empty, with: photo)
        }
        let before = try await snapshot()
        let files = try images()
        let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
        #expect(preview.removedAlbumIDs == [solo.id])
        #expect(!preview.retainsArtist)
        try await store.removeSoloAlbums(confirming: preview)
        try await reopen()

        let after = try await snapshot()
        for table in ["artist", "artist_portrait"] {
            let original = try #require(before[table])
            #expect(original.count == 3)
            #expect(after[table] == original.filter { $0[0] != lead.id.databaseValue })
        }
        let choices = try await store.manualArtists()
        #expect(Set(choices.map(\.id)) == [partner.id, guest.id])
        #expect(choices.allSatisfy { $0.albums.isEmpty })
        #expect(try await store.summaries().isEmpty)
        #expect(try images() == files)
    }

    @Test
    func disjointSolosDeleteOnlyTheirOwnDataAndLeaveUnrelatedOrphans() async throws {
        let first = try await insert([lead], [shared, shared])
        let second = try await insert([lead], [other])
        try await ratings.setAlbumScore(.tierB, albumID: first.id, at: start)
        try await ratings.setAlbumScore(.tierA, albumID: second.id, at: start)
        try await ratings.setRecordingScore(.tierS, recordingID: other.id, albumID: second.id, at: start)
        try await ratings.setRecordingScore(nil, recordingID: other.id, albumID: second.id, at: start + 1)
        let orphan = UUID()
        try await queue.write { [guest] database in
            try database.execute(sql: "INSERT INTO artist VALUES (?, ?)", arguments: [guest.id, guest.name])
            try database.execute(sql: "INSERT INTO recording (id, title) VALUES (?, 'Earlier')", arguments: [orphan])
        }
        try await ratings.setRecordingScore(.tierA, recordingID: orphan, at: start)
        let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
        #expect(!preview.retainsArtist)
        #expect(preview.removedRecordingCount == 2)
        #expect(preview.removedScoreCount == 2)
        #expect(preview.retainedRecordingCount == 0)
        #expect(preview.retainedJointAlbumCount == 0)
        try await store.removeSoloAlbums(confirming: preview)
        try await reopen()
        let saved = try await snapshot()
        #expect(saved["album"]?.isEmpty == true)
        #expect(saved["recording"]?.count == 1)
        #expect(saved["grade_change"]?.count == 1)
        #expect(try await ratings.score(for: orphan) == .tierA)
        #expect(try await store.manualArtists().map(\.id) == [guest.id])
    }

    @Test
    func songCreditAloneKeepsArtistAndPortraitWithoutMakingAnotherAlbumSolo() async throws {
        let featured = Recording(id: UUID(), title: "Guest", durationSeconds: nil, credits: [lead])
        let first = try await insert([lead], [featured])
        _ = try await insert([lead], [featured, shared])
        let kept = try await insert([partner], [featured])
        let owner = ArtworkStore.Owner.portrait(artist: lead.id)
        let selection = try await session.artwork.selection(for: owner)
        let image = try ArtworkOriginal(data: sampleArtwork())
        try await session.artwork.replace(selection, with: image)
        try await ratings.setRecordingScore(.tierA, recordingID: featured.id, albumID: first.id, at: start)
        let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
        #expect(preview.retainsArtist)
        #expect(preview.retainedJointAlbumCount == 0)
        #expect(preview.retainedRecordingCount == 1)
        try await store.removeSoloAlbums(confirming: preview)
        try await reopen()
        let edit = try await session.artwork.selection(for: owner)
        #expect(try await session.artwork.original(for: edit)?.data == image.data)
        #expect(try await store.album(id: kept.id) == kept)
        let rating = try #require(try await ratings.rating(for: kept.id))
        #expect(rating.startedAt == nil)
        #expect(rating.tracks.first?.score == .tierA)
    }

    @Test
    func failureOnSecondAlbumRollsBackTheWholeSelection() async throws {
        let cover = try ArtworkOriginal(data: sampleArtwork())
        let first = try await insert([lead], [shared, other], cover: cover)
        let second = try await insert([lead], [shared, other], cover: cover)
        _ = try await insert([lead, partner], [shared])
        try await ratings.setRecordingScore(.tierA, recordingID: shared.id, albumID: first.id, at: start)
        try await ratings.setRecordingScore(.tierS, recordingID: other.id, albumID: second.id, at: start)
        let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
        let before = try await snapshot()
        let files = try images()
        try await queue.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_second AFTER DELETE ON album
            WHEN (SELECT count(*) FROM album) = 1
            BEGIN SELECT RAISE(ABORT, 'Second album unavailable'); END
            """)
        }
        let error = await #expect(throws: DatabaseError.self) {
            try await store.removeSoloAlbums(confirming: preview)
        }
        #expect(error?.extendedResultCode == .SQLITE_CONSTRAINT_TRIGGER)
        try await reopen()
        try await expectRows(before)
        #expect(try images() == files)
    }
}

extension AlbumRemovalTests {
    @Test
    func newlyJointOrEmptySelectionCannotDeleteTheRemainingSubset() async throws {
        let first = try await insert([lead], [shared])
        let second = try await insert([lead], [other])
        for album in [first, second] {
            let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
            try await queue.write { [partner] database in
                try database.execute(sql: "INSERT OR IGNORE INTO artist VALUES (?, ?)",
                                     arguments: [partner.id, partner.name])
                try database.execute(sql: "INSERT INTO album_credit VALUES (?, 2, ?)",
                                     arguments: [album.id, partner.id])
            }
            try await expectStaleArtist(preview)
        }
        try await reopen()
        let empty = try await store.previewArtistRemoval(of: lead.id) == nil
        #expect(empty)
        #expect(try await store.summaries().count == 2)
    }

    @Test
    func addedSoloAndEqualCountAlbumSwapRequireNewConsent() async throws {
        let first = try await insert([lead], [shared])
        _ = try await insert([lead], [other])
        let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
        _ = try await insert([lead], [shared])
        try await expectStaleArtist(preview)
        try await store.removeAlbum(confirming: store.previewRemoval(of: first.id))
        let replacement = try #require(try await store.previewArtistRemoval(of: lead.id))
        #expect(replacement.removedAlbumCount == preview.removedAlbumCount)
        #expect(replacement.removedAlbumIDs != preview.removedAlbumIDs)
        try await expectStaleArtist(preview)
    }

    @Test
    func replacementSessionWithSameAlbumAndEditionIDsInvalidatesConsent() async throws {
        let first = try await insert([lead], [shared])
        _ = try await insert([lead], [shared, other])
        let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
        try await store.removeAlbum(confirming: store.previewRemoval(of: first.id))
        try await store.insert(first)
        let replacement = try #require(try await store.previewArtistRemoval(of: lead.id))
        #expect(replacement.removedAlbumIDs == preview.removedAlbumIDs)
        try await expectStaleArtist(preview)
    }

    @Test
    func retainedJointCreditAndLinkedSessionChangesInvalidatePreview() async throws {
        _ = try await insert([lead], [shared])
        _ = try await insert([lead], [shared, other])
        let joint = try await insert([lead, partner], [other])
        let kept = try await insert([guest], [shared])
        let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
        try await queue.write { [guest] database in
            try database.execute(sql: "UPDATE album_credit SET artist_id = ? WHERE album_id = ? AND position = 2",
                                 arguments: [guest.id, joint.id])
        }
        try await expectStaleArtist(preview)
        for album in [joint, kept] {
            let current = try #require(try await store.previewArtistRemoval(of: lead.id))
            try await ratings.setAlbumScore(.tierB, albumID: album.id, at: start)
            try await expectStaleArtist(current)
        }
    }

    @Test
    func newRecordingCreditCanProtectArtistWithoutChangingAnyAlbumCount() async throws {
        _ = try await insert([lead], [shared])
        _ = try await insert([partner], [other])
        let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
        #expect(!preview.retainsArtist)
        try await queue.write { [other, lead] database in
            try database.execute(sql: "INSERT INTO recording_credit VALUES (?, 1, ?)", arguments: [other.id, lead.id])
        }
        try await expectStaleArtist(preview)
        let current = try #require(try await store.previewArtistRemoval(of: lead.id))
        #expect(current.retainsArtist)
    }

    @Test
    func revertedScoreWithNewJournalEventsCannotBeSilentlyRemoved() async throws {
        let first = try await insert([lead], [shared])
        let second = try await insert([lead], [shared])
        try await ratings.setAlbumScore(.tierA, albumID: first.id, at: start)
        try await ratings.setAlbumScore(.tierA, albumID: second.id, at: start)
        let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
        try await ratings.setRecordingScore(.tierB, recordingID: shared.id, albumID: first.id, at: start + 1)
        try await ratings.setRecordingScore(nil, recordingID: shared.id, albumID: second.id, at: start + 2)
        try await expectStaleArtist(preview)
    }

    @Test
    func singleAlbumConsentStillIgnoresScoresOnOtherSolos() async throws {
        let target = try await insert([lead], [shared])
        let kept = try await insert([lead], [other])
        let preview = try await store.previewRemoval(of: target.id)
        try await ratings.setAlbumScore(.tierS, albumID: kept.id, at: start)
        try await store.removeAlbum(confirming: preview)
        try await reopen()
        #expect(try await ratings.rating(for: kept.id)?.score == .tierS)
        #expect(try await store.summaries().map(\.id) == [kept.id])
    }

    @Test
    func guestScoreOnAnUnlinkedAlbumDoesNotInvalidateConsent() async throws {
        let featured = Recording(id: UUID(), title: "Guest", durationSeconds: nil, credits: [guest])
        _ = try await insert([lead], [featured])
        _ = try await insert([lead], [shared])
        let kept = try await insert([guest], [other])
        let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
        try await ratings.setAlbumScore(.tierS, albumID: kept.id, at: start)
        try await store.removeSoloAlbums(confirming: preview)
        try await reopen()
        #expect(try await ratings.rating(for: kept.id)?.score == .tierS)
        #expect(try await store.album(id: kept.id) == kept)
        #expect(try await store.summaries().count == 1)
    }

    @Test
    func otherArtistCanSaveAnUnrelatedAlbumBeforeConfirmation() async throws {
        _ = try await insert([lead], [shared])
        _ = try await insert([lead], [shared])
        let preview = try #require(try await store.previewArtistRemoval(of: lead.id))
        let kept = try await insert([partner], [other])
        try await store.removeSoloAlbums(confirming: preview)
        try await reopen()
        #expect(try await store.album(id: kept.id) == kept)
        #expect(try await store.summaries().count == 1)
    }
}

private extension AlbumRemovalTests {
    func expectStaleArtist(_ preview: AlbumStore.ArtistRemovalPreview) async throws {
        let before = try await snapshot()
        await #expect(throws: AlbumStore.RemovalError.stale) {
            try await store.removeSoloAlbums(confirming: preview)
        }
        try await expectRows(before)
    }

    func seedArtistScores(
        _ first: StoredAlbum, _ second: StoredAlbum, _ joint: StoredAlbum, lost: Recording, cleared: Recording
    ) async throws {
        try await ratings.setAlbumScore(.tierA, albumID: first.id, at: start)
        try await ratings.setAlbumScore(.tierB, albumID: second.id, at: start + 1)
        try await ratings.setAlbumScore(nil, albumID: second.id, at: start + 2)
        try await ratings.setAlbumScore(.tierS, albumID: joint.id, at: start + 3)
        try await ratings.setRecordingScore(.tierA, recordingID: lost.id, at: start + 4)
        try await ratings.setRecordingScore(.tierB, recordingID: lost.id, albumID: first.id, at: start + 5)
        try await ratings.setRecordingScore(.tierD, recordingID: lost.id, albumID: second.id, at: start + 6)
        try await ratings.setRecordingScore(.tierA, recordingID: cleared.id, albumID: second.id, at: start + 7)
        try await ratings.setRecordingScore(nil, recordingID: cleared.id, albumID: first.id, at: start + 8)
        try await ratings.setRecordingScore(.tierB, recordingID: shared.id, albumID: first.id, at: start + 9)
        try await ratings.setRecordingScore(.tierA, recordingID: shared.id, albumID: joint.id, at: start + 10)
        try await ratings.setRecordingScore(.tierS, recordingID: shared.id, albumID: second.id, at: start + 11)
        try await ratings.setRecordingScore(.tierS, recordingID: other.id, albumID: joint.id, at: start + 12)
        let order = [AlbumRating.Position(disc: 2, position: 1), .init(disc: 1, position: 2),
                     .init(disc: 1, position: 1)]
        try await ratings.setOrder(order, for: .tierS, albumID: joint.id)
    }

    /// Both solos and their exclusive recording disappear, but the guest and every portrait remain.
    func afterSoloRemoval(_ rows: Rows, solos: [StoredAlbum], lost: Recording) throws -> Rows {
        var expected = rows
        let albums = solos.map(\.id.databaseValue)
        let editions = solos.map(\.edition.id.databaseValue)
        let sessions = try #require(rows["rating_session"]).filter { albums.contains($0[1]) }.map { $0[0] }
        #expect(sessions.count == 2)
        let recording = [lost.id.databaseValue]
        let removed = ["album": albums, "album_credit": albums, "rating_order": albums, "rating_session": sessions,
                       "edition": editions, "edition_cover": editions, "track": editions, "recording": recording,
                       "recording_grade": recording, "recording_credit": recording]
        for (table, keys) in removed {
            expected[table]?.removeAll { keys.contains($0[0]) }
        }
        expected["grade_change"] = rows["grade_change"]?.compactMap { row in
            if recording.contains(row[5]) { return nil }
            guard sessions.contains(row[4]) else { return row }
            guard row[5] != .null else { return nil }
            var event = row
            event[4] = .null
            return event
        }
        #expect(expected["grade_change"]?.count == 7)
        return expected
    }
}
