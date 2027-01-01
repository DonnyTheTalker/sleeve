import Foundation
@testable import sleeve
import Testing

struct TrackPasteTests {
    @Test
    func keepsSourceLineNumbersAndOneOccurrencePerNonblankLine() {
        let source = " \t\r\n1. 1979\r\n2. 1\r\n\r\n  Echo  \rEcho\n\u{00A0}\nLast\u{2028}After"
        let paste = TrackPaste(source)
        #expect(paste == TrackPaste(source))
        #expect(paste.rows.map(\.sourceLine) == [2, 3, 5, 6, 8, 9])
        #expect(paste.rows.map(\.title) == ["1979", "1", "Echo", "Echo", "Last", "After"])
        #expect(paste.rows.allSatisfy { $0.duration.isEmpty })
        #expect(paste.canApply)
    }

    @Test(arguments: [
        "01. ", "2) ", "(3) ", "4: ", "5 - ", "06\u{2013} ", "7 \u{2014} ", "8.\u{00A0}", "9.\t", "10\t"
    ])
    func stripsOnlyOneExplicitListPrefix(_ prefix: String) throws {
        let paste = TrackPaste(prefix + "2. Signal:  A, B & C!  123:09")
        let row = try #require(paste.rows.first)
        #expect(row.title == "2. Signal:  A, B & C!")
        #expect(row.duration == "123:09")
        #expect(paste.canApply)
    }

    @Test(arguments: ["1", "1979", "1 2 3", "24 Frames", "99% Quiet", "3.14", "1-800", "1979 - Return",
                      "19:84", "Part 4: Winter", "Quiet (Live)", "Re:mix", "Word 2:AM", "A 00:01 Demo", "One - Two"])
    func leavesAmbiguousTextAlone(_ title: String) throws {
        let paste = TrackPaste(title)
        let row = try #require(paste.rows.first)
        #expect(row.title == title)
        #expect(row.duration.isEmpty)
        #expect(paste.canApply)
    }

    @Test
    func keepsNumericTitlesWhenTheTimeHasASeparatorOrBrackets() {
        let paste = TrackPaste("1 - 2:34\n23 \u{2013} 1:59\n1\t(3:45)\n9\t[4:05]\n1. 1 - 3:00")
        #expect(paste.rows.map(\.title) == ["1", "23", "1", "9", "1"])
        #expect(paste.rows.map(\.duration) == ["2:34", "1:59", "3:45", "4:05", "3:00"])
        #expect(paste.canApply)
    }

    @Test
    func parsesDelimitedTimesAndTabularColumnsWithoutLosingNumericTitles() {
        let source = """
        1 0:00
        2. 1979 - 3:40
        3) Part: A (02:09)
        04. Tail [4:10]
        5\t1979\t 0:59
        06.\t1\t2:22
        1979\t1:02
        1\t1:02
        9\t1979
        Echo\t
        """
        let paste = TrackPaste(source)
        #expect(paste.rows.map(\.title) == ["1", "1979", "Part: A", "Tail", "1979", "1", "1979", "1", "1979", "Echo"])
        let durations = ["0:00", "3:40", "02:09", "4:10", "0:59", "2:22", "1:02", "1:02", "", ""]
        #expect(paste.rows.map(\.duration) == durations)
        #expect(paste.canApply)
    }

    @Test(arguments: ["0:60", "1:2", "1:", ":09", "1:002", "1:02:03", "-1:23", "+1:23",
                      "1:+2", "1:-2", "\(Int.max):00", "\(Int.max / 60):08"])
    func flagsMalformedNumericTimesInlineAndInColumns(_ time: String) {
        let paste = TrackPaste("Echo \(time)\n1.\tEcho\t\(time)")
        #expect(paste.rows.map(\.title) == ["Echo", "Echo"])
        #expect(paste.rows.map(\.duration) == [time, time])
        #expect(paste.rows.map(\.issue) == [.invalidDuration, .invalidDuration])
        #expect(!paste.canApply)
    }

    @Test
    func exposesBadRowsBetweenGoodOnesWithoutDiscardingExtraColumns() {
        let source = "OK\n\t1:02\n2\t\t0:01\nTitle\tunknown\nA\tB\tC\n3\tD\tE\t0:01\nOK"
        let paste = TrackPaste(source)
        let issues: [TrackPaste.Issue?] = [nil, .missingTitle, .missingTitle, .invalidDuration,
                                           .unexpectedColumns, .unexpectedColumns, nil]
        #expect(!paste.exceedsLimit)
        #expect(paste.rows.map(\.issue) == issues)
        #expect(paste.rows.filter { $0.issue == .unexpectedColumns }.map(\.title) == ["A\tB\tC", "3\tD\tE\t0:01"])
        #expect(!paste.canApply)
    }
}

struct ApplyingTrackPasteTests {
    @Test
    func previewIsIndependentAndApplyCreatesFreshOccurrencesOnTheChosenDisc() throws {
        var draft = album()
        draft.discs.append(.init())
        let before = draft
        let paste = TrackPaste("1. 1979 \(Int.max / 60):07\n2. 1979")
        #expect(draft == before)
        let target = before.discs[1].id
        #expect(before.discs[1].pasteOffset() == 0)
        let applied = draft.apply(paste, to: target)
        try #require(applied)
        #expect(draft.discs[0] == before.discs[0])
        #expect(draft.discs[1].id == target)
        #expect(draft.discs[1].tracks.map(\.title) == ["1979", "1979"])
        #expect(draft.discs[1].pasteOffset() == 2)
        let again = draft.apply(paste, to: target)
        try #require(again)
        let inserted = draft.discs[1].tracks.map(\.id)
        #expect(Set(inserted + [before.discs[1].tracks[0].id]).count == 5)
        let saved = try draft.makeAlbum().edition.tracks
        #expect(saved.map(\.disc) == [1, 2, 2, 2, 2])
        #expect(saved.map(\.position) == [1, 1, 2, 3, 4])
        #expect(saved.map(\.recording.durationSeconds) == [nil, Int.max, nil, Int.max, nil])
        #expect(Set(saved.map(\.recording.id)).count == 5)
    }

    @Test
    func appendDropsOnlyTheUntouchedAutomaticTail() throws {
        var draft = album()
        let disc = draft.discs[0]
        let next = draft.discs[0].advance(after: disc.tracks[0].id)
        try #require(next != nil)
        #expect(draft.discs[0].pasteOffset() == 1)
        let applied = draft.apply(TrackPaste("New"), to: disc.id)
        #expect(applied)
        #expect(draft.discs[0].tracks.first == disc.tracks.first)
        #expect(draft.discs[0].tracks.map(\.title) == ["First", "New"])
        #expect(draft.validationError == nil)
    }

    @Test
    func retainsEditedInitialRowsManualGapsPartialRowsAndEditedReturnRows() throws {
        var draft = ManualAlbumDraft()
        draft.discs[0].tracks[0].title = "Edited"
        draft.discs[0].tracks[0].title = ""
        draft.discs.append(.init(tracks: [.init()]))
        draft.discs.append(.init(tracks: [.init(duration: "0:30")]))
        draft.discs.append(.init(tracks: [.init(title: " ")]))
        draft.discs.append(.init(tracks: [.init(title: "Keep", placeholder: .initial)]))
        draft.discs.append(.init(tracks: [.init(duration: "0:20", placeholder: .initial)]))
        draft.discs.append(.init(tracks: [.init(title: "A"), .init(), .init(title: "B"), .init()]))
        var disc = album().discs[0]
        let next = disc.advance(after: disc.tracks[0].id)
        try #require(next != nil)
        draft.discs.append(.init(tracks: disc.tracks.reversed()))
        disc.tracks[1].duration = "0:"
        disc.tracks[1].duration = ""
        draft.discs.append(disc)
        for (index, original) in draft.discs.enumerated() {
            #expect(original.pasteOffset() == original.tracks.count)
            let applied = draft.apply(TrackPaste("New"), to: original.id)
            #expect(applied)
            #expect(Array(draft.discs[index].tracks.dropLast()) == original.tracks)
            #expect(draft.discs[index].tracks.last?.title == "New")
        }
    }

    @Test
    func explicitReplacementFollowsDiscIdentityAndLeavesEverythingElseAlone() throws {
        var draft = album()
        let target = draft.discs[0]
        draft.discs.insert(.init(tracks: [.init(title: "Keep")]), at: 0)
        draft.discs.append(.init(tracks: [.init(title: "End")]))
        let before = draft
        #expect(target.pasteOffset(for: .replace) == 0)
        let applied = draft.apply(TrackPaste("1. New 2:22"), to: target.id, mode: .replace)
        try #require(applied)
        #expect(draft.discs[1].tracks.map(\.title) == ["New"])
        #expect(draft.discs[1].tracks.map(\.duration) == ["2:22"])
        #expect(draft.discs[1].tracks.first?.id != target.tracks[0].id)
        draft.discs[1].tracks = target.tracks
        #expect(draft == before)
    }

    @Test(arguments: [TrackPaste.Mode.append, .replace])
    func neverPartiallyAppliesOrGuessesTheDisc(_ mode: TrackPaste.Mode) {
        var draft = album()
        let before = draft
        let target = before.discs[0].id
        for source in ["", " \t\r\n ", "Good\nBad 1:60\nEnd", "\t3:20", "A\tB\tC"] {
            let paste = TrackPaste(source)
            #expect(!paste.canApply)
            let applied = draft.apply(paste, to: target, mode: mode)
            #expect(!applied)
            #expect(draft == before)
        }
        let missing = draft.apply(TrackPaste("New"), to: UUID(), mode: mode)
        #expect(!missing)
        #expect(draft == before)
        draft.discs.append(before.discs[0])
        let repeated = draft
        let ambiguous = draft.apply(TrackPaste("New"), to: target, mode: mode)
        #expect(!ambiguous)
        #expect(draft == repeated)
    }

    @Test
    func countsNonblankLinesAndChecksTheResultingDiscBeforeAppending() throws {
        #expect(TrackPaste.maximumTracks == 500)
        let source = String(repeating: "A\r\n \t\r\n", count: 500)
        let paste = TrackPaste(source)
        try #require(paste.canApply)
        #expect(!paste.exceedsLimit)
        #expect(paste.rows.count == 500)
        #expect(paste.rows.last?.sourceLine == 999)

        var draft = album()
        let before = draft
        let target = before.discs[0].id
        let appended = draft.apply(paste, to: target)
        try #require(!appended)
        #expect(draft == before)
        let replaced = draft.apply(paste, to: target, mode: .replace)
        #expect(replaced)
        #expect(draft.discs[0].trackCount == 500)
    }

    @Test
    func excludesAutomaticTailFromPasteLimitAndDoesNotLimitManualEntry() throws {
        var draft = album()
        let disc = draft.discs[0]
        let next = draft.discs[0].advance(after: disc.tracks[0].id)
        try #require(next != nil)
        let paste = TrackPaste(String(repeating: "A\n", count: 499))
        let applied = draft.apply(paste, to: disc.id)
        try #require(applied)
        #expect(draft.discs[0].trackCount == 500)
        draft.discs[0].tracks.append(.init(title: "Manual"))
        draft.discs.append(.init())
        let other = draft.discs[1].id
        let added = draft.apply(TrackPaste("B"), to: other)
        #expect(added)
        let tracks = try draft.makeAlbum().edition.tracks
        try #require(tracks.count == 502)
        #expect(tracks[500].position == 501)
        #expect(tracks.last?.disc == 2)
    }

    @Test
    func measuresTheUntrimmedSourceInUTF8Bytes() throws {
        #expect(TrackPaste.maximumBytes == 262_144)
        let source = String(repeating: "\u{00E9}", count: 131_072)
        let paste = TrackPaste(source)
        #expect(paste.canApply)
        #expect(!paste.exceedsLimit)
        #expect(paste.rows.first?.title.utf8.count == 262_144)
        try expectRejected(TrackPaste(source + " "), exceedsLimit: true)
    }

    @Test(arguments: [501, 50000])
    func rejectsOversizedListsWithoutKeepingAPrefix(_ count: Int) throws {
        try expectRejected(TrackPaste(String(repeating: "A\n", count: count)), exceedsLimit: true)
    }

    @Test
    func cancelledParsingLeavesNoUsableRows() async throws {
        let paste = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return TrackPaste("One\nTwo")
        }.value
        try expectRejected(paste, exceedsLimit: false)
    }

    @Test
    func cancellationAfterPreviewCannotReplaceExistingTracks() async {
        let before = album()
        let paste = TrackPaste("One\nTwo")
        let (applied, after) = await Task {
            var draft = before
            withUnsafeCurrentTask { $0?.cancel() }
            let applied = draft.apply(paste, to: before.discs[0].id, mode: .replace)
            return (applied, draft)
        }.value
        #expect(!applied)
        #expect(after == before)
    }

    private func expectRejected(_ paste: TrackPaste, exceedsLimit: Bool) throws {
        let rowCount = paste.rows.count
        try #require(rowCount == 0)
        #expect(paste.exceedsLimit == exceedsLimit)
        #expect(!paste.canApply)
        var draft = album()
        let before = draft
        for mode in [TrackPaste.Mode.append, .replace] {
            let applied = draft.apply(paste, to: before.discs[0].id, mode: mode)
            #expect(!applied)
            #expect(draft == before)
        }
    }

    private func album() -> ManualAlbumDraft {
        var draft = ManualAlbumDraft()
        draft.credits = [.init(id: UUID(), name: "Channels")]
        draft.title = "Signal"
        draft.year = "2001"
        draft.discs[0].tracks[0].title = "First"
        return draft
    }
}
