import Foundation
import GRDB
@testable import sleeve
import Testing

final class AlbumStoreTests {
    private let package: URL
    private let queue: DatabaseQueue
    private var store: AlbumStore { AlbumStore(writer: queue) }
    private let first = StoredAlbum.Artist(id: UUID(), name: "Circuit")
    private let second = StoredAlbum.Artist(id: UUID(), name: "Circuit")

    init() async throws {
        package = URL.temporaryDirectory.appending(component: UUID().uuidString + ".library")
        try await LibraryPackage.create(at: package)
        queue = try DatabaseQueue(path: package.appending(component: "library.sqlite").path)
    }

    deinit {
        try? queue.close()
        try? FileManager.default.removeItem(at: package)
    }

    @Test
    func summariesKeepDistinctAlbumsAndOrderedCreditsWithoutLoadingTracks() async throws {
        #expect(try await store.summaries().isEmpty)
        let recording = StoredAlbum.Recording(id: UUID(), title: "Drift", durationSeconds: nil, credits: [first])
        let track = StoredAlbum.Track(disc: 1, position: 1, recording: recording)
        let solo = album(credits: [first], tracks: [track])
        let joint = album(credits: [second, first], tracks: [track])
        try await store.insert(solo)
        try await store.insert(joint)

        try await queue.write { try $0.execute(sql: "DELETE FROM track") }
        let summaries = try await store.summaries()
        let expected = [solo, joint].sorted { $0.id.uuidString < $1.id.uuidString }.map {
            AlbumStore.Summary(id: $0.id, title: $0.title, year: $0.year, credits: $0.credits,
                               grade: nil, ratedCount: 0, trackCount: 0)
        }
        #expect(summaries == expected)
        await #expect(throws: AlbumStore.StoreError.incompleteAlbum) { try await store.album(id: joint.id) }
    }

    @Test
    func summariesKeepAlbumGradeIndependentOfTrackProgress() async throws {
        let recording = StoredAlbum.Recording(id: UUID(), title: "Drift", durationSeconds: nil, credits: [first])
        let track = StoredAlbum.Track(disc: 1, position: 1, recording: recording)
        let edition = StoredAlbum.Edition(id: UUID(), title: nil, tracks: [track])
        let album = StoredAlbum(id: UUID(), title: "Signals", year: nil, credits: [first], edition: edition)
        try await store.insert(album)
        let ratings = RatingStore(writer: queue)
        let date = Date(timeIntervalSince1970: 100)

        func summary(_ grade: Grade?, rated: Int) -> AlbumStore.Summary {
            AlbumStore.Summary(id: album.id, title: album.title, year: nil, credits: album.credits,
                               grade: grade, ratedCount: rated, trackCount: 1)
        }

        #expect(try await store.summaries() == [summary(nil, rated: 0)])
        try await ratings.setAlbumGrade(.tierA, albumID: album.id, at: date)
        #expect(try await store.summaries() == [summary(.tierA, rated: 0)])
        try await ratings.setRecordingGrade(.tierS, recordingID: recording.id, albumID: album.id, at: date)
        #expect(try await store.summaries() == [summary(.tierA, rated: 1)])
        try await ratings.setAlbumGrade(.tierB, albumID: album.id, at: date)
        #expect(try await store.summaries() == [summary(.tierB, rated: 1)])
        try await ratings.setAlbumGrade(nil, albumID: album.id, at: date)
        #expect(try await store.summaries() == [summary(nil, rated: 1)])
    }

    @Test
    func summariesCountSharedGradesPerPositionNotPerRecordingOrCredit() async throws {
        let shared = StoredAlbum.Recording(id: UUID(), title: "Drift", durationSeconds: nil, credits: [first])
        let other = StoredAlbum.Recording(id: UUID(), title: "Drift", durationSeconds: nil, credits: [first])
        let opening = StoredAlbum.Track(disc: 1, position: 1, recording: shared)
        let alternate = StoredAlbum.Track(disc: 1, position: 2, recording: other)
        let repeatTrack = StoredAlbum.Track(disc: 2, position: 1, recording: shared)
        let solo = album(credits: [first], tracks: [opening])
        let joint = album(credits: [second, first], tracks: [opening, alternate, repeatTrack])
        let ratings = RatingStore(writer: queue)
        let date = Date(timeIntervalSince1970: 100)
        try await store.insert(solo)
        try await ratings.setRecordingGrade(.tierB, recordingID: shared.id, albumID: solo.id, at: date)
        try await store.insert(joint)

        let saved = try await store.summaries()
        #expect(saved.count == 2)
        #expect(saved.contains(AlbumStore.Summary(id: solo.id, title: solo.title, year: solo.year,
                                                  credits: solo.credits, grade: nil, ratedCount: 1, trackCount: 1)))
        #expect(saved.contains(AlbumStore.Summary(id: joint.id, title: joint.title, year: joint.year,
                                                  credits: joint.credits, grade: nil, ratedCount: 2, trackCount: 3)))

        try await ratings.setRecordingGrade(.tierS, recordingID: shared.id, albumID: joint.id, at: date)
        #expect(try await store.summaries() == saved)
        try await ratings.setRecordingGrade(nil, recordingID: shared.id, albumID: joint.id, at: date)
        #expect(try await store.summaries().map(\.ratedCount) == [0, 0])
    }

    @Test
    func missingCreditsDoNotLookLikeAnEmptyLibrary() async throws {
        try await queue.write {
            try $0.execute(sql: "INSERT INTO album (id, title) VALUES (?, ?)", arguments: [UUID(), "Signals"])
        }
        await #expect(throws: AlbumStore.StoreError.incompleteAlbum) { try await store.summaries() }
    }

    @Test
    func reopensDistinctOccurrencesInDiscOrder() async throws {
        let shared = StoredAlbum.Recording(
            id: UUID(), title: "1979", durationSeconds: nil, credits: [second, first]
        )
        let live = StoredAlbum.Recording(id: UUID(), title: "1979", durationSeconds: 240, credits: [first])
        let opening = StoredAlbum.Track(disc: 1, position: 1, recording: shared)
        let alternate = StoredAlbum.Track(disc: 1, position: 7, recording: live)
        let repeatTrack = StoredAlbum.Track(disc: 2, position: 1, recording: shared)
        let edition = StoredAlbum.Edition(id: UUID(), title: nil, tracks: [repeatTrack, alternate, opening])
        let album = StoredAlbum(id: UUID(), title: "Signals", year: nil, credits: [first, second], edition: edition)

        try await store.insert(album)
        try queue.close()
        _ = try await LibraryPackage.open(at: package)
        let reopened = try DatabaseQueue(path: package.appending(component: "library.sqlite").path)
        let saved = try await AlbumStore(writer: reopened).album(id: album.id)
        try reopened.close()

        let ordered = StoredAlbum.Edition(id: edition.id, title: nil, tracks: [opening, alternate, repeatTrack])
        let expected = StoredAlbum(
            id: album.id, title: "Signals", year: nil, credits: [first, second], edition: ordered
        )
        #expect(saved == expected)
    }

    @Test
    func sameTitleAlbumsCanShareAnExistingRecording() async throws {
        let recording = StoredAlbum.Recording(id: UUID(), title: "Drift", durationSeconds: 92, credits: [first])
        let track = StoredAlbum.Track(disc: 1, position: 1, recording: recording)
        let original = album(credits: [first], tracks: [track])
        let compilation = album(credits: [second, first], tracks: [track])
        try await store.insert(original)
        try await store.insert(compilation)

        #expect(try await store.album(id: original.id) == original)
        #expect(try await store.album(id: compilation.id) == compilation)
        #expect(try await store.album(id: UUID()) == nil)
        let count = try await queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM recording") }
        #expect(count == 1)
    }

    @Test
    func conflictingIdentitiesLeaveTheSavedAlbumUntouched() async throws {
        let recording = StoredAlbum.Recording(id: UUID(), title: "Drift", durationSeconds: 92, credits: [first, second])
        let track = StoredAlbum.Track(disc: 1, position: 1, recording: recording)
        let original = album(credits: [first], tracks: [track])
        try await store.insert(original)

        let renamed = StoredAlbum.Artist(id: first.id, name: "Relay")
        let other = album(credits: [renamed], tracks: [track])
        await #expect(throws: AlbumStore.StoreError.conflictingArtist) { try await store.insert(other) }
        #expect(try await store.album(id: other.id) == nil)

        let id = recording.id
        let retitled = StoredAlbum.Recording(id: id, title: "Live", durationSeconds: 92, credits: [first, second])
        let untimed = StoredAlbum.Recording(id: id, title: "Drift", durationSeconds: nil, credits: [first, second])
        let reordered = StoredAlbum.Recording(id: id, title: "Drift", durationSeconds: 92, credits: [second, first])
        for conflict in [retitled, untimed, reordered] {
            let attempt = album(credits: [first], tracks: [.init(disc: 1, position: 1, recording: conflict)])
            await #expect(throws: AlbumStore.StoreError.conflictingRecording) { try await store.insert(attempt) }
            #expect(try await store.album(id: attempt.id) == nil)
        }
        #expect(try await store.album(id: original.id) == original)
    }

    @Test
    func duplicatePositionRollsBackEveryTable() async throws {
        let studio = StoredAlbum.Recording(id: UUID(), title: "Drift", durationSeconds: 92, credits: [first])
        let live = StoredAlbum.Recording(id: UUID(), title: "Drift", durationSeconds: 96, credits: [second])
        let opening = StoredAlbum.Track(disc: 1, position: 1, recording: studio)
        let duplicate = StoredAlbum.Track(disc: 1, position: 1, recording: live)
        let invalid = album(credits: [first], tracks: [opening, duplicate])
        await #expect(throws: DatabaseError.self) { try await store.insert(invalid) }

        try await queue.read { database in
            for table in ["artist", "album", "album_credit", "edition", "recording", "recording_credit", "track"] {
                let count = try Int.fetchOne(database, sql: "SELECT count(*) FROM \(table)")
                #expect(count == 0, "Left rows in \(table)")
            }
        }
    }

    @Test
    func requiresAlbumArtistsAndTracks() async throws {
        let recording = StoredAlbum.Recording(id: UUID(), title: "Drift", durationSeconds: nil, credits: [first])
        let uncredited = album(credits: [], tracks: [.init(disc: 1, position: 1, recording: recording)])
        let empty = album(credits: [first], tracks: [])
        for invalid in [uncredited, empty] {
            await #expect(throws: AlbumStore.StoreError.incompleteAlbum) { try await store.insert(invalid) }
            #expect(try await store.album(id: invalid.id) == nil)
        }
    }

    private func album(credits: [StoredAlbum.Artist], tracks: [StoredAlbum.Track]) -> StoredAlbum {
        let edition = StoredAlbum.Edition(id: UUID(), title: "Standard", tracks: tracks)
        return StoredAlbum(id: UUID(), title: "Signals", year: 2005, credits: credits, edition: edition)
    }
}
