import Foundation
import GRDB
import Observation
@testable import sleeve
import Testing

@MainActor
final class LibraryArtworkTests {
    private let root = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    private let startup: LibraryStartup
    private let library: LibraryPackage.Descriptor
    private var store: AlbumStore
    private let artist = StoredAlbum.Artist(id: UUID(), name: "Signal")
    private let otherArtist = StoredAlbum.Artist(id: UUID(), name: "Signal")
    private let image: ArtworkOriginal

    init() async throws {
        image = try ArtworkOriginal(data: sampleArtwork())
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
    }

    deinit {
        do {
            // The active queue may belong to a reopened library or its copy.
            try store.writer.close()
            try FileManager.default.removeItem(at: root)
        } catch { Issue.record(error) }
    }

    private func album(credits: [StoredAlbum.Artist]? = nil) throws -> StoredAlbum {
        var draft = ManualAlbumDraft(title: "Transmission", credits: credits ?? [artist])
        draft.discs[0].tracks[0].title = "Echo"
        return try draft.makeAlbum()
    }

    private func request(_ owner: ArtworkStore.Owner, size: Int = 4) throws -> ArtworkRequest {
        try #require(startup.artworkRequest(for: owner, in: library, longestEdge: size))
    }

    private func snapshot(_ owner: ArtworkStore.Owner, size: Int = 4) async throws -> ArtworkSnapshot {
        try #require(await startup.loadArtwork(request(owner, size: size)))
    }

    private func begin(_ snapshot: ArtworkSnapshot) throws -> ArtworkEdit {
        _ = try #require(startup.beginArtworkEdit(snapshot, name: "Signal"))
        return try #require(startup.artworkEdit)
    }

    private func execute(_ sql: String) async throws {
        try await store.writer.write { try $0.execute(sql: sql) }
    }

    private func quit(during check: () -> Void = {}) async -> Bool {
        await withCheckedContinuation { reply in
            let deferred = startup.deferTermination { reply.resume(returning: $0) }
            check()
            if !deferred { reply.resume(returning: false) }
        }
    }

    @Test
    func manualCoverSurvivesImmediateQuitAndMissingOriginalCanBeCleared() async throws {
        let added = try album()
        startup.beginManualEntry(in: library)
        let entry = try #require(startup.manualEntry)
        let save = try #require(startup.submitManualAlbum(added, cover: image, from: entry))
        #expect(startup.isSaving)
        #expect(startup.submitManualAlbum(added, cover: image, from: entry) == nil)
        #expect(await quit())
        await save.value
        #expect(startup.selectedAlbumID == added.id)
        #expect(startup.selectedArtistID == artist.id)
        store = try await startup.albumStore(for: library)
        #expect(try await store.album(id: added.id) == added)
        let owner = ArtworkStore.Owner.cover(edition: added.edition.id, album: added.id)
        let saved = try await snapshot(owner)
        #expect(saved.preview?.width == 7)
        #expect(saved.preview?.bitmap.width == 4)
        let revision = try #require(saved.selection.revision)
        let file = library.url.appending(path: "Covers/\(revision.uuidString)")
        #expect(try Data(contentsOf: file) == image.data)
        try FileManager.default.removeItem(at: file)
        let missing = try await snapshot(owner)
        #expect(missing.preview == nil)
        #expect(missing.selection.hasOriginal)
        let edit = try begin(missing)
        try #require(await startup.submitArtwork(.clear, from: edit)?.value == true)
        startup.endArtworkEdit(edit)
        let empty = try await snapshot(owner)
        #expect(empty.selection.revision != revision)
        #expect(!empty.selection.hasOriginal)
        #expect(empty.preview == nil)
        #expect(try await store.album(id: added.id) == added)
    }

    @Test
    func submissionPinsPresentationInvalidatesGridSizesAndWaitsForQuit() async throws {
        let added = try album()
        try await store.insert(added)
        let owner = ArtworkStore.Owner.cover(edition: added.edition.id, album: added.id)
        let tile = try await snapshot(owner)
        let second = try request(owner, size: 12)
        let unrelated = try request(.portrait(artist: artist.id))
        let previous = try begin(tile)
        startup.endArtworkEdit(previous)
        let edit = try begin(tile)
        startup.endArtworkEdit(previous)
        #expect(startup.submitArtwork(.replace(image), from: previous) == nil)
        #expect(startup.artworkEdit?.id == edit.id)
        startup.beginManualEntry(in: library)
        #expect(startup.manualEntry == nil)
        startup.chooseAnother()
        #expect(startup.phase == .ready(library))
        let write = try #require(startup.submitArtwork(.replace(image), from: edit))
        #expect(startup.isSaving)
        startup.endArtworkEdit(edit)
        #expect(startup.artworkEdit?.id == edit.id)
        #expect(startup.submitArtwork(.clear, from: edit) == nil)
        #expect(await write.value)
        #expect(!startup.isSaving)
        #expect(startup.submitArtwork(.replace(image), from: edit) == nil)
        startup.endArtworkEdit(edit)
        #expect(try request(owner) != tile.request)
        #expect(try request(owner, size: 12) != second)
        #expect(try request(.portrait(artist: artist.id)) == unrelated)
        #expect(await startup.loadArtwork(second) == nil)
        #expect(startup.beginArtworkEdit(tile, name: "Old") == nil)
        let changed = try await snapshot(owner, size: 12)
        #expect(changed.preview?.bitmap.width == 7)
        let current = try begin(changed)
        let clear = try #require(startup.submitArtwork(.clear, from: current))
        #expect(await quit())
        #expect(await clear.value)
        store = try await startup.albumStore(for: library)
        #expect(await startup.loadArtwork(changed.request) == nil)
        #expect(startup.beginArtworkEdit(changed, name: "Old") == nil)
        #expect(try await !snapshot(owner).selection.hasOriginal)
    }

    @Test
    func jointPortraitUsesExplicitIdentityAndRejectsLateGridResults() async throws {
        let joint = try album(credits: [otherArtist, artist])
        try await store.insert(joint)
        let tile = try await snapshot(.portrait(artist: artist.id))
        startup.selectAlbum(joint.id, in: library, artistID: artist.id)
        #expect(startup.selectedArtistID == artist.id)
        #expect(startup.beginArtworkEdit(tile, name: artist.name) == nil)
        #expect(await startup.loadArtwork(tile.request) == nil)
        let wrong = ArtworkStore.Owner.portrait(artist: otherArtist.id, album: joint.id)
        #expect(startup.artworkRequest(for: wrong, in: library, longestEdge: 10) == nil)
        let owner = ArtworkStore.Owner.portrait(artist: artist.id, album: joint.id)
        let page = try await snapshot(owner)
        let edit = try begin(page)
        let scores = startup.ratingSaves(for: joint.id, in: library)
        #expect(!scores.begin())
        startup.selectAlbum(nil, in: library)
        #expect(startup.selectedAlbumID == joint.id)
        try #require(await startup.submitArtwork(.replace(image), from: edit)?.value == true)
        startup.endArtworkEdit(edit)
        startup.selectAlbum(nil, in: library)
        #expect(startup.selectedArtistID == nil)
        #expect(try await snapshot(.portrait(artist: otherArtist.id)).preview == nil)
        #expect(try await snapshot(.portrait(artist: artist.id)).preview?.width == 7)
        #expect(startup.beginArtworkEdit(tile, name: artist.name) == nil)
        #expect(startup.beginArtworkEdit(page, name: artist.name) == nil)
        startup.selectAlbum(joint.id, in: library)
        #expect(startup.artworkRequest(for: owner, in: library, longestEdge: 10) == nil)
    }
}

extension LibraryArtworkTests {
    @Test
    func reopeningSameLibraryRejectsSaveScopeFromClosedSession() async throws {
        let albumID = UUID()
        startup.selectAlbum(albumID, in: library)
        let old = startup.ratingSaves(for: albumID, in: library)
        startup.chooseAnother()
        await startup.open(library.url)
        store = try await startup.albumStore(for: library)
        startup.selectAlbum(albumID, in: library)
        #expect(!old.begin())
        #expect(!startup.isSaving)
        let current = startup.ratingSaves(for: albumID, in: library)
        try #require(current.begin())
        current.end(nil)
    }

    @Test
    func changingJointArtistDuringReadDropsInFlightResultAndKeepsRatingScope() async throws {
        let joint = try album(credits: [artist, otherArtist])
        try await store.insert(joint)
        startup.selectAlbum(joint.id, in: library, artistID: artist.id)
        let scores = startup.ratingSaves(for: joint.id, in: library)
        let owner = ArtworkStore.Owner.portrait(artist: artist.id, album: joint.id)
        let first = try await snapshot(owner)
        try await store.writer.writeWithoutTransaction { [weak startup, library, otherArtist] database in
            database.trace { event in
                guard event.description.contains("artist_portrait") else { return }
                DispatchQueue.main.sync {
                    startup?.selectAlbum(joint.id, in: library, artistID: otherArtist.id)
                }
            }
        }
        let result = await startup.loadArtwork(first.request)
        try await store.writer.writeWithoutTransaction { $0.trace() }
        try #require(startup.selectedArtistID == otherArtist.id)
        #expect(result == nil)
        #expect(startup.beginArtworkEdit(first, name: artist.name) == nil)
        try #require(scores.begin())
        scores.end(nil)
    }

    @Test
    func staleRevisionBlocksQuitAndRetryUntilFreshRead() async throws {
        try await store.insert(album())
        let owner = ArtworkStore.Owner.portrait(artist: artist.id)
        let initial = try await snapshot(owner)
        let edit = try begin(initial)
        let newer = UUID()
        try await store.writer.write { [id = artist.id] database in
            try database.execute(sql: "INSERT INTO artist_portrait VALUES (?, ?, NULL)", arguments: [id, newer])
        }
        let save = try #require(startup.submitArtwork(.replace(image), from: edit))
        #expect(await !quit())
        #expect(await !save.value)
        #expect(!startup.isSaving)
        #expect(startup.submitArtwork(.replace(image), from: edit) == nil)
        startup.endArtworkEdit(edit)
        #expect(startup.beginArtworkEdit(initial, name: artist.name) == nil)
        let fresh = try await snapshot(owner)
        #expect(fresh.selection.revision == newer)
        #expect(fresh.preview == nil)
        let retry = try begin(fresh)
        try #require(await startup.submitArtwork(.replace(image), from: retry)?.value == true)
    }

    @Test
    func finderQueuesUntilDismissalAndRejectsSameIDCopyResults() async throws {
        try await store.insert(album())
        let copy = root.appending(component: "Copy.library", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: library.url, to: copy)
        let owner = ArtworkStore.Owner.portrait(artist: artist.id)
        let edit = try await begin(snapshot(owner))
        startup.openFromFinder(copy)
        #expect(startup.phase == .ready(library))
        try #require(await startup.submitArtwork(.replace(image), from: edit)?.value == true)
        #expect(startup.phase == .ready(library))
        let changed = try await snapshot(owner)
        startup.endArtworkEdit(edit)
        while startup.phase == .busy {
            await withCheckedContinuation { reply in
                withObservationTracking { _ = startup.phase } onChange: { reply.resume() }
            }
        }
        let other = LibraryPackage.Descriptor(url: copy, id: library.id)
        try #require(startup.phase == .ready(other))
        store = try await startup.albumStore(for: other)
        #expect(startup.artworkRequest(for: owner, in: library, longestEdge: 4) == nil)
        #expect(await startup.loadArtwork(changed.request) == nil)
        #expect(startup.beginArtworkEdit(changed, name: artist.name) == nil)
        let request = try #require(startup.artworkRequest(for: owner, in: other, longestEdge: 4))
        #expect(await startup.loadArtwork(request)?.selection.hasOriginal == false)
    }

    @Test
    func unavailableOwnerOrCancelledReadNeverOpensAnEmptyEditor() async throws {
        let added = try album()
        try await store.insert(added)
        let wrong = try request(.cover(edition: UUID(), album: added.id))
        #expect(await startup.loadArtwork(wrong) == nil)
        let key = try request(.portrait(artist: artist.id))
        let work = Task { await startup.loadArtwork(key) }
        work.cancel()
        #expect(await work.value == nil)
        let portrait = try await snapshot(.portrait(artist: artist.id))
        let scores = startup.ratingSaves(for: added.id, in: library)
        startup.beginManualEntry(in: library)
        #expect(startup.beginArtworkEdit(portrait, name: artist.name) == nil)
        #expect(!scores.begin())
        let entry = try #require(startup.manualEntry)
        startup.cancelManualEntry(entry)
        #expect(!startup.needsArtistReload)
        let edit = try begin(portrait)
        let allowed = await quit { #expect(startup.submitArtwork(.replace(image), from: edit) == nil) }
        #expect(allowed)
        #expect(startup.artworkEdit == nil)
    }

    @Test
    func coverFailureRollsBackAlbumAndRetryStaysInSameEntry() async throws {
        try await execute("""
        CREATE TEMP TRIGGER fail_cover BEFORE INSERT ON edition_cover
        BEGIN SELECT RAISE(ABORT, 'internal detail'); END
        """)
        let added = try album()
        startup.beginManualEntry(in: library)
        let entry = try #require(startup.manualEntry)
        try await #require(startup.submitManualAlbum(added, cover: image, from: entry)).value
        #expect(startup.saveFailure == "Could not add the album to the library.")
        #expect(startup.manualEntry == entry)
        #expect(try await store.summaries().isEmpty)
        startup.acknowledgeSaveFailure()
        try await execute("DROP TRIGGER fail_cover")
        try await #require(startup.submitManualAlbum(added, cover: image, from: entry)).value
        #expect(try await store.summaries().map(\.id) == [added.id])
        #expect(try await snapshot(.cover(edition: added.edition.id, album: added.id)).selection.hasOriginal)
    }

    @Test
    func existingSubmittedIdentityNeverRetriesAsANewAlbum() async throws {
        let added = try album()
        #expect(try await startup.artists(in: library).isEmpty)
        startup.beginManualEntry(in: library)
        let entry = try #require(startup.manualEntry)
        try await store.insert(added)
        try await #require(startup.submitManualAlbum(added, cover: image, from: entry)).value
        #expect(startup.saveFailure != nil)
        startup.acknowledgeSaveFailure()
        try await startup.submitManualAlbum(album(), cover: image, from: entry)?.value
        #expect(startup.saveFailure != nil)
        #expect(try await store.summaries().map(\.id) == [added.id])
        #expect(startup.manualEntry == entry)
        startup.acknowledgeSaveFailure()
        startup.cancelManualEntry(entry)
        #expect(startup.needsArtistReload)
        try await execute("CREATE TEMP TABLE album_credit (album_id, artist_id, position)")
        await #expect(throws: AlbumStore.StoreError.incompleteAlbum) { try await startup.artists(in: library) }
        startup.beginManualEntry(in: library)
        #expect(startup.manualEntry == nil)
        try await execute("DROP TABLE temp.album_credit")
        #expect(try await startup.artists(in: library).flatMap(\.albums).map(\.id) == [added.id])
        #expect(!startup.needsArtistReload)
    }

    @Test
    func deniedCoversAllowManualEntryWithoutImageAndPortraitEditing() async throws {
        #expect(await quit())
        let path = library.url.appending(component: "Covers").path
        try #require(chmod(path, 0o300) == 0)
        defer { #expect(chmod(path, 0o700) == 0) }
        store = try await startup.albumStore(for: library)
        let added = try album()
        startup.beginManualEntry(in: library)
        let entry = try #require(startup.manualEntry)
        try await #require(startup.submitManualAlbum(added, cover: image, from: entry)).value
        #expect(startup.saveFailure != nil)
        #expect(try await store.summaries().isEmpty)
        startup.acknowledgeSaveFailure()
        try await #require(startup.submitManualAlbum(added, from: entry)).value
        #expect(try await store.album(id: added.id) == added)
        let cover = try request(.cover(edition: added.edition.id, album: added.id))
        #expect(await startup.loadArtwork(cover) == nil)

        let owner = ArtworkStore.Owner.portrait(artist: artist.id, album: added.id)
        let edit = try await begin(snapshot(owner))
        let ticket = try #require(edit.draft.beginImport())
        let source = root.appending(component: "Sample.png")
        try image.data.write(to: source)
        try await #require(edit.draft.receive(source, ticket: ticket)).value
        try FileManager.default.removeItem(at: source)
        let save = try #require(edit.draft.submit { startup.submitArtwork($0, from: edit) })
        #expect(startup.isSaving)
        save.cancel()
        #expect(await save.value)
        startup.endArtworkEdit(edit)
        let saved = try await snapshot(owner)
        #expect(saved.preview?.width == image.width)
        let revision = try #require(saved.selection.revision)
        #expect(try Data(contentsOf: library.url.appending(path: "Portraits/\(revision.uuidString)")) == image.data)
        try #require(chmod(path, 0o700) == 0)
        #expect(await startup.loadArtwork(cover) == nil)
        startup.chooseAnother()
        await startup.open(library.url)
        store = try await startup.albumStore(for: library)
        #expect(await startup.loadArtwork(cover) == nil)
        let restored = try await snapshot(cover.owner)
        #expect(!restored.selection.hasOriginal)
        try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
        #expect(await startup.loadArtwork(restored.request) == nil)
        try FileManager.default.moveItem(atPath: path + ".moved", toPath: path)
        #expect(await startup.loadArtwork(restored.request)?.selection == restored.selection)
    }
}
