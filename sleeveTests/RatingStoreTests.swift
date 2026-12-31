import Foundation
import GRDB
@testable import sleeve
import Testing

final class RatingStoreTests {
    private let package: URL
    private var queue: DatabaseQueue
    private var store: RatingStore { RatingStore(writer: queue) }
    private let artist = StoredAlbum.Artist(id: UUID(), name: "Circuit")
    private let start = Date(timeIntervalSince1970: 1_700_000_000.25)
    private var later: Date { start.addingTimeInterval(86400) }
    private let opening: StoredAlbum.Track
    private let alternate: StoredAlbum.Track
    private let reprise: StoredAlbum.Track
    private let closing: StoredAlbum.Track
    private var sharedID: UUID { opening.recording.id }

    init() async throws {
        let shared = Self.recording()
        opening = StoredAlbum.Track(disc: 1, position: 1, recording: shared)
        alternate = StoredAlbum.Track(disc: 1, position: 7, recording: Self.recording())
        reprise = StoredAlbum.Track(disc: 2, position: 1, recording: shared)
        closing = StoredAlbum.Track(disc: 2, position: 2, recording: Self.recording())
        package = URL.temporaryDirectory.appending(component: UUID().uuidString + ".library")
        try await LibraryPackage.create(at: package)
        queue = try DatabaseQueue(path: package.appending(component: "library.sqlite").path)
    }

    deinit {
        try? queue.close()
        try? FileManager.default.removeItem(at: package)
    }

    @Test
    func newAlbumHasUndatedUngradedOccurrencesInDiscOrder() async throws {
        let albumID = try await save([reprise, alternate, opening])

        let initial = try await rating(albumID)
        #expect(initial.startedAt == nil)
        #expect(initial.grade == nil)
        #expect(initial.tracks == [opening.graded(nil), alternate.graded(nil), reprise.graded(nil)])
    }

    @Test
    func albumGradeIsIndependentAndClearingKeepsTheOriginalSession() async throws {
        let albumID = try await save([opening])
        let initial = try await rating(albumID)
        try await store.setAlbumGrade(nil, albumID: albumID, at: start)
        try await store.setRecordingGrade(nil, recordingID: sharedID, albumID: albumID, at: start)
        #expect(try await rating(albumID) == initial)

        try await store.setAlbumGrade(.tierA, albumID: albumID, at: later)
        try await reopen()
        let graded = try await rating(albumID)
        #expect(graded.sessionID == initial.sessionID)
        #expect(graded.startedAt == later)
        #expect(graded.grade == .tierA)
        #expect(graded.tracks == initial.tracks)

        let next = later.addingTimeInterval(86400)
        try await store.setAlbumGrade(.tierA, albumID: albumID, at: next)
        try await store.setRecordingGrade(.tierB, recordingID: sharedID, albumID: albumID, at: next)
        #expect(try await rating(albumID).grade == .tierA)
        let clear = next.addingTimeInterval(1)
        try await store.setAlbumGrade(nil, albumID: albumID, at: clear)
        try await reopen()
        let cleared = try await rating(albumID)
        #expect(cleared.sessionID == initial.sessionID)
        #expect(cleared.startedAt == later)
        #expect(cleared.grade == nil)
        #expect(cleared.tracks == [opening.graded(.tierB)])

        let session = initial.sessionID
        let album = Change(session: session, recording: nil, old: nil, new: "A", time: later)
        let track = Change(session: session, recording: sharedID, old: nil, new: "B", time: next)
        let removed = Change(session: session, recording: nil, old: "A", new: nil, time: clear)
        #expect(try await changes() == [album, track, removed])
    }

    @Test
    func sharedChangesOnlyDateTheInitiatingAlbum() async throws {
        let original = try await save([reprise, alternate, opening])
        let linked = try await save([alternate, opening])
        let first = try await rating(original)
        let second = try await rating(linked)
        #expect(first.sessionID != second.sessionID)

        try await store.setRecordingGrade(.tierB, recordingID: sharedID, albumID: original, at: start)
        let graded = try await rating(original)
        #expect(graded.startedAt == start)
        #expect(graded.grade == nil)
        #expect(graded.tracks == [opening.graded(.tierB), reprise.graded(.tierB), alternate.graded(nil)])
        #expect(try await store.grade(for: alternate.recording.id) == nil)
        #expect(try await rating(linked).tracks == [opening.graded(.tierB), alternate.graded(nil)])
        #expect(try await rating(linked).startedAt == nil)

        try await store.setRecordingGrade(.tierA, recordingID: sharedID, at: later)
        #expect(try await store.grade(for: sharedID) == .tierA)
        let updated = [opening.graded(.tierA), reprise.graded(.tierA), alternate.graded(nil)]
        #expect(try await rating(original).tracks == updated)
        #expect(try await rating(linked).tracks == [opening.graded(.tierA), alternate.graded(nil)])
        let clear = later.addingTimeInterval(1)
        try await store.setRecordingGrade(nil, recordingID: sharedID, at: clear)
        #expect(try await store.grade(for: sharedID) == nil)
        #expect(try await rating(linked) == second)
        let cleared = try await rating(original)
        #expect(cleared.startedAt == start)
        #expect(cleared.tracks == first.tracks)

        let local = Change(session: first.sessionID, recording: sharedID, old: nil, new: "B", time: start)
        let global = Change(session: nil, recording: sharedID, old: "B", new: "A", time: later)
        let removed = Change(session: nil, recording: sharedID, old: "A", new: nil, time: clear)
        #expect(try await changes() == [local, global, removed])
    }

    @Test
    func inheritedGradesStayUndatedUntilClearedOnTheAlbum() async throws {
        let recordings = [alternate.recording, opening.recording]
        try await queue.write { database in
            for recording in recordings {
                try database.execute(sql: "INSERT INTO recording (id, title) VALUES (?, ?)",
                                     arguments: [recording.id, recording.title])
            }
        }
        try await store.setRecordingGrade(.tierS, recordingID: alternate.recording.id, at: start)
        try await store.setRecordingGrade(.tierS, recordingID: sharedID, at: later)
        let first = Change(session: nil, recording: alternate.recording.id, old: nil, new: "S", time: start)
        let second = Change(session: nil, recording: sharedID, old: nil, new: "S", time: later)
        let albumID = try await save([reprise, alternate, opening])
        try await reopen()
        let inherited = try await rating(albumID)
        #expect(inherited.startedAt == nil)
        #expect(inherited.grade == nil)
        #expect(inherited.tracks == [opening.graded(.tierS), alternate.graded(.tierS), reprise.graded(.tierS)])

        try await store.setOrder([reprise.slot, alternate.slot, opening.slot], for: .tierS, albumID: albumID)
        try await store.setRecordingGrade(.tierS, recordingID: sharedID, albumID: albumID, at: later)
        try await reopen()
        let reordered = try await rating(albumID)
        #expect(reordered.tracks == [reprise.graded(.tierS), alternate.graded(.tierS), opening.graded(.tierS)])
        #expect(reordered.startedAt == nil)
        #expect(try await changes() == [first, second])

        let clear = later.addingTimeInterval(1)
        try await store.setRecordingGrade(nil, recordingID: sharedID, albumID: albumID, at: clear)
        let cleared = try await rating(albumID)
        #expect(cleared.startedAt == clear)
        #expect(cleared.tracks == [alternate.graded(.tierS), opening.graded(nil), reprise.graded(nil)])
        let removed = Change(session: inherited.sessionID, recording: sharedID, old: "S", new: nil, time: clear)
        #expect(try await changes() == [first, second, removed])
    }

    @Test
    func insertingIntoOneTierPreservesLinkedAlbumOrder() async throws {
        let top = StoredAlbum.Track(disc: 1, position: 2, recording: Self.recording())
        let original = try await save([opening, top, alternate, reprise, closing])
        let linked = try await save([opening, alternate, closing])
        try await store.setRecordingGrade(.tierS, recordingID: top.recording.id, at: start)
        try await store.setRecordingGrade(.tierA, recordingID: alternate.recording.id, at: start)
        try await store.setRecordingGrade(.tierA, recordingID: closing.recording.id, at: start)
        try await store.setRecordingGrade(.tierD, recordingID: sharedID, at: start)
        try await store.setOrder([closing.slot, alternate.slot], for: .tierA, albumID: linked)

        try await store.setRecordingGrade(
            .tierA, recordingID: sharedID, albumID: original, insertionIndex: 1, at: later
        )
        let inserted = [alternate, opening, reprise, closing].map { $0.graded(.tierA) }
        let remaining = [closing.graded(.tierA), alternate.graded(.tierA)]
        let appended = remaining + [opening.graded(.tierA)]
        #expect(try await rating(original).tracks == [top.graded(.tierS)] + inserted)
        #expect(try await rating(linked).tracks == appended)
        #expect(try await rating(linked).startedAt == nil)
        #expect(try await changes().count == 5)

        let order = [reprise.slot, closing.slot, opening.slot, alternate.slot]
        try await store.setOrder(order, for: .tierA, albumID: original)
        #expect(try await rating(linked).tracks == appended)
        try await store.setRecordingGrade(.tierC, recordingID: sharedID, at: later)
        let moved = [top.graded(.tierS)] + remaining + [opening.graded(.tierC), reprise.graded(.tierC)]
        #expect(try await rating(original).tracks == moved)
        try await store.setRecordingGrade(.tierA, recordingID: sharedID, at: later)
        try await reopen()
        #expect(try await rating(original).tracks == [top.graded(.tierS)] + appended + [reprise.graded(.tierA)])
        #expect(try await rating(linked).tracks == appended)
        #expect(try await changes().count == 7)
    }

    @Test(arguments: [(true, 0), (false, 0), (false, 1)])
    func insertingAtTierBoundariesPersistsBothOccurrences(empty: Bool, index: Int) async throws {
        var tier = empty ? [] : [alternate]
        let original = try await save([reprise, closing, opening] + tier)
        let linked = try await save([opening, alternate])
        try await store.setRecordingGrade(.tierA, recordingID: alternate.recording.id, at: start)
        try await store.setRecordingGrade(.tierC, recordingID: closing.recording.id, at: start)
        try await store.setRecordingGrade(.tierD, recordingID: sharedID, at: start)
        let session = try await rating(original).sessionID
        let history = try await changes()

        try await store.setRecordingGrade(
            .tierA, recordingID: sharedID, albumID: original, insertionIndex: index, at: later
        )
        try await reopen()
        tier.insert(contentsOf: [opening, reprise], at: index)
        let expected = tier.map { $0.graded(.tierA) } + [closing.graded(.tierC)]
        #expect(try await rating(original).tracks == expected)
        #expect(try await rating(linked).tracks == [alternate.graded(.tierA), opening.graded(.tierA)])
        let move = Change(session: session, recording: sharedID, old: "D", new: "A", time: later)
        #expect(try await changes() == history + [move])
    }

    @Test
    func gradesSortInTierOrderWithUngradedLast() async throws {
        let tracks = (1 ... 6).map { StoredAlbum.Track(disc: 1, position: $0, recording: Self.recording()) }
        let albumID = try await save(tracks)
        for (track, grade) in zip(tracks.dropFirst(), [Grade.tierD, .tierC, .tierB, .tierA, .tierS]) {
            try await store.setRecordingGrade(grade, recordingID: track.recording.id, at: start)
        }
        let grades = try await rating(albumID).tracks.map(\.grade)
        #expect(grades == [.tierS, .tierA, .tierB, .tierC, .tierD, nil])
    }
}

extension RatingStoreTests {
    @Test
    func unknownTargetsAndUnrelatedAlbumsAreRejectedEvenForNoOps() async throws {
        let albumID = try await save([opening])
        let otherID = try await save([alternate])
        let before = try await rating(albumID)
        let other = try await rating(otherID)
        let missing = UUID()
        #expect(try await store.rating(for: missing) == nil)
        await #expect(throws: (any Error).self) {
            try await store.setAlbumGrade(nil, albumID: missing, at: start)
        }
        await #expect(throws: (any Error).self) {
            try await store.setRecordingGrade(nil, recordingID: missing, at: start)
        }
        await #expect(throws: (any Error).self) {
            try await store.setOrder([], for: .tierA, albumID: missing)
        }
        for grade in [nil, Grade.tierB] {
            await #expect(throws: (any Error).self) {
                try await store.setRecordingGrade(grade, recordingID: sharedID, albumID: otherID, at: start)
            }
        }
        #expect(try await rating(albumID) == before)
        #expect(try await rating(otherID) == other)
        #expect(try await changes().isEmpty)
    }

    @Test
    func invalidInsertionsAndPermutationsLeaveBothTiersIntact() async throws {
        let albumID = try await save([opening, alternate, reprise])
        try await store.setRecordingGrade(.tierS, recordingID: sharedID, at: start)
        try await store.setRecordingGrade(.tierB, recordingID: alternate.recording.id, at: start)
        let before = try await rating(albumID)
        let history = try await changes()
        for index in [-1, 2] {
            await #expect(throws: (any Error).self) {
                try await store.setRecordingGrade(
                    .tierB, recordingID: sharedID, albumID: albumID, insertionIndex: index, at: later
                )
            }
        }
        await #expect(throws: (any Error).self) {
            try await store.setRecordingGrade(.tierB, recordingID: sharedID, insertionIndex: 0, at: later)
        }
        for grade in [nil, Grade.tierS] {
            await #expect(throws: (any Error).self) {
                try await store.setRecordingGrade(
                    grade, recordingID: sharedID, albumID: albumID, insertionIndex: 0, at: later
                )
            }
        }
        let invalid = [[opening.slot], [opening.slot, opening.slot],
                       [reprise.slot, alternate.slot], [reprise.slot, closing.slot]]
        for order in invalid {
            await #expect(throws: (any Error).self) {
                try await store.setOrder(order, for: .tierS, albumID: albumID)
            }
        }
        #expect(try await rating(albumID) == before)
        #expect(try await changes() == history)
    }

    @Test(arguments: [true, false])
    func failedHistoryInsertRollsBackGradesOrdersAndSession(gradingAlbum: Bool) async throws {
        let original = try await save([opening, alternate, reprise])
        let linked = try await save([opening, alternate])
        try await store.setRecordingGrade(.tierB, recordingID: sharedID, at: start)
        try await store.setRecordingGrade(.tierB, recordingID: alternate.recording.id, at: start)
        try await store.setOrder([reprise.slot, alternate.slot, opening.slot], for: .tierB, albumID: original)
        let first = try await rating(original)
        let second = try await rating(linked)
        let history = try await changes()
        try #require(first.grade == nil && first.startedAt == nil)

        try await queue.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_history AFTER INSERT ON grade_change
            BEGIN
                SELECT RAISE(ABORT, 'history write failed');
            END
            """)
        }
        let failure = await #expect(throws: DatabaseError.self) {
            if gradingAlbum {
                try await store.setAlbumGrade(.tierA, albumID: original, at: later)
            } else {
                try await store.setRecordingGrade(.tierA, recordingID: sharedID, albumID: original, at: later)
            }
        }
        #expect(failure?.message == "history write failed")
        try await reopen()
        #expect(try await store.grade(for: sharedID) == .tierB)
        #expect(try await rating(original) == first)
        #expect(try await rating(linked) == second)
        #expect(try await changes() == history)
    }
}

private extension RatingStoreTests {
    static func recording() -> StoredAlbum.Recording {
        StoredAlbum.Recording(id: UUID(), title: "Drift", durationSeconds: nil, credits: [])
    }

    func reopen() async throws {
        try queue.close()
        _ = try await LibraryPackage.open(at: package)
        queue = try DatabaseQueue(path: package.appending(component: "library.sqlite").path)
    }

    func rating(_ albumID: UUID) async throws -> AlbumRating {
        try #require(try await store.rating(for: albumID))
    }

    func save(_ tracks: [StoredAlbum.Track]) async throws -> UUID {
        let edition = StoredAlbum.Edition(id: UUID(), title: nil, tracks: tracks)
        let album = StoredAlbum(id: UUID(), title: "Signals", year: nil, credits: [artist], edition: edition)
        try await AlbumStore(writer: queue).insert(album)
        return album.id
    }

    struct Change: Equatable {
        let session: UUID?
        let recording: UUID?
        let old: String?
        let new: String?
        let time: Date
    }

    func changes() async throws -> [Change] {
        try await queue.read { database in
            let rows = try Row.fetchAll(database, sql: "SELECT * FROM grade_change ORDER BY id")
            let actions: [UUID] = try rows.map { try $0.decode(forColumn: "action_id") }
            #expect(Set(actions).count == rows.count)
            return try rows.map { row in
                #expect(try row.decode(Int.self, forColumn: "format_version") == 1)
                return try Change(
                    session: row.decode(forColumn: "session_id"), recording: row.decode(forColumn: "recording_id"),
                    old: row.decode(forColumn: "old_grade"), new: row.decode(forColumn: "new_grade"),
                    time: Date(timeIntervalSince1970: row.decode(forColumn: "changed_at"))
                )
            }
        }
    }
}

private extension StoredAlbum.Track {
    var slot: AlbumRating.Position { AlbumRating.Position(disc: disc, position: position) }

    func graded(_ grade: Grade?) -> AlbumRating.Track {
        AlbumRating.Track(disc: disc, position: position, recordingID: recording.id, grade: grade)
    }
}
