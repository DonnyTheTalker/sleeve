import AppKit
@testable import sleeve
import Testing

@MainActor
struct ManualPasteShortcutTests {
    @Test
    func usesTheCommandLayoutNotTheUnmodifiedKey() throws {
        let discs = [ManualAlbumDraft.Disc(), ManualAlbumDraft.Disc()]
        let field = ManualFocus.track(discs[1].tracks[0].id)
        var reads = 0
        let shortcut = ManualPasteShortcut(isPresenting: false) {
            ManualPasteRequest.fromKeyboard(discs: discs, focus: field) {
                reads += 1
                return "One\nTwo"
            }?.disc.id == discs[1].id
        }
        let other = try key(".", unmodified: "v")
        #expect(!shortcut.handle(other, windowNumber: 42))
        #expect(reads == 0)
        let paste = try key("v", unmodified: "k")
        #expect(shortcut.handle(paste, windowNumber: 42))
        #expect(reads == 1)
    }

    @Test
    func ignoresUnrelatedCommandsAndProtectsTheNestedEditor() throws {
        var reads = 0
        let parent = ManualPasteShortcut(isPresenting: false) {
            reads += 1
            return true
        }
        let nested = ManualPasteShortcut(isPresenting: true, perform: parent.perform)
        let paste = try key("v")
        let commandReturn = try key("\r")
        let plainReturn = try key("\r", flags: [])
        #expect(!parent.handle(paste, windowNumber: 43))
        #expect(!parent.handle(commandReturn, windowNumber: 42))
        #expect(!nested.handle(paste, windowNumber: 42))
        #expect(!nested.handle(plainReturn, windowNumber: 42))
        #expect(nested.handle(commandReturn, windowNumber: 42))
        #expect(!nested.handle(commandReturn, windowNumber: 43))
        for flags: NSEvent.ModifierFlags in [[], [.command, .shift], [.command, .option], [.command, .control]] {
            let other = try key("v", flags: flags)
            #expect(!parent.handle(other, windowNumber: 42))
        }
        #expect(reads == 0)
    }

    @Test
    func doesNotReadWithoutAFocusedDisc() {
        let draft = ManualAlbumDraft()
        var reads = 0
        let focus: [ManualFocus?] = [nil, .title, .year, .artistName, .track(UUID()), .duration(UUID()), .disc(UUID())]
        for field in focus {
            let request = ManualPasteRequest.fromKeyboard(discs: draft.discs, focus: field) {
                reads += 1
                return "One\nTwo"
            }
            #expect(request == nil)
        }
        #expect(reads == 0)
    }

    @Test(arguments: ["", "\n \t", "Single", "Single\n", "\nSingle\r\n \t", "Title\t1:23"])
    func leavesSingleLinePastesToTheField(_ source: String) throws {
        let draft = ManualAlbumDraft()
        var reads = 0
        let shortcut = ManualPasteShortcut(isPresenting: false) {
            ManualPasteRequest.fromKeyboard(discs: draft.discs, focus: .track(draft.discs[0].tracks[0].id)) {
                reads += 1
                return source
            } != nil
        }
        let paste = try key("v")
        #expect(!shortcut.handle(paste, windowNumber: 42))
        #expect(reads == 1)
    }

    @Test(arguments: ["1. One\n2. Two", "One\r\nTwo", "One\rTwo", "One\u{2028}Two", "One\u{2029}\t\nTwo"])
    func cancelRestoresTheFocusedFieldOnDiscTwo(_ source: String) throws {
        var draft = ManualAlbumDraft()
        draft.discs.append(.init(tracks: [.init(title: "Keep")]))
        let before = draft
        let disc = draft.discs[1]
        let track = disc.tracks[0].id
        for field: ManualFocus in [.track(track), .duration(track), .disc(disc.id)] {
            var reads = 0
            var current: ManualPasteRequest?
            var focus: ManualFocus? = field
            let shortcut = ManualPasteShortcut(isPresenting: false) {
                current = ManualPasteRequest.fromKeyboard(discs: draft.discs, focus: focus) {
                    reads += 1
                    return source
                }
                return current != nil
            }
            let paste = try key("v", unmodified: "k")
            #expect(shortcut.handle(paste, windowNumber: 42))
            #expect(reads == 1)
            let request = try #require(current)
            #expect(request.disc.id == disc.id)
            #expect(request.number == 2)
            #expect(request.source == source)
            focus = nil
            request.cancel(current: &current, focus: &focus)
            #expect(current == nil)
            #expect(focus == field)
            #expect(draft == before)
        }
    }

    @Test
    func validatesTheResultingDiscAndAllowsExplicitReplacement() {
        let disc = ManualAlbumDraft.Disc(tracks: [.init(title: "Keep")])
        let full = String(repeating: "A\n", count: TrackPaste.maximumTracks)
        var preview = ManualPastePreview(full)
        #expect(preview.source == full)
        preview.publish(TrackPaste(full), for: preview.revision)
        #expect(preview.limitMessage(on: disc, mode: .append) != nil)
        #expect(preview.limitMessage(on: disc, mode: .replace) == nil)
        #expect(preview.applicableTracks(on: disc, mode: .append) == nil)
        #expect(preview.applicableTracks(on: disc, mode: .replace) != nil)
        preview.edit(String(full.dropLast(2)))
        preview.publish(TrackPaste(preview.source), for: preview.revision)
        #expect(preview.limitMessage(on: disc, mode: .append) == nil)
        #expect(preview.applicableTracks(on: disc, mode: .append) != nil)
    }

    @Test
    func rejectsOversizePreloadsWithoutLosingEditsOrShowingPartialRows() {
        let disc = ManualAlbumDraft.Disc()
        let overflow = String(repeating: "\u{00E9}", count: TrackPaste.maximumBytes / 2 + 1)
        for input in [overflow, String(repeating: "A\n", count: 50000)] {
            var preload = ManualPastePreview(input)
            #expect(preload.source.isEmpty)
            #expect(preload.limitMessage(on: disc, mode: .replace) != nil)
            #expect(preload.tracks == nil)
            #expect(preload.applicableTracks(on: disc, mode: .replace) == nil)
            preload.edit(input)
            preload.publish(TrackPaste(input), for: preload.revision)
            #expect(preload.source == input)
            #expect(preload.limitMessage(on: disc, mode: .append) != nil)
            #expect(preload.applicableTracks(on: disc, mode: .append) == nil)
        }
    }

    @Test
    func firstEditWinsEvenIfTheInitialParseFinishesLast() {
        var preview = ManualPastePreview("One\nTwo")
        #expect(preview.source == "One\nTwo")
        #expect(preview.tracks == nil)
        let initial = preview.revision
        let old = TrackPaste(preview.source)
        preview.edit(preview.source + "!")
        preview.publish(TrackPaste(preview.source), for: preview.revision)
        preview.publish(old, for: initial)
        #expect(preview.source == "One\nTwo!")
        #expect(preview.tracks?.rows.last?.title == "Two!")
    }

    @Test
    func preloadCountsOnlyNonblankLinesAndRejectsTheWholeOverflow() {
        let full = String(repeating: " \t\r\n One\u{2028}", count: TrackPaste.maximumTracks)
        let allowed = ManualPastePreview(full)
        #expect(allowed.source == full)
        #expect(!allowed.rejected)
        var over = ManualPastePreview(full + "Last")
        #expect(over.source.isEmpty)
        #expect(over.rejected)
        over.edit("Corrected")
        #expect(!over.rejected)
        #expect(over.source == "Corrected")
    }

    @Test
    func equivalentUnicodeEditsRespectTheByteLimitInBothDirections() {
        let prefix = String(repeating: "A", count: TrackPaste.maximumBytes - 2)
        let fits = prefix + "\u{00E9}"
        let over = prefix + "e\u{0301}"
        #expect(fits == over)
        #expect(fits.utf8.count == TrackPaste.maximumBytes)
        #expect(over.utf8.count == TrackPaste.maximumBytes + 1)

        let disc = ManualAlbumDraft.Disc()
        var preview = ManualPastePreview(fits)
        let initial = preview.revision
        preview.publish(TrackPaste(fits), for: initial)
        #expect(preview.applicableTracks(on: disc, mode: .append) != nil)
        preview.edit(over)
        let tooLong = preview.revision
        #expect(tooLong != initial)
        #expect(preview.source.utf8.count == TrackPaste.maximumBytes + 1)
        #expect(preview.limitMessage(on: disc, mode: .append) != nil)
        #expect(preview.applicableTracks(on: disc, mode: .append) == nil)
        preview.edit(fits)
        #expect(preview.revision != tooLong)
        #expect(preview.applicableTracks(on: disc, mode: .append) == nil)
        preview.publish(TrackPaste(fits), for: preview.revision)
        preview.publish(TrackPaste(over), for: tooLong)
        #expect(preview.limitMessage(on: disc, mode: .append) == nil)
        #expect(preview.applicableTracks(on: disc, mode: .append) != nil)
    }

    private func key(
        _ text: String, unmodified: String? = nil, flags: NSEvent.ModifierFlags = .command
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: 42, context: nil, characters: text, charactersIgnoringModifiers: unmodified ?? text,
            isARepeat: false, keyCode: text == "\r" ? 36 : 9
        ))
    }
}
