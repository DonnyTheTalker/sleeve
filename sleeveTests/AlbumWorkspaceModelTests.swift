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
            try await store.setRecordingGrade(.tierB, recordingID: track.recording.id, at: .now)
        }
        try await store.setOrder([.init(disc: 2, position: 1), .init(disc: 1, position: 2),
                                  .init(disc: 1, position: 1)], for: .tierB, albumID: second.id)
        let before = try await store.rating(for: second.id)

        await model.load()
        #expect(model.selectedIndex == 0)
        #expect(model.album == first)
        #expect(model.grade == nil)
        #expect(model.ratedSongCount == 2)
        #expect(model.ratedCount(at: 0) == 1)
        #expect(model.ratedCount(at: 1) == 3)
        #expect(model.ratedCount == 1)
        #expect(model.rating(at: 1) == before)
        await model.select(1)
        #expect(model.album == second)
        #expect(model.grade == nil)
        #expect(model.ratedCount == 3)
        #expect(model.sections.map(\.grade) == [.tierS, .tierA, .tierB, .tierC, .tierD, nil])
        let manual = [tracks[3], tracks[1], tracks[0]]
        #expect(model.sections.map(\.tracks) == [[], [], manual, [], [], [tracks[2], tracks[4]]])
        #expect(try await store.rating(for: second.id) == before)

        await model.setGrade(.tierA)
        #expect(model.ratedSongCount == 2)
        #expect(model.rating(at: 1)?.tracks == before?.tracks)
        #expect(try await store.rating(for: second.id)?.tracks == before?.tracks)
        try await store.setRecordingGrade(nil, recordingID: tracks[0].recording.id, at: .now)
        await model.load()
        #expect(model.grade == .tierA)
        #expect(model.ratedSongCount == 1)
        #expect(model.ratedCount(at: 0) == 0)
        #expect(model.ratedCount(at: 1) == 1)
        #expect(model.ratedCount == 1)
        #expect(model.sections.last?.tracks == [tracks[0], tracks[2], tracks[3], tracks[4]])
        #expect(model.rating(at: 0)?.tracks.allSatisfy { $0.grade == nil } == true)
    }

    @Test
    func setChangeAndClearSurviveReopenWithoutGradingAnyTracks() async throws {
        await model.load()
        let other = try await store.rating(for: second.id)
        #expect(model.grade == nil)
        #expect(model.sections.last?.tracks == first.edition.tracks)
        for grade in [Grade.tierA, .tierD, nil] {
            await model.setGrade(grade)
            let saved = try #require(try await store.rating(for: first.id))
            #expect(saved.grade == grade)
            #expect(saved.startedAt != nil)
            #expect(model.grade == grade)
            #expect(model.rating(at: 0) == saved)
            #expect(model.ratedCount == 0)
            #expect(model.sections.last?.tracks == first.edition.tracks)
            #expect(model.errorMessage == nil)
            await model.select(1)
            #expect(model.grade == nil)
            #expect(model.rating(at: 1) == other)
            await model.select(0)
            #expect(model.grade == grade)

            try await reopen()
            #expect(model.rating(at: 0) == saved)
            #expect(model.grade == grade)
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
        await startSave { [model] in await model.setGrade(.tierS) }
        await model.select(1)
        await model.setGrade(.tierC)
        #expect(model.selectedIndex == 1)
        #expect(model.grade == .tierC)
        #expect(model.rating(at: 0)?.grade == .tierS)
        #expect(try await store.rating(for: first.id)?.grade == .tierS)
        #expect(try await store.rating(for: second.id)?.grade == .tierC)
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
    func failedSaveKeepsConfirmedGradeAndAllowsRetry() async throws {
        await model.load()
        await model.setGrade(.tierB)
        let before = try #require(model.rating(at: 0))
        try await failHistoryInsert()
        await model.setGrade(nil)
        let message = try #require(model.errorMessage)
        #expect(!message.contains("internal detail"))
        #expect(!model.isBusy)
        #expect(model.rating(at: 0) == before)
        #expect(try await store.rating(for: first.id) == before)

        try await queue.write { try $0.execute(sql: "DROP TRIGGER fail_history") }
        await model.setGrade(nil)
        #expect(model.errorMessage == nil)
        #expect(model.grade == nil)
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
        try await store.setRecordingGrade(.tierB, recordingID: first.edition.tracks[1].recording.id, at: .now)
        await model.load()
        #expect(model.ratedSongCount == 1)
        await model.setGrade(.tierA)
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
        await model.setGrade(.tierC)
        #expect(try await store.rating(for: first.id)?.grade == .tierA)

        try await replaceRecording(with: edition.tracks[0])
        await model.load()
        #expect(model.errorMessage == nil)
        #expect(model.ratedSongCount == 1)
        #expect(model.grade == .tierA)
        await model.select(1)
        #expect(model.sections.last?.tracks == edition.tracks)
    }
}

extension AlbumWorkspaceModelTests {
    @Test
    func gradingEitherOccurrenceUpdatesBothAlbumsButStartsOnlyTheSelectedSession() async throws {
        let tracks = second.edition.tracks
        await model.select(1)
        await model.setTrackGrade(.tierS, for: tracks[3], albumID: second.id)

        #expect(model.errorMessage == nil)
        #expect(model.ratedCount(at: 0) == 1)
        #expect(model.ratedCount(at: 1) == 2)
        #expect(model.ratedSongCount == 1)
        #expect(model.sections.first?.tracks == [tracks[0], tracks[3]])
        #expect(model.sections.last?.tracks == [tracks[1], tracks[2], tracks[4]])
        #expect(model.rating(at: 0)?.tracks.map(\.grade) == [.tierS, nil])
        #expect(model.rating(at: 0)?.startedAt == nil)
        #expect(model.rating(at: 1)?.startedAt != nil)
        #expect(model.grade == nil)
        #expect(try await store.rating(for: first.id) == model.rating(at: 0))
        #expect(try await store.rating(for: second.id) == model.rating(at: 1))

        await model.select(0)
        await model.setTrackGrade(.tierS, for: first.edition.tracks[0], albumID: first.id)
        #expect(model.rating(at: 0)?.startedAt == nil)
        #expect(try await store.rating(for: first.id)?.startedAt == nil)
    }

    @Test
    func regradingAppendsBothOccurrencesAndClearingRestoresDiscOrderAcrossReopens() async throws {
        let tracks = second.edition.tracks
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        try await store.setAlbumGrade(.tierD, albumID: first.id, at: earlier)
        await model.select(1)
        await model.setGrade(.tierA)
        let started = try #require(model.rating(at: 1)?.startedAt)

        await model.setTrackGrade(.tierB, for: tracks[3], albumID: second.id)
        await model.setTrackGrade(.tierS, for: tracks[4], albumID: second.id)
        await model.setTrackGrade(.tierS, for: tracks[1], albumID: second.id)
        #expect(model.sections[2].tracks == [tracks[0], tracks[3]])
        await model.setTrackGrade(.tierS, for: tracks[0], albumID: second.id)
        let ordered = [tracks[4], tracks[1], tracks[0], tracks[3]]
        #expect(model.sections.map(\.tracks) == [ordered, [], [], [], [], [tracks[2]]])
        #expect(model.ratedCount == 4)
        #expect(model.ratedSongCount == 3)
        #expect(model.rating(at: 0)?.tracks.first?.grade == .tierS)

        try await reopen()
        #expect(model.sections.first?.tracks == [first.edition.tracks[0]])
        await model.select(1)
        #expect(model.sections.first?.tracks == ordered)
        await model.setTrackGrade(nil, for: tracks[3], albumID: second.id)
        let unrated = [tracks[0], tracks[2], tracks[3]]
        #expect(model.sections.map(\.tracks) == [[tracks[4], tracks[1]], [], [], [], [], unrated])
        #expect(model.ratedCount(at: 0) == 0)
        #expect(model.ratedCount(at: 1) == 2)
        #expect(model.ratedSongCount == 2)
        let cleared = try #require(model.rating(at: 1))
        #expect(cleared.grade == .tierA)
        #expect(cleared.startedAt == started)
        try await reopen()
        #expect(model.sections.last?.tracks == first.edition.tracks)
        #expect(model.grade == .tierD)
        #expect(model.rating(at: 0)?.startedAt == earlier)
        #expect(model.rating(at: 1) == cleared)
    }

    @Test
    func switchingDuringTrackSaveKeepsItsOriginAndRejectsLateActions() async throws {
        let shared = first.edition.tracks[0]
        await model.setTrackGrade(.tierD, for: shared, albumID: first.id)
        await model.load()
        #expect(model.ratedSongCount == 0)
        await startSave { [model, first] in
            await model.setTrackGrade(.tierC, for: shared, albumID: first.id)
        }
        await model.select(1)
        #expect(model.album == second)
        #expect(model.ratedCount == 2)
        let original = try #require(model.rating(at: 0))
        let linked = try #require(model.rating(at: 1))
        #expect(original.startedAt != nil)
        #expect(linked.startedAt == nil)
        #expect(linked.tracks.map(\.grade) == [.tierC, .tierC, nil, nil, nil])

        await model.setTrackGrade(nil, for: shared, albumID: first.id)
        let misplaced = StoredAlbum.Track(disc: 1, position: 2, recording: shared.recording)
        await model.setTrackGrade(.tierA, for: misplaced, albumID: second.id)
        #expect(model.errorMessage == nil)
        #expect(model.rating(at: 0) == original)
        #expect(model.rating(at: 1) == linked)
        #expect(try await store.rating(for: first.id) == original)
        #expect(try await store.rating(for: second.id) == linked)
    }

    @Test(arguments: [false, true])
    func unrelatedQueuedSaveKeepsTrackFailureUntilRetry(gradingAlbum: Bool) async throws {
        await model.load()
        let tracks = first.edition.tracks
        try await queue.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_history AFTER INSERT ON grade_change WHEN NEW.new_grade = 'S'
            BEGIN SELECT RAISE(ABORT, 'internal detail'); END
            """)
        }
        await startSave { [model, first] in
            await model.setTrackGrade(.tierS, for: tracks[0], albumID: first.id)
        }
        if gradingAlbum {
            await model.setGrade(.tierA)
            #expect(model.grade == .tierA)
        } else {
            await model.setTrackGrade(.tierA, for: tracks[1], albumID: first.id)
            #expect(model.sections[1].tracks == [tracks[1]])
        }
        #expect(!model.isBusy)
        #expect(model.errorMessage == "Could not save the track grade.")
        #expect(try await store.grade(for: tracks[0].recording.id) == nil)
        #expect(try await store.rating(for: first.id) == model.rating(at: 0))

        try await queue.write { try $0.execute(sql: "DROP TRIGGER fail_history") }
        await model.setTrackGrade(.tierS, for: tracks[0], albumID: first.id)
        #expect(model.errorMessage == nil)
        #expect(try await store.grade(for: tracks[0].recording.id) == .tierS)
    }

    @Test
    func failedTrackSaveRollsBackBothAlbumsAndAllowsRetry() async throws {
        let shared = first.edition.tracks[0]
        try await store.setRecordingGrade(.tierB, recordingID: shared.recording.id, at: .now)
        await model.load()
        let original = try #require(model.rating(at: 0))
        let linked = try #require(model.rating(at: 1))
        try await failHistoryInsert()
        await model.setTrackGrade(nil, for: shared, albumID: first.id)
        #expect(model.errorMessage == "Could not save the track grade.")
        #expect(!model.isBusy)
        #expect(model.rating(at: 0) == original)
        #expect(model.rating(at: 1) == linked)
        #expect(model.ratedSongCount == 1)
        #expect(try await store.rating(for: first.id) == original)
        #expect(try await store.rating(for: second.id) == linked)

        try await queue.write { try $0.execute(sql: "DROP TRIGGER fail_history") }
        await model.setTrackGrade(nil, for: shared, albumID: first.id)
        #expect(model.errorMessage == nil)
        #expect(model.ratedSongCount == 0)
        #expect(model.rating(at: 0)?.startedAt != nil)
        #expect(model.rating(at: 1)?.startedAt == nil)
        #expect(try await store.rating(for: first.id) == model.rating(at: 0))
        #expect(try await store.rating(for: second.id) == model.rating(at: 1))
    }
}
