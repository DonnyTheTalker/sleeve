import Foundation
import GRDB
import Observation
@testable import sleeve
import Testing

@MainActor
final class AlbumTrackDropTests {
    private let package = URL.temporaryDirectory.appending(component: UUID().uuidString + ".library")
    private var queue: DatabaseQueue
    private var store: RatingStore { RatingStore(writer: queue) }
    private let first: StoredAlbum
    private let second: StoredAlbum
    private var model: AlbumWorkspaceModel

    init() async throws {
        let artist = StoredAlbum.Artist(id: UUID(), name: "Signal Room")
        func recording() -> StoredAlbum.Recording {
            .init(id: UUID(), title: "Pulse", durationSeconds: nil, credits: [])
        }
        let shared = recording()
        func album(_ title: String, _ tracks: [StoredAlbum.Track]) -> StoredAlbum {
            .init(id: UUID(), title: title, year: nil, credits: [artist],
                  edition: .init(id: UUID(), title: nil, tracks: tracks))
        }
        let opening = StoredAlbum.Track(disc: 1, position: 1, recording: shared)
        first = album("Green", [opening, .init(disc: 1, position: 2, recording: recording())])
        second = album("Blue", [opening, .init(disc: 1, position: 2, recording: recording()),
                                .init(disc: 1, position: 3, recording: recording()),
                                .init(disc: 2, position: 1, recording: shared),
                                .init(disc: 2, position: 2, recording: recording())])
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
        let destination = package.appending(component: "Failed.library")
        await #expect(throws: DatabaseError.self) {
            _ = try await Self.makeQueue(at: destination, albums: [first, first])
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test
    func failedCreatePreservesTheExistingPackage() async {
        await #expect(throws: POSIXError(.EEXIST)) {
            _ = try await Self.makeQueue(at: package, albums: [first])
        }
        #expect(FileManager.default.fileExists(atPath: package.path))
    }

    private func reopen() async throws {
        try queue.close()
        _ = try await LibraryPackage.open(at: package)
        queue = try DatabaseQueue(path: package.appending(component: "library.sqlite").path)
        model = AlbumWorkspaceModel(albums: [first, second], ratings: store)
    }

    @Test
    func reorderingMovesOneOccurrenceToEitherBoundaryWithoutGrading() async throws {
        let tracks = second.edition.tracks
        for track in tracks.prefix(3) {
            try await store.setRecordingGrade(.tierS, recordingID: track.recording.id, at: .now)
        }
        await model.select(1)
        let source = try #require(model.dropSource(for: tracks[0]))
        await model.drop(source, on: .after(.tierS, .init(disc: 1, position: 3)))
        #expect(model.sections.first?.tracks == [tracks[3], tracks[1], tracks[2], tracks[0]])
        try await reopen()
        await model.select(1)
        #expect(model.sections.first?.tracks == [tracks[3], tracks[1], tracks[2], tracks[0]])
        await model.drop(source, on: .before(.tierS, .init(disc: 2, position: 1)))
        #expect(model.sections.first?.tracks == [tracks[0], tracks[3], tracks[1], tracks[2]])
        #expect(model.rating(at: 1)?.startedAt == nil)
        #expect(try await changeCount() == 3)
    }

    private func changeCount() async throws -> Int {
        try await queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM grade_change") ?? 0 }
    }

    @Test
    func droppingOnATierAppendsAndClearingRestoresDiscOrder() async throws {
        let tracks = second.edition.tracks
        await model.select(1)
        try await move(tracks[4], to: .tier(.tierS))
        try await move(tracks[3], to: .tier(.tierC))
        try await move(tracks[0], to: .tier(.tierS))
        #expect(model.sections.first?.tracks == [tracks[4], tracks[0], tracks[3]])
        try await move(tracks[3], to: .tier(nil))
        #expect(model.sections.last?.tracks == Array(tracks.prefix(4)))
        #expect(model.ratedCount(at: 0) == 0)
        #expect(try await changeCount() == 4)
    }

    private func move(_ track: StoredAlbum.Track, to target: TrackDropTarget) async throws {
        let source = try #require(model.dropSource(for: track))
        await model.drop(source, on: target)
    }

    @Test
    func droppingBeforeARowInsertsBothOccurrencesAndRefreshesLinkedAlbums() async throws {
        let tracks = second.edition.tracks
        await model.select(1)
        await model.setTrackGrade(.tierS, for: tracks[1], albumID: second.id)
        let source = try #require(model.dropSource(for: tracks[3]))
        await model.drop(source, on: .before(.tierS, .init(disc: 1, position: 2)))
        let order = [tracks[0], tracks[3], tracks[1]]
        #expect(model.sections.first?.tracks == order)
        #expect(model.ratedCount(at: 0) == 1)
        #expect(model.rating(at: 0)?.startedAt == nil)
        #expect(model.ratedSongCount == 2)
        try await reopen()
        await model.select(1)
        #expect(model.sections.first?.tracks == order)
    }

    @Test
    func unloadedForeignStaleAndMisplacedSourcesCannotChangeGrades() async throws {
        let tracks = second.edition.tracks
        #expect(model.dropSource(for: tracks[0]) == nil)
        await model.load()
        let foreign = try #require(model.dropSource(for: tracks[0]))
        await model.select(1)
        let current = try #require(model.dropSource(for: tracks[0]))
        let misplaced = StoredAlbum.Track(disc: 1, position: 2, recording: tracks[0].recording)
        #expect(model.dropSource(for: misplaced) == nil)
        let stale = TrackDropSource(albumID: second.id, sessionID: UUID(), track: tracks[0], grade: nil)
        let invalid = TrackDropSource(albumID: second.id, sessionID: current.sessionID, track: misplaced, grade: nil)
        for source in [foreign, stale, invalid] {
            await model.drop(source, on: .tier(.tierS))
        }
        await model.drop(current, on: .after(.tierS, .init(disc: 9, position: 9)))
        #expect(model.rating(at: 1)?.startedAt == nil)
        #expect(try await changeCount() == 0)
        #expect(model.errorMessage == nil)
    }

    @Test(arguments: [Grade.tierS, .tierC, nil])
    func queuedDropRequiresValidSourceAndAnchorBeforeAndAfterSave(previous: Grade?) async throws {
        let tracks = second.edition.tracks
        await model.select(1)
        try await move(tracks[1], to: .tier(.tierS))
        let source = try #require(model.dropSource(for: tracks[0]))
        let moving = previous == nil ? tracks[0] : tracks[1]
        let target = TrackDropTarget.before(previous ?? .tierS, tracks[1].slot)
        await withCheckedContinuation { started in
            withObservationTracking {
                _ = model.isBusy
            } onChange: {
                started.resume()
            }
            Task { await model.setTrackGrade(.tierC, for: moving, albumID: second.id) }
        }
        #expect(model.isBusy)
        await model.drop(source, on: target)
        await model.select(1)
        #expect(model.sections[3].tracks == (previous == nil ? [tracks[0], tracks[3]] : [tracks[1]]))
        #expect(model.ratedCount == (previous == nil ? 3 : 1))
        #expect(try await changeCount() == 2)
        #expect(model.errorMessage == nil)
    }

    @Test
    func noOpsDoNotWriteAndFailedReorderSurvivesUnrelatedSaveUntilRetry() async throws {
        let tracks = second.edition.tracks
        await model.select(1)
        try await move(tracks[0], to: .tier(.tierS))
        try await queue.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_order AFTER DELETE ON rating_order
            BEGIN SELECT RAISE(ABORT, 'internal detail'); END
            """)
        }
        let before = try #require(model.rating(at: 1))
        try await move(tracks[2], to: .tier(nil))
        try await move(tracks[0], to: .tier(.tierS))
        try await move(tracks[0], to: .after(.tierS, tracks[0].slot))
        try await move(tracks[0], to: .before(.tierS, tracks[3].slot))
        #expect(model.errorMessage == nil)
        let destination = TrackDropTarget.after(.tierS, tracks[3].slot)
        try await move(tracks[0], to: destination)
        #expect(model.errorMessage == "Could not save the track order.")
        #expect(model.rating(at: 1) == before)
        #expect(try await store.rating(for: second.id) == before)
        #expect(try await changeCount() == 1)
        await model.setGrade(.tierA)
        #expect(model.errorMessage == "Could not save the track order.")
        try await queue.write { try $0.execute(sql: "DROP TRIGGER fail_order") }
        try await move(tracks[0], to: destination)
        #expect(model.sections.first?.tracks == [tracks[3], tracks[0]])
        #expect(model.errorMessage == nil)
        #expect(model.grade == .tierA)
        #expect(try await changeCount() == 2)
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
    func failedAnchoredGradeRollsBackOrderAndSharedGradesBeforeRetry() async throws {
        let tracks = second.edition.tracks
        await model.select(1)
        try await move(tracks[1], to: .tier(.tierS))
        try await move(tracks[2], to: .tier(.tierS))
        let target = TrackDropTarget.after(.tierS, tracks[1].slot)
        let original = model.rating(at: 1)
        let linked = model.rating(at: 0)
        try await failHistoryInsert()
        try await move(tracks[3], to: target)
        #expect(model.errorMessage == "Could not save the track grade.")
        #expect(model.rating(at: 1) == original)
        #expect(model.rating(at: 0) == linked)
        #expect(try await store.rating(for: second.id) == original)
        #expect(try await store.rating(for: first.id) == linked)
        #expect(try await changeCount() == 2)
        try await queue.write { try $0.execute(sql: "DROP TRIGGER fail_history") }
        try await move(tracks[3], to: target)
        #expect(model.sections.first?.tracks == [tracks[1], tracks[0], tracks[3], tracks[2]])
        #expect(model.errorMessage == nil)
        #expect(try await changeCount() == 3)
    }
}

extension AlbumTrackDropTests {
    @Test
    static func insertionHighlightStopsAtTheListEdges() {
        func highlight(_ top: CGFloat) -> CGRect {
            let row = CGRect(x: 0, y: top, width: 300, height: 54)
            return TrackDropOverlay.highlightFrame(row, listHeight: 98)
        }

        #expect(highlight(54) == CGRect(x: 0, y: 54, width: 300, height: 44))
        #expect(highlight(-10) == CGRect(x: 0, y: 0, width: 300, height: 44))
        #expect(highlight(32) == CGRect(x: 0, y: 32, width: 300, height: 54))
    }

    @Test
    static func barGuardBlocksDriftButAllowsDeliberateSameCellDrops() {
        let cell = CGRect(x: 0, y: 98, width: 120, height: 40)
        let edge = TrackDrag.BarGuard(start: CGPoint(x: 119, y: 108), cell: cell)
        #expect(edge.blocks(CGPoint(x: 127, y: 108)))
        #expect(!edge.blocks(CGPoint(x: 131, y: 108)))

        let bar = TrackDrag.BarGuard(start: CGPoint(x: 12, y: 96), cell: cell)
        #expect(bar.blocks(CGPoint(x: 12, y: 104)))
        #expect(bar.blocks(CGPoint(x: 12, y: 115.5)))
        #expect(!bar.blocks(CGPoint(x: 12, y: 116)))
        #expect(!bar.blocks(CGPoint(x: 60, y: 131)))
    }

    @Test
    static func dragPreviewClearsWrappedRowAndDropBar() {
        func origin(_ top: CGFloat, height: CGFloat = 54) -> CGFloat? {
            let row = CGRect(x: 0, y: top, width: 300, height: height)
            return TrackDropOverlay.previewY(target: row, pointerY: row.midY, listHeight: 98)
        }

        #expect(origin(32) == 0)
        #expect(origin(28) == 0)
        #expect(origin(27.5) == nil)
        #expect(origin(16.5) == nil)
        #expect(origin(16) == 70)
        #expect(origin(14) == 68)
        #expect(origin(0) == 60)
        #expect(origin(32, height: 32) == 68)
        #expect(origin(40) == 4)
        #expect(TrackDropOverlay.previewY(target: nil, pointerY: 120, listHeight: 98) == 62)
    }

    @Test(arguments: [false, true])
    func savingGradeRefreshesExternalSharedGradeOnBothAlbums(gradingAlbum: Bool) async throws {
        let tracks = first.edition.tracks
        await model.load()
        try await store.setRecordingGrade(.tierB, recordingID: tracks[0].recording.id, at: .now)
        if gradingAlbum {
            await model.setGrade(.tierA)
        } else {
            await model.setTrackGrade(.tierS, for: tracks[1], albumID: first.id)
        }
        #expect(model.errorMessage == nil)
        #expect(model.ratedCount == (gradingAlbum ? 1 : 2))
        #expect(model.ratedCount(at: 1) == 2)
        #expect(model.ratedSongCount == (gradingAlbum ? 1 : 2))
        #expect(model.rating(at: 1)?.startedAt == nil)
        #expect(try await store.rating(for: first.id) == model.rating(at: 0))
        #expect(try await store.rating(for: second.id) == model.rating(at: 1))
    }

    @Test
    func savingOrderRefreshesExternalGradeOnOtherAlbum() async throws {
        let tracks = second.edition.tracks
        try await store.setRecordingGrade(.tierS, recordingID: tracks[0].recording.id, at: .now)
        await model.select(1)
        try await store.setRecordingGrade(.tierB, recordingID: first.edition.tracks[1].recording.id, at: .now)
        try await move(tracks[0], to: .after(.tierS, tracks[3].slot))
        #expect(model.sections.first?.tracks == [tracks[3], tracks[0]])
        #expect(model.ratedSongCount == 2)
        #expect(model.ratedCount(at: 0) == 2)
        #expect(try await store.rating(for: first.id) == model.rating(at: 0))
    }

    @Test
    func staleDropRefreshesSharedGradesWithoutJournalingOrClearingAnUnrelatedFailure() async throws {
        let tracks = second.edition.tracks
        await model.select(1)
        try await failHistoryInsert()
        await model.setGrade(.tierA)
        try await queue.write { try $0.execute(sql: "DROP TRIGGER fail_history") }
        let source = try #require(model.dropSource(for: tracks[3]))
        try await store.setRecordingGrade(.tierB, recordingID: source.track.recording.id, at: .now)
        let updated = try await store.rating(for: second.id)

        await model.drop(source, on: .tier(.tierS))
        #expect(try await store.rating(for: second.id) == updated)
        #expect(model.rating(at: 1) == updated)
        #expect(model.rating(at: 0)?.tracks.first?.grade == .tierB)
        #expect(model.ratedCount(at: 0) == 1)
        #expect(model.ratedCount == 2)
        #expect(try await changeCount() == 1)
        #expect(model.errorMessage == "Could not save the album grade.")

        try await move(tracks[3], to: .tier(.tierS))
        #expect(model.sections.first?.tracks == [tracks[0], tracks[3]])
        #expect(model.rating(at: 0)?.tracks.first?.grade == .tierS)
        #expect(try await changeCount() == 2)
        #expect(model.errorMessage == "Could not save the album grade.")
    }

    @Test
    func replacedSessionRejectsDropEvenWithIdenticalTracks() async throws {
        await model.load()
        let source = try #require(model.dropSource(for: first.edition.tracks[0]))
        let replacement = UUID()
        try await queue.write { database in
            try database.execute(sql: "UPDATE rating_session SET id = ? WHERE id = ?",
                                 arguments: [replacement, source.sessionID])
        }

        await model.drop(source, on: .tier(.tierS))
        #expect(model.rating(at: 0)?.sessionID == replacement)
        #expect(model.ratedSongCount == 0)
        #expect(try await changeCount() == 0)
        #expect(model.errorMessage == nil)
    }

    @Test(arguments: [false, true])
    func changedStoreOrderRejectsStaleInsertionAndReorderUntilRetry(sameTier: Bool) async throws {
        let tracks = second.edition.tracks
        await model.select(1)
        try await move(tracks[0], to: .tier(.tierS))
        if sameTier { try await move(tracks[1], to: .tier(.tierS)) }
        let source = try #require(model.dropSource(for: tracks[1]))
        let target = TrackDropTarget.before(.tierS, tracks[0].slot)
        var reordered = [tracks[3], tracks[0]]
        if sameTier { reordered.append(tracks[1]) }
        try await store.setOrder(reordered.map(\.slot), for: .tierS, albumID: second.id)
        let updated = try await store.rating(for: second.id)

        await model.drop(source, on: target)
        #expect(try await store.rating(for: second.id) == updated)
        #expect(model.sections.first?.tracks == reordered)
        #expect(try await changeCount() == (sameTier ? 2 : 1))
        #expect(model.errorMessage == nil)

        try await move(tracks[1], to: target)
        #expect(model.sections.first?.tracks == [tracks[3], tracks[1], tracks[0]])
        #expect(try await changeCount() == 2)
        #expect(model.errorMessage == nil)
    }
}
