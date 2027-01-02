import Foundation
import GRDB
@testable import sleeve
import Testing

extension AlbumRemovalTests {
    @Test
    func differentLinkedAlbumWithUnchangedCountsRequiresFreshConfirmation() async throws {
        let target = try await insert([lead], [shared, other])
        let first = try await insert([partner], [shared])
        _ = try await insert([guest], [other])
        let preview = try await store.previewRemoval(of: target.id)
        let replacement = try await insert([partner], [shared])
        try await store.removeAlbum(confirming: store.previewRemoval(of: first.id))
        let updated = try await store.previewRemoval(of: target.id)
        #expect(updated.retainedRecordingCount == preview.retainedRecordingCount)
        try await expectStale(preview)
        try await store.removeAlbum(confirming: updated)
        try await reopen()
        #expect(try await store.album(id: replacement.id) == replacement)
    }

    @Test
    func sameCountsWithDifferentLostRecordingsAreStale() async throws {
        let target = try await insert([lead], [shared, other])
        let kept = try await insert([lead, partner], [shared])
        let preview = try await store.previewRemoval(of: target.id)
        try await queue.write { [other] database in
            try database.execute(sql: "UPDATE track SET recording_id = ? WHERE edition_id = ?",
                                 arguments: [other.id, kept.edition.id])
        }
        try await expectStale(preview)
    }

    @Test
    func jointAlbumSwapWithNoRecordingLinksInvalidatesPreview() async throws {
        let target = try await insert([lead], [shared])
        let kept = try await insert([lead, partner], [other])
        let next = try await store.previewRemoval(of: target.id)
        _ = try await insert([lead, guest], [other])
        try await store.removeAlbum(confirming: store.previewRemoval(of: kept.id))
        let updated = try await store.previewRemoval(of: target.id)
        #expect(next.retainedJointAlbumCount == updated.retainedJointAlbumCount)
        try await expectStale(next)
    }

    @Test
    func anotherConnectionCanInvalidateThePreviewWithoutLosingItsEdit() async throws {
        let target = try await insert([lead], [other])
        let preview = try await store.previewRemoval(of: target.id)
        do {
            let peer = try DatabaseQueue(path: package.appending(component: "library.sqlite").path)
            defer { try? peer.close() }
            try await RatingStore(writer: peer).setAlbumScore(.tierD, albumID: target.id, at: start)
            try await expectStale(preview)
        }
        try await reopen()
        #expect(try await ratings.rating(for: target.id)?.score == .tierD)
    }

    @Test
    func simultaneousConfirmationsCommitOnlyOnce() async throws {
        let target = try await insert([lead], [shared])
        let preview = try await store.previewRemoval(of: target.id)
        let writer = store
        @Sendable func confirm() async throws -> Bool {
            do {
                try await writer.removeAlbum(confirming: preview)
                return true
            } catch AlbumStore.RemovalError.stale {
                return false
            }
        }
        async let first = confirm()
        async let second = confirm()
        let results = try await [first, second]
        #expect(results.filter { $0 }.count == 1)
        try await reopen()
        #expect(try await store.summaries().isEmpty)
    }

    @Test
    func replacedWriterAndExactTitleBytesInvalidatePreview() async throws {
        let target = try await insert([lead], [shared])
        let rename = try await title(on: target)
        try await store.saveTitle("Caf\u{E9}", replacing: rename)
        let preview = try await store.previewRemoval(of: target.id)
        try await reopen()
        try await expectStale(preview)
        let fresh = try await store.previewRemoval(of: target.id)
        let current = try await title(on: target)
        try await store.saveTitle("Cafe\u{301}", replacing: current)
        try await expectStale(fresh)
        let last = try await store.previewRemoval(of: target.id)
        let edit = try await title(on: target, track: target.edition.tracks[0])
        try await store.saveTitle("New override", replacing: edit)
        try await expectStale(last)
    }

    @Test
    func changedScoreOrderAndHistoryRequireFreshConfirmationEvenAtEqualCounts() async throws {
        let target = try await insert([lead], [shared, other])
        for item in [shared, other] {
            try await ratings.setRecordingScore(.tierS, recordingID: item.id, albumID: target.id, at: start)
        }
        let preview = try await store.previewRemoval(of: target.id)
        let order = [AlbumRating.Position(disc: 1, position: 2), .init(disc: 1, position: 1)]
        try await ratings.setOrder(order, for: .tierS, albumID: target.id)
        try await expectStale(preview)
        let reordered = try await store.previewRemoval(of: target.id)
        try await ratings.setRecordingScore(.tierB, recordingID: shared.id, albumID: target.id, at: start)
        try await expectStale(reordered)
        try await ratings.setRecordingScore(.tierS, recordingID: shared.id, albumID: target.id, at: start)
        try await ratings.setOrder(order, for: .tierS, albumID: target.id)
        try await expectStale(reordered)
    }

    @Test
    func changedCoverOrPortraitOfAlbumOrRecordingArtistInvalidatesPreview() async throws {
        let solo = Recording(id: UUID(), title: "Loop", durationSeconds: nil, credits: [guest])
        let target = try await insert([lead], [solo])
        let cover = try ArtworkOriginal(data: sampleArtwork())
        let coverOwner = ArtworkStore.Owner.cover(edition: target.edition.id, album: target.id)
        for owner in [coverOwner, .portrait(artist: lead.id), .portrait(artist: guest.id)] {
            let preview = try await store.previewRemoval(of: target.id)
            let edit = try await session.artwork.selection(for: owner)
            try await session.artwork.replace(edit, with: cover)
            try await expectStale(preview)
        }
    }

    func expectStale(_ preview: AlbumStore.RemovalPreview) async throws {
        let before = try await snapshot()
        await #expect(throws: AlbumStore.RemovalError.stale) {
            try await store.removeAlbum(confirming: preview)
        }
        try await expectRows(before)
    }
}
