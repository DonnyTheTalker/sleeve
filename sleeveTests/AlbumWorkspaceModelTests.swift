import Foundation
import GRDB
import Observation
@testable import sleeve
import Testing

@MainActor
final class AlbumWorkspaceModelTests {
    private let package = URL.temporaryDirectory.appending(component: UUID().uuidString + ".library")
    private var queue: DatabaseQueue
    private var store: RatingStore { RatingStore(writer: queue) }
    private let first: StoredAlbum
    private let second: StoredAlbum
    private var model: AlbumWorkspaceModel

    init() async throws {
        let artist = StoredAlbum.Artist(id: UUID(), name: "Signal Room")
        let shared = StoredAlbum.Recording(id: UUID(), title: "Pulse", durationSeconds: nil, credits: [])
        func track(_ disc: Int, _ position: Int, repeated: Bool = false) -> StoredAlbum.Track {
            let recording = StoredAlbum.Recording(id: UUID(), title: "Pulse", durationSeconds: nil, credits: [])
            return .init(disc: disc, position: position, recording: repeated ? shared : recording)
        }
        func album(_ title: String, _ tracks: [StoredAlbum.Track]) -> StoredAlbum {
            let edition = StoredAlbum.Edition(id: UUID(), title: nil, tracks: tracks)
            return .init(id: UUID(), title: title, year: nil, credits: [artist], edition: edition)
        }
        first = album("Green", [track(1, 1, repeated: true), track(1, 2)])
        second = album("Blue", [track(1, 1, repeated: true), track(1, 2), track(1, 3),
                                track(2, 1, repeated: true), track(2, 2)])
        let albums = [first, second]
        queue = try await Self.makeQueue(at: package, albums: albums)
        model = AlbumWorkspaceModel(albums: albums, ratings: RatingStore(writer: queue))
    }

    deinit {
        try? queue.close()
        try? FileManager.default.removeItem(at: package)
    }

    private static func makeQueue(at package: URL, albums: [StoredAlbum]) async throws -> DatabaseQueue {
        try await LibraryPackage.create(at: package)
        do {
            let queue = try DatabaseQueue(path: package.appending(component: "library.sqlite").path)
            let store = AlbumStore(writer: queue)
            for album in albums {
                try await store.insert(album)
            }
            return queue
        } catch {
            try? FileManager.default.removeItem(at: package)
            throw error
        }
    }

    @Test
    func failedSecondInsertRemovesTheTestPackage() async {
        let destination = URL.temporaryDirectory.appending(component: UUID().uuidString + ".library")
        defer { try? FileManager.default.removeItem(at: destination) }
        await #expect(throws: DatabaseError.self) {
            _ = try await Self.makeQueue(at: destination, albums: [first, first])
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test
    func sectionsPreserveManualOrderAndCountSharedOccurrencesByPosition() async throws {
        let tracks = second.edition.tracks
        for track in tracks.prefix(2) {
            try await store.setRecordingScore(.tierB, recordingID: track.recording.id, at: .now)
        }
        try await store.setOrder([.init(disc: 2, position: 1), .init(disc: 1, position: 2),
                                  .init(disc: 1, position: 1)], for: .tierB, albumID: second.id)
        let before = try await store.rating(for: second.id)

        await model.load()
        #expect(model.selectedIndex == 0)
        #expect(model.album == first)
        #expect(model.score == nil)
        #expect(model.ratedSongCount == 2)
        #expect(model.ratedCount(at: 0) == 1)
        #expect(model.ratedCount(at: 1) == 3)
        #expect(model.ratedCount == 1)
        #expect(model.rating(at: 1) == before)
        await model.select(1)
        #expect(model.album == second)
        #expect(model.score == nil)
        #expect(model.ratedCount == 3)
        #expect(model.sections.map(\.score) == [.tierS, .tierA, .tierB, .tierC, .tierD, nil])
        let manual = [tracks[3], tracks[1], tracks[0]]
        #expect(model.sections.map(\.tracks) == [[], [], manual, [], [], [tracks[2], tracks[4]]])
        #expect(try await store.rating(for: second.id) == before)

        await model.setScore(.tierA)
        #expect(model.ratedSongCount == 2)
        #expect(model.rating(at: 1)?.tracks == before?.tracks)
        #expect(try await store.rating(for: second.id)?.tracks == before?.tracks)
        try await store.setRecordingScore(nil, recordingID: tracks[0].recording.id, at: .now)
        await model.load()
        #expect(model.score == .tierA)
        #expect(model.ratedSongCount == 1)
        #expect(model.ratedCount(at: 0) == 0)
        #expect(model.ratedCount(at: 1) == 1)
        #expect(model.ratedCount == 1)
        #expect(model.sections.last?.tracks == [tracks[0], tracks[2], tracks[3], tracks[4]])
        #expect(model.rating(at: 0)?.tracks.allSatisfy { $0.score == nil } == true)
    }

    @Test
    func setChangeAndClearSurviveReopenWithoutScoringAnyTracks() async throws {
        await model.load()
        let other = try await store.rating(for: second.id)
        #expect(model.score == nil)
        #expect(model.sections.last?.tracks == first.edition.tracks)
        for score in [Score.tierA, .tierD, nil] {
            await model.setScore(score)
            let saved = try #require(try await store.rating(for: first.id))
            #expect(saved.score == score)
            #expect(saved.startedAt != nil)
            #expect(model.score == score)
            #expect(model.rating(at: 0) == saved)
            #expect(model.ratedCount == 0)
            #expect(model.sections.last?.tracks == first.edition.tracks)
            #expect(model.errorMessage == nil)
            await model.select(1)
            #expect(model.score == nil)
            #expect(model.rating(at: 1) == other)
            await model.select(0)
            #expect(model.score == score)

            try await reopen()
            #expect(model.rating(at: 0) == saved)
            #expect(model.score == score)
        }
    }

    private func reopen() async throws {
        try queue.close()
        _ = try await LibraryPackage.open(at: package)
        queue = try DatabaseQueue(path: package.appending(component: "library.sqlite").path)
        model = AlbumWorkspaceModel(albums: [first, second], ratings: store)
        await model.load()
    }

    private func startSave(_ save: @escaping @MainActor () async -> Void) async {
        await withCheckedContinuation { started in
            withObservationTracking {
                _ = model.isBusy
            } onChange: {
                started.resume()
            }
            Task { await save() }
        }
        #expect(model.isBusy)
    }

    @Test
    func switchingDuringSaveKeepsEachRequestOnItsOriginalAlbum() async throws {
        await model.load()
        await startSave { [model] in await model.setScore(.tierS) }
        await model.select(1)
        await model.setScore(.tierC)
        #expect(model.selectedIndex == 1)
        #expect(model.score == .tierC)
        #expect(model.rating(at: 0)?.score == .tierS)
        #expect(try await store.rating(for: first.id)?.score == .tierS)
        #expect(try await store.rating(for: second.id)?.score == .tierC)
        #expect(!model.isBusy)
    }

    private func failHistoryInsert() async throws {
        try await queue.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_history AFTER INSERT ON grade_change
            BEGIN SELECT RAISE(ABORT, 'internal detail'); END
            """)
        }
    }

    @Test
    func failedSaveKeepsConfirmedScoreAndAllowsRetry() async throws {
        await model.load()
        await model.setScore(.tierB)
        let before = try #require(model.rating(at: 0))
        try await failHistoryInsert()
        await model.setScore(nil)
        let message = try #require(model.errorMessage)
        #expect(!message.contains("internal detail"))
        #expect(!model.isBusy)
        #expect(model.rating(at: 0) == before)
        #expect(try await store.rating(for: first.id) == before)

        try await queue.write { try $0.execute(sql: "DROP TRIGGER fail_history") }
        await model.setScore(nil)
        #expect(model.errorMessage == nil)
        #expect(model.score == nil)
        #expect(try await store.rating(for: first.id) == model.rating(at: 0))
    }

    @Test
    func missingDuplicateAndUnexpectedPositionsCannotGivePartialResults() async {
        let tracks = first.edition.tracks
        let extra = StoredAlbum.Track(disc: 3, position: 1, recording: tracks[0].recording)
        for invalid in [[tracks[0]], tracks + [tracks[0]], tracks + [extra]] {
            let edition = StoredAlbum.Edition(id: first.edition.id, title: nil, tracks: invalid)
            let album = StoredAlbum(id: first.id, title: first.title, year: nil,
                                    credits: first.credits, edition: edition)
            let workspace = AlbumWorkspaceModel(albums: [album], ratings: store)
            await workspace.load()
            #expect(workspace.errorMessage != nil)
            #expect(workspace.rating(at: 0) == nil)
        }
    }

    @Test
    func mismatchedRecordingRejectsTheWholeRefreshAndRecovers() async throws {
        try await store.setRecordingScore(.tierB, recordingID: first.edition.tracks[1].recording.id, at: .now)
        await model.load()
        #expect(model.ratedSongCount == 1)
        await model.setScore(.tierA)
        let edition = second.edition
        func replaceRecording(with track: StoredAlbum.Track) async throws {
            try await queue.write { database in
                try database.execute(sql: """
                UPDATE track SET recording_id = ? WHERE edition_id = ? AND disc = 1 AND position = 1
                """, arguments: [track.recording.id, edition.id])
            }
        }
        try await replaceRecording(with: edition.tracks[1])
        await model.load()
        #expect(model.errorMessage != nil)
        #expect(!model.isBusy)
        #expect(model.rating(at: 0) == nil)
        #expect(model.rating(at: 1) == nil)
        #expect(model.ratedSongCount == 0)
        await model.setScore(.tierC)
        #expect(try await store.rating(for: first.id)?.score == .tierA)

        try await replaceRecording(with: edition.tracks[0])
        await model.load()
        #expect(model.errorMessage == nil)
        #expect(model.ratedSongCount == 1)
        #expect(model.score == .tierA)
        await model.select(1)
        #expect(model.sections.last?.tracks == edition.tracks)
    }
}

extension AlbumWorkspaceModelTests {
    @Test
    func scoringEitherOccurrenceUpdatesBothAlbumsButStartsOnlyTheSelectedSession() async throws {
        let tracks = second.edition.tracks
        await model.select(1)
        await model.setTrackScore(.tierS, for: tracks[3], albumID: second.id)

        #expect(model.errorMessage == nil)
        #expect(model.ratedCount(at: 0) == 1)
        #expect(model.ratedCount(at: 1) == 2)
        #expect(model.ratedSongCount == 1)
        #expect(model.sections.first?.tracks == [tracks[0], tracks[3]])
        #expect(model.sections.last?.tracks == [tracks[1], tracks[2], tracks[4]])
        #expect(model.rating(at: 0)?.tracks.map(\.score) == [.tierS, nil])
        #expect(model.rating(at: 0)?.startedAt == nil)
        #expect(model.rating(at: 1)?.startedAt != nil)
        #expect(model.score == nil)
        #expect(try await store.rating(for: first.id) == model.rating(at: 0))
        #expect(try await store.rating(for: second.id) == model.rating(at: 1))

        await model.select(0)
        await model.setTrackScore(.tierS, for: first.edition.tracks[0], albumID: first.id)
        #expect(model.rating(at: 0)?.startedAt == nil)
        #expect(try await store.rating(for: first.id)?.startedAt == nil)
    }

    @Test
    func rescoringAppendsBothOccurrencesAndClearingRestoresDiscOrderAcrossReopens() async throws {
        let tracks = second.edition.tracks
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        try await store.setAlbumScore(.tierD, albumID: first.id, at: earlier)
        await model.select(1)
        await model.setScore(.tierA)
        let started = try #require(model.rating(at: 1)?.startedAt)

        await model.setTrackScore(.tierB, for: tracks[3], albumID: second.id)
        await model.setTrackScore(.tierS, for: tracks[4], albumID: second.id)
        await model.setTrackScore(.tierS, for: tracks[1], albumID: second.id)
        #expect(model.sections[2].tracks == [tracks[0], tracks[3]])
        await model.setTrackScore(.tierS, for: tracks[0], albumID: second.id)
        let ordered = [tracks[4], tracks[1], tracks[0], tracks[3]]
        #expect(model.sections.map(\.tracks) == [ordered, [], [], [], [], [tracks[2]]])
        #expect(model.ratedCount == 4)
        #expect(model.ratedSongCount == 3)
        #expect(model.rating(at: 0)?.tracks.first?.score == .tierS)

        try await reopen()
        #expect(model.sections.first?.tracks == [first.edition.tracks[0]])
        await model.select(1)
        #expect(model.sections.first?.tracks == ordered)
        await model.setTrackScore(nil, for: tracks[3], albumID: second.id)
        let unrated = [tracks[0], tracks[2], tracks[3]]
        #expect(model.sections.map(\.tracks) == [[tracks[4], tracks[1]], [], [], [], [], unrated])
        #expect(model.ratedCount(at: 0) == 0)
        #expect(model.ratedCount(at: 1) == 2)
        #expect(model.ratedSongCount == 2)
        let cleared = try #require(model.rating(at: 1))
        #expect(cleared.score == .tierA)
        #expect(cleared.startedAt == started)
        try await reopen()
        #expect(model.sections.last?.tracks == first.edition.tracks)
        #expect(model.score == .tierD)
        #expect(model.rating(at: 0)?.startedAt == earlier)
        #expect(model.rating(at: 1) == cleared)
    }

    @Test
    func switchingDuringTrackSaveKeepsItsOriginAndRejectsLateActions() async throws {
        let shared = first.edition.tracks[0]
        await model.setTrackScore(.tierD, for: shared, albumID: first.id)
        await model.load()
        #expect(model.ratedSongCount == 0)
        await startSave { [model, first] in
            await model.setTrackScore(.tierC, for: shared, albumID: first.id)
        }
        await model.select(1)
        #expect(model.album == second)
        #expect(model.ratedCount == 2)
        let original = try #require(model.rating(at: 0))
        let linked = try #require(model.rating(at: 1))
        #expect(original.startedAt != nil)
        #expect(linked.startedAt == nil)
        #expect(linked.tracks.map(\.score) == [.tierC, .tierC, nil, nil, nil])

        await model.setTrackScore(nil, for: shared, albumID: first.id)
        let misplaced = StoredAlbum.Track(disc: 1, position: 2, recording: shared.recording)
        await model.setTrackScore(.tierA, for: misplaced, albumID: second.id)
        #expect(model.errorMessage == nil)
        #expect(model.rating(at: 0) == original)
        #expect(model.rating(at: 1) == linked)
        #expect(try await store.rating(for: first.id) == original)
        #expect(try await store.rating(for: second.id) == linked)
    }

    @Test(arguments: [false, true])
    func unrelatedQueuedSaveKeepsTrackFailureUntilRetry(scoringAlbum: Bool) async throws {
        await model.load()
        let tracks = first.edition.tracks
        try await queue.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_history AFTER INSERT ON grade_change WHEN NEW.new_grade = 'S'
            BEGIN SELECT RAISE(ABORT, 'internal detail'); END
            """)
        }
        await startSave { [model, first] in
            await model.setTrackScore(.tierS, for: tracks[0], albumID: first.id)
        }
        if scoringAlbum {
            await model.setScore(.tierA)
            #expect(model.score == .tierA)
        } else {
            await model.setTrackScore(.tierA, for: tracks[1], albumID: first.id)
            #expect(model.sections[1].tracks == [tracks[1]])
        }
        #expect(!model.isBusy)
        #expect(model.errorMessage == "Could not save the track score.")
        #expect(try await store.score(for: tracks[0].recording.id) == nil)
        #expect(try await store.rating(for: first.id) == model.rating(at: 0))

        try await queue.write { try $0.execute(sql: "DROP TRIGGER fail_history") }
        await model.setTrackScore(.tierS, for: tracks[0], albumID: first.id)
        #expect(model.errorMessage == nil)
        #expect(try await store.score(for: tracks[0].recording.id) == .tierS)
    }

    @Test
    func failedTrackSaveRollsBackBothAlbumsAndAllowsRetry() async throws {
        let shared = first.edition.tracks[0]
        try await store.setRecordingScore(.tierB, recordingID: shared.recording.id, at: .now)
        await model.load()
        let original = try #require(model.rating(at: 0))
        let linked = try #require(model.rating(at: 1))
        try await failHistoryInsert()
        await model.setTrackScore(nil, for: shared, albumID: first.id)
        #expect(model.errorMessage == "Could not save the track score.")
        #expect(!model.isBusy)
        #expect(model.rating(at: 0) == original)
        #expect(model.rating(at: 1) == linked)
        #expect(model.ratedSongCount == 1)
        #expect(try await store.rating(for: first.id) == original)
        #expect(try await store.rating(for: second.id) == linked)

        try await queue.write { try $0.execute(sql: "DROP TRIGGER fail_history") }
        await model.setTrackScore(nil, for: shared, albumID: first.id)
        #expect(model.errorMessage == nil)
        #expect(model.ratedSongCount == 0)
        #expect(model.rating(at: 0)?.startedAt != nil)
        #expect(model.rating(at: 1)?.startedAt == nil)
        #expect(try await store.rating(for: first.id) == model.rating(at: 0))
        #expect(try await store.rating(for: second.id) == model.rating(at: 1))
    }
}
