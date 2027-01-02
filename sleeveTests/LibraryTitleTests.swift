import Foundation
import GRDB
import Observation
@testable import sleeve
import Testing

@MainActor
final class LibraryTitleTests {
    private let root = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    private let startup: LibraryStartup
    private let library: LibraryPackage.Descriptor
    private var store: AlbumStore
    private let album: StoredAlbum
    private let other: StoredAlbum

    init() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        startup = LibraryStartup(bookmarks: LibraryBookmarks(
            file: root.appending(component: "selection.plist"),
            musicDirectory: root.appending(component: "Music", directoryHint: .isDirectory),
            make: { try JSONEncoder().encode($0) },
            resolve: { try (JSONDecoder().decode(URL.self, from: $0), false) },
            beginAccess: { _ in {} }
        ))
        await startup.start()
        await startup.create(in: root)
        do {
            guard case let .ready(opened) = startup.phase else { throw LibraryPackage.OpenError.inaccessible }
            library = opened
            store = try await startup.albumStore(for: opened)
        } catch {
            try FileManager.default.removeItem(at: root)
            throw error
        }
        let credits = ["West", "East"].map { StoredAlbum.Artist(id: UUID(), name: $0) }
        let shared = StoredAlbum.Recording(id: UUID(), title: "Signal", durationSeconds: nil, credits: credits)
        let separate = StoredAlbum.Recording(id: UUID(), title: "Signal", durationSeconds: nil, credits: credits)
        let first = StoredAlbum.Track(disc: 1, position: 1, recording: shared)
        let second = StoredAlbum.Track(disc: 1, position: 2, recording: separate)
        let repeatTrack = StoredAlbum.Track(disc: 2, position: 1, recording: shared)
        album = StoredAlbum(id: UUID(), title: "Waves", year: nil, credits: credits,
                            edition: .init(id: UUID(), title: nil, tracks: [first, second, repeatTrack]))
        other = StoredAlbum(id: UUID(), title: "Shapes", year: nil, credits: credits,
                            edition: .init(id: UUID(), title: nil, tracks: [first]))
        try await store.insert(album)
        try await store.insert(other)
        startup.selectAlbum(album.id, in: library)
    }

    deinit {
        do {
            try store.writer.close()
            try FileManager.default.removeItem(at: root)
        } catch { Issue.record(error) }
    }

    private func edit(_ index: Int? = nil, on selected: StoredAlbum? = nil) async throws -> TitleEdit {
        let item = selected ?? album
        let target = index.map { item.edition.tracks[$0] }
        let opened = startup.beginTitleEdit(on: item, page: startup.pageID, track: target)
        let editor = try #require(opened)
        #expect(!editor.canSave)
        await startup.loadTitle(editor)
        try #require(editor.error == nil)
        return editor
    }

    private func quit() async -> Bool {
        await withCheckedContinuation { reply in
            let deferred = startup.deferTermination { reply.resume(returning: $0) }
            if !deferred { reply.resume(returning: false) }
        }
    }

    @Test
    func restoreAndCancelAreDraftOnlyAndBlanksCannotBeSubmitted() async throws {
        let editor = try await edit()
        #expect(editor.draft == album.title)
        #expect(editor.original == album.title)
        #expect(editor.impact == nil)
        #expect(!editor.canSave)
        for blank in ["", "  ", "\t\n\u{2003}"] {
            editor.update(blank)
            #expect(!editor.canSave)
            #expect(startup.submitTitle(editor) == nil)
        }
        editor.update("A change")
        #expect(editor.canSave)
        editor.restore()
        #expect(editor.draft == album.title)
        editor.update("Ignored")
        startup.endTitleEdit(editor)
        #expect(startup.titleEdit == nil)
        #expect(try await store.album(id: album.id) == album)
        let fresh = try await edit()
        #expect(fresh.draft == album.title)
        startup.endTitleEdit(editor)
        #expect(startup.titleEdit === fresh)
        #expect(startup.submitTitle(editor) == nil)
    }

    @Test
    func saveDrainsBeforeQuitAndBothArtistCardsUseExactDisplayName() async throws {
        let artist = album.credits[1].id
        startup.selectAlbum(album.id, in: library, artistID: artist)
        let editor = try await edit()
        let name = "  de\u{301}ja vu  "
        editor.update(name)
        let previous = startup.pageID
        let task = try #require(startup.submitTitle(editor))
        #expect(startup.isSaving)
        #expect(!editor.canSave)
        editor.update("Another value")
        editor.restore()
        #expect(editor.draft.utf8.elementsEqual(name.utf8))
        startup.endTitleEdit(editor)
        #expect(startup.titleEdit === editor)
        #expect(startup.submitTitle(editor) == nil)
        #expect(await quit())
        #expect(await task.value)
        #expect(!startup.isSaving)
        #expect(startup.titleEdit == nil)
        #expect(startup.pageID != previous)
        #expect(startup.selectedAlbumID == album.id)
        #expect(startup.selectedArtistID == artist)
        store = try await startup.albumStore(for: library)
        let loaded = try await store.album(id: album.id)
        let updated = try #require(loaded)
        #expect(updated.title.utf8.elementsEqual(name.utf8))
        #expect(updated.edition == album.edition)
        let grid = try await startup.artists(in: library)
        let choices = try await store.manualArtists()
        for rows in [grid, choices] {
            let matches = rows.flatMap(\.albums).filter { $0.id == album.id }
            #expect(matches.count == 2)
            #expect(matches.allSatisfy { $0.title.utf8.elementsEqual(name.utf8) })
        }
        let restore = try await edit(on: updated)
        await confirmation("Save observes byte-distinct spellings") { changed in
            withObservationTracking {
                _ = restore.canSave
            } onChange: {
                changed()
            }
            restore.update(name.precomposedStringWithCanonicalMapping)
        }
        #expect(restore.canSave)
        restore.restore()
        #expect(restore.draft == album.title)
        #expect(try await store.album(id: album.id) == updated)
        let save = try #require(startup.submitTitle(restore))
        #expect(await save.value)
        #expect(try await store.album(id: album.id) == album)
    }

    @Test
    func repeatedSlotTargetsRecordingNotTextAndRestoresOnOtherAlbum() async throws {
        let ratings = RatingStore(writer: store.writer)
        let ids = [album.id, other.id]
        let before = try await ratings.snapshot(for: ids)
        let previous = startup.pageID
        let editor = try await edit(2)
        #expect(editor.track?.disc == 2)
        #expect(editor.track?.position == 1)
        #expect(editor.original == "Signal")
        #expect(editor.impact == "This recording\u{2019}s title will change on 2 albums.")
        editor.update("Pulse")
        let save = try #require(startup.submitTitle(editor))
        #expect(await save.value)
        #expect(startup.pageID != previous)
        #expect(startup.selectedArtistID == nil)
        #expect(startup.selectedAlbumID == album.id)
        let changed = try await store.album(id: album.id)
        let visible = try #require(changed)
        let model = AlbumWorkspaceModel(albums: [visible], ratings: ratings)
        await model.load()
        #expect(model.sections.flatMap(\.tracks).map(\.recording.title) == ["Pulse", "Signal", "Pulse"])
        let single = try await edit(1, on: visible)
        #expect(single.impact == "This recording\u{2019}s title will change on 1 album.")
        startup.endTitleEdit(single)
        startup.selectAlbum(other.id, in: library)
        let second = try await store.album(id: other.id)
        let linked = try #require(second)
        let restore = try await edit(0, on: linked)
        #expect(restore.draft == "Pulse")
        #expect(restore.original == "Signal")
        restore.restore()
        startup.endTitleEdit(restore)
        #expect(try await store.album(id: album.id) == visible)
        let retry = try await edit(0, on: linked)
        retry.restore()
        let apply = try #require(startup.submitTitle(retry))
        #expect(await apply.value)
        #expect(try await store.album(id: album.id) == album)
        #expect(try await store.album(id: other.id) == other)
        #expect(try await ratings.snapshot(for: ids) == before)
    }
}

extension LibraryTitleTests {
    @Test(arguments: [false, true])
    func matchingCoverOffersRenameWhileLoadingOrFailed(failed: Bool) async throws {
        let actions = TitleActions(startup: startup, page: startup.pageID, album: album)
        let owner = ArtworkStore.Owner.cover(edition: album.edition.id, album: album.id)
        let retry: (() -> Void)? = failed ? { Issue.record("Unexpected retry") } : nil
        let menu = ArtworkMenu(owner: owner, retry: retry, hasSelection: false) {
            Issue.record("Unexpected artwork edit")
        }
        #expect(menu.renameAction(for: nil) == nil)
        let rename = try #require(menu.renameAction(for: actions))
        rename()
        let editor = try #require(startup.titleEdit)
        await startup.loadTitle(editor)
        #expect(editor.draft == album.title)
        #expect(editor.track == nil)
        #expect(startup.artworkEdit == nil)
        startup.endTitleEdit(editor)
        let portrait = ArtworkStore.Owner.portrait(artist: album.credits[1].id, album: album.id)
        let wrongEdition = ArtworkStore.Owner.cover(edition: other.edition.id, album: album.id)
        let wrongAlbum = ArtworkStore.Owner.cover(edition: album.edition.id, album: other.id)
        for target in [portrait, wrongEdition, wrongAlbum] {
            let unrelated = ArtworkMenu(owner: target, retry: retry, hasSelection: false) {}
            #expect(unrelated.renameAction(for: actions) == nil)
        }
    }

    @Test
    func rejectsOldPageWrongAlbumEditionAndMismatchedOccurrence() async throws {
        let page = startup.pageID
        let track = album.edition.tracks[0]
        #expect(startup.beginTitleEdit(on: other, page: page, track: nil) == nil)
        let wrong = StoredAlbum.Track(disc: 1, position: 2, recording: track.recording)
        #expect(startup.beginTitleEdit(on: album, page: page, track: wrong) == nil)
        startup.selectAlbum(nil, in: library)
        startup.selectAlbum(album.id, in: library)
        #expect(startup.beginTitleEdit(on: album, page: page, track: track) == nil)
        let bad = StoredAlbum(id: album.id, title: album.title, year: nil, credits: album.credits,
                              edition: .init(id: UUID(), title: nil, tracks: album.edition.tracks))
        let start = startup.beginTitleEdit(on: bad, page: startup.pageID, track: track)
        let stale = try #require(start)
        await startup.loadTitle(stale)
        #expect(stale.error != nil)
        #expect(!stale.canSave)
        #expect(startup.submitTitle(stale) == nil)
        startup.endTitleEdit(stale)
        let fresh = try await edit(0)
        await startup.loadTitle(stale)
        #expect(startup.titleEdit === fresh)
        #expect(fresh.draft == track.recording.title)
    }

    @Test
    func presentationExcludesRatingsArtworkNavigationAndQueuesFinder() async throws {
        let owner = ArtworkStore.Owner.cover(edition: album.edition.id, album: album.id)
        let request = try #require(startup.artworkRequest(for: owner, in: library, longestEdge: 4))
        let result = await startup.loadArtwork(request)
        let image = try #require(result)
        let ratings = startup.ratingSaves(for: album.id, in: library)
        let page = startup.pageID
        let editor = try await edit()
        #expect(!ratings.begin())
        #expect(startup.beginArtworkEdit(image, name: album.title) == nil)
        #expect(startup.beginTitleEdit(on: album, page: page, track: nil) == nil)
        startup.chooseAnother()
        startup.selectAlbum(other.id, in: library)
        startup.openFromFinder(library.url)
        #expect(startup.phase == .ready(library))
        #expect(startup.selectedAlbumID == album.id)
        startup.endTitleEdit(editor)
        #expect(startup.phase == .busy)
        while startup.phase == .busy {
            await withCheckedContinuation { reply in
                withObservationTracking {
                    _ = startup.phase
                } onChange: {
                    reply.resume()
                }
            }
        }
        try #require(startup.phase == .ready(library))
        store = try await startup.albumStore(for: library)
        startup.selectAlbum(album.id, in: library)
        #expect(startup.beginTitleEdit(on: album, page: page, track: nil) == nil)
        #expect(startup.submitTitle(editor) == nil)
    }

    @Test
    func changedScopeRejectsSaveAndQuitWithoutRetryingDraft() async throws {
        let editor = try await edit(2)
        editor.update("Draft")
        let extra = StoredAlbum(id: UUID(), title: "Changes", year: nil, credits: other.credits,
                                edition: .init(id: UUID(), title: nil, tracks: other.edition.tracks))
        try await store.insert(extra)
        let task = try #require(startup.submitTitle(editor))
        #expect(await !quit())
        #expect(await !task.value)
        #expect(startup.titleEdit === editor)
        #expect(editor.error != nil)
        #expect(editor.draft == "Draft")
        #expect(!editor.canSave)
        #expect(startup.saveFailure == nil)
        #expect(!startup.isSaving)
        #expect(startup.submitTitle(editor) == nil)
        #expect(try await store.album(id: album.id) == album)
        startup.endTitleEdit(editor)
        let fresh = try await edit(2)
        #expect(fresh.impact == "This recording\u{2019}s title will change on 3 albums.")
        #expect(fresh.draft == "Signal")
    }

    @Test
    func changedRecordingAtRepeatedSlotRejectsDraftEvenWithSameAlbumCount() async throws {
        let editor = try await edit(2)
        editor.update("Only this recording")
        let edition = album.edition.id
        let replacement = album.edition.tracks[1].recording.id
        try await store.writer.write { database in
            try database.execute(sql: """
            UPDATE track SET recording_id = ? WHERE edition_id = ? AND disc = 2 AND position = 1
            """, arguments: [replacement, edition])
        }
        let save = try #require(startup.submitTitle(editor))
        #expect(await !save.value)
        #expect(editor.error != nil)
        #expect(editor.draft == "Only this recording")
        let current = try await store.album(id: album.id)
        #expect(current?.edition.tracks.map(\.recording.title) == ["Signal", "Signal", "Signal"])
        #expect(try await store.album(id: other.id) == other)
    }

    @Test
    func writeErrorStaysInlineAndLeavesDraftAndStoreIntact() async throws {
        let editor = try await edit()
        editor.update("Retained")
        try await store.writer.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_title BEFORE UPDATE ON album
            BEGIN SELECT RAISE(ABORT, 'internal detail'); END
            """)
        }
        let task = try #require(startup.submitTitle(editor))
        #expect(await !task.value)
        let error = try #require(editor.error)
        #expect(!error.contains("internal detail"))
        #expect(!error.contains("Retained"))
        #expect(startup.saveFailure == nil)
        #expect(editor.draft == "Retained")
        #expect(!startup.isSaving)
        #expect(try await store.album(id: album.id) == album)
        startup.endTitleEdit(editor)
        #expect(startup.canChangeLibrary)
    }
}
