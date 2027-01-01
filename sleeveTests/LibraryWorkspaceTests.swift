import Foundation
import GRDB
import Observation
@testable import sleeve
import Testing

@MainActor
final class LibraryWorkspaceTests {
    private let root = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    private let startup: LibraryStartup
    private let original: LibraryPackage.Descriptor
    private let albumID = UUID()
    private var copy: URL { root.appending(component: "Copy.library", directoryHint: .isDirectory) }

    init() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let bookmarks = LibraryBookmarks(
            file: root.appending(component: "selection.plist"),
            musicDirectory: root.appending(component: "Music", directoryHint: .isDirectory),
            make: { try JSONEncoder().encode($0) },
            resolve: { try (JSONDecoder().decode(URL.self, from: $0), false) },
            beginAccess: { _ in {} }
        )
        startup = LibraryStartup(bookmarks: bookmarks)
        await startup.start()
        await startup.create(in: root)
        guard case let .ready(library) = startup.phase else { throw LibraryPackage.OpenError.inaccessible }
        original = library
        startup.selectAlbum(albumID, in: original)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @Test
    func cancellingKeepsSelectionButOpeningACopyRejectsTheOldWorkspace() async throws {
        let saves = startup.ratingSaves(for: albumID, in: original)
        startup.chooseAnother()
        startup.cancelChoice()
        #expect(startup.phase == .ready(original))
        #expect(startup.selectedAlbumID == albumID)

        try FileManager.default.copyItem(at: original.url, to: copy)
        startup.chooseAnother()
        await startup.open(copy)
        #expect(startup.phase == .ready(.init(url: copy, id: original.id)))
        #expect(startup.selectedAlbumID == nil)
        startup.selectAlbum(albumID, in: original)
        #expect(startup.selectedAlbumID == nil)
        #expect(!saves.begin())
        await #expect(throws: CancellationError.self) { try await startup.albumStore(for: original) }
    }

    private func sampleAlbum() -> StoredAlbum {
        let tracks = (1 ... 2).map { position in
            let recording = StoredAlbum.Recording(id: UUID(), title: "Track \(position)", durationSeconds: nil,
                                                  credits: [])
            return StoredAlbum.Track(disc: 1, position: position, recording: recording)
        }
        return StoredAlbum(id: albumID, title: "Signals", year: nil, credits: [.init(id: UUID(), name: "Circuit")],
                           edition: .init(id: UUID(), title: nil, tracks: tracks))
    }

    @Test
    func diskGradesAndManualOrderRegisterBeforeEachWrite() async throws {
        let store = try await startup.albumStore(for: original)
        let album = sampleAlbum()
        let tracks = album.edition.tracks
        try await store.insert(album)
        let saves = startup.ratingSaves(for: albumID, in: original)
        var accepted = 0
        let observed = AlbumWorkspaceModel.SaveScope(begin: { [startup] in
            guard saves.begin() else { return false }
            #expect(startup.isSaving)
            accepted += 1
            return true
        }, end: saves.end)
        let model = AlbumWorkspaceModel(albums: [album], ratings: RatingStore(writer: store.writer), saves: observed)
        await model.load()
        #expect(accepted == 0)
        await model.setGrade(.tierA)
        for track in tracks {
            await model.setTrackGrade(.tierS, for: track, albumID: albumID)
        }
        let source = try #require(model.dropSource(for: tracks[1]))
        await model.drop(source, on: .before(.tierS, tracks[0].slot))
        #expect(accepted == 4)
        #expect(!startup.isSaving)
        #expect(model.grade == .tierA)
        #expect(model.sections.first?.tracks == [tracks[1], tracks[0]])
        await expectQuit(allowed: true)
    }

    @Test
    func immediateQuitIncludesEditsSubmittedInTheSameMainActorTurn() async throws {
        let store = try await startup.albumStore(for: original)
        let album = sampleAlbum()
        try await store.insert(album)
        let saves = startup.ratingSaves(for: albumID, in: original)
        let model = AlbumWorkspaceModel(albums: [album], ratings: RatingStore(writer: store.writer), saves: saves)
        await model.load()

        let tracks = album.edition.tracks
        let source = try #require(model.dropSource(for: tracks[1]))
        let allowed = await withCheckedContinuation { continuation in
            model.submitGrade(.tierA)
            model.submitTrackGrade(.tierS, for: tracks[0], albumID: album.id)
            model.submitDrop(source, on: .tier(.tierS))
            #expect(startup.isSaving)
            #expect(model.isBusy)
            let deferred = startup.deferTermination { continuation.resume(returning: $0) }
            if !deferred { continuation.resume(returning: false) }
        }
        #expect(allowed)
        #expect(!startup.isSaving)
        #expect(!model.isBusy)
        #expect(try await LibraryPackage.open(at: original.url) == original)
        let reopened = try await startup.albumStore(for: original)
        let rating = try #require(try await RatingStore(writer: reopened.writer).rating(for: albumID))
        #expect(rating.grade == .tierA)
        #expect(rating.tracks.map(\.grade) == [.tierS, .tierS])
        await expectQuit(allowed: true)
    }

    @Test
    func acknowledgedAlbumFailureDoesNotCancelQuitAfterSuccessfulTrackSave() async throws {
        let store = try await startup.albumStore(for: original)
        let album = sampleAlbum()
        try await store.insert(album)
        let saves = startup.ratingSaves(for: albumID, in: original)
        let model = AlbumWorkspaceModel(albums: [album], ratings: RatingStore(writer: store.writer), saves: saves)
        await model.load()
        try await store.writer.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_album BEFORE INSERT ON grade_change WHEN NEW.new_grade = 'A'
            BEGIN SELECT RAISE(ABORT, 'internal detail'); END
            """)
        }
        await model.setGrade(.tierA)
        #expect(startup.saveFailure == "Could not save the album grade.")
        startup.acknowledgeSaveFailure()
        await model.setTrackGrade(.tierS, for: album.edition.tracks[0], albumID: album.id)
        #expect(model.ratedCount == 1)
        #expect(model.errorMessage == "Could not save the album grade.")
        #expect(startup.saveFailure == nil)
        await expectQuit(allowed: true)
    }

    @Test
    func cancelReusesWALWriterAndReopenAndQuitCloseItEvenWithLiveViews() async throws {
        let database = original.url.appending(component: "library.sqlite")
        let setup = try DatabaseQueue(path: database.path)
        let mode = try await setup.writeWithoutTransaction { try String.fetchOne($0, sql: "PRAGMA journal_mode=WAL") }
        try setup.close()
        try #require(mode == "wal")

        let first = try await startup.albumStore(for: original)
        try await first.insert(sampleAlbum())
        startup.chooseAnother()
        startup.cancelChoice()
        let resumed = try await startup.albumStore(for: original)
        let reusedWriter = (first.writer as AnyObject) === (resumed.writer as AnyObject)
        #expect(reusedWriter)
        startup.chooseAnother()
        await startup.open(original.url)
        try #require(startup.phase == .ready(original))
        let reopened = try await startup.albumStore(for: original)
        startup.selectAlbum(albumID, in: original)
        let saves = startup.ratingSaves(for: albumID, in: original)
        try #require(saves.begin())
        try await RatingStore(writer: reopened.writer).setAlbumGrade(.tierA, albumID: albumID, at: .now)
        await expectQuit(allowed: true) { saves.end(nil) }
        #expect(try await LibraryPackage.open(at: original.url) == original)
        withExtendedLifetime((first, resumed, reopened)) {}
    }

    private func expectQuit(allowed: Bool, after request: () -> Void = {}) async {
        let response = await withCheckedContinuation { continuation in
            let deferred = startup.deferTermination { continuation.resume(returning: $0) }
            #expect(deferred)
            request()
            if !deferred { continuation.resume(returning: false) }
        }
        #expect(response == allowed)
    }

    @Test
    func quitWaitsForEveryAcceptedEditAndChangeCannotDetachTheWriter() async throws {
        let saves = startup.ratingSaves(for: albumID, in: original)
        let idle = startup.deferTermination { _ in Issue.record("Unexpected deferred quit") }
        #expect(!idle)
        for _ in 0 ..< 5 { try #require(saves.begin()) }
        startup.chooseAnother()
        #expect(startup.phase == .ready(original))
        startup.cancelChoice()
        startup.selectAlbum(nil, in: original)
        #expect(startup.selectedAlbumID == albumID)
        var responses: [Bool] = []
        let (stream, continuation) = AsyncStream<Bool>.makeStream()
        let deferred = startup.deferTermination { result in
            responses.append(result)
            continuation.yield(result)
        }
        try #require(deferred)
        for _ in 0 ..< 4 {
            saves.end(nil)
            #expect(startup.isSaving)
            #expect(responses.isEmpty)
        }
        saves.end(nil)
        var iterator = stream.makeAsyncIterator()
        let result = await iterator.next()
        #expect(result == true)
        #expect(responses == [true])
        #expect(!startup.isSaving)
    }

    enum SaveOutcome: CaseIterable {
        case success, acknowledgeBeforeReply, acknowledgeAfterReply
    }

    @Test(arguments: SaveOutcome.allCases)
    func finderWaitsForSavesAndFailureAcknowledgement(outcome: SaveOutcome) async throws {
        try FileManager.default.copyItem(at: original.url, to: copy)
        let saves = startup.ratingSaves(for: albumID, in: original)
        try #require(saves.begin())
        try #require(saves.begin())
        startup.openFromFinder(original.url)
        startup.openFromFinder(copy)
        #expect(startup.phase == .ready(original))
        if outcome != .success {
            await expectQuit(allowed: false) {
                saves.end("Could not save the track order.")
                #expect(startup.phase == .ready(original))
                saves.end(nil)
                if outcome == .acknowledgeBeforeReply { startup.acknowledgeSaveFailure() }
            }
        } else {
            saves.end(nil)
            #expect(startup.phase == .ready(original))
            saves.end(nil)
        }
        if outcome == .acknowledgeAfterReply {
            #expect(startup.saveFailure == "Could not save the track order.")
            #expect(startup.phase == .ready(original))
            startup.acknowledgeSaveFailure()
        }
        if outcome != .acknowledgeBeforeReply { #expect(startup.phase == .busy) }
        await waitForFinder()
        #expect(startup.phase == .ready(.init(url: copy, id: original.id)))
        #expect(startup.selectedAlbumID == nil)
    }

    private func waitForFinder() async {
        while startup.phase == .busy {
            await withCheckedContinuation { continuation in
                withObservationTracking {
                    _ = startup.phase
                } onChange: {
                    continuation.resume()
                }
            }
        }
    }
}

extension LibraryWorkspaceTests {
    private func startEntry() async throws -> LibraryStartup.ManualEntry {
        startup.selectAlbum(nil, in: original)
        _ = try await startup.albumStore(for: original)
        startup.beginManualEntry(in: original)
        return try #require(startup.manualEntry)
    }

    @Test(arguments: [false, true])
    func finderReopeningOriginalAfterManualSaveKeepsNewSelection(throughCopy: Bool) async throws {
        if throughCopy { try FileManager.default.copyItem(at: original.url, to: copy) }
        let entry = try await startEntry()
        if throughCopy { startup.openFromFinder(copy) }
        startup.openFromFinder(original.url)
        let save = try #require(startup.submitManualAlbum(sampleAlbum(), from: entry))
        await save.value
        await waitForFinder()
        #expect(startup.phase == .ready(original))
        #expect(startup.selectedAlbumID == albumID)
    }

    @Test
    func manualSaveRegistersOnceBeforeImmediateQuitAndReopensUnrated() async throws {
        let entry = try await startEntry()
        let album = sampleAlbum()
        let allowed = await withCheckedContinuation { continuation in
            let save = startup.submitManualAlbum(album, from: entry)
            #expect(save != nil)
            #expect(startup.isSaving)
            #expect(startup.submitManualAlbum(album, from: entry) == nil)
            startup.cancelManualEntry(entry)
            #expect(startup.manualEntry == entry)
            let deferred = startup.deferTermination { continuation.resume(returning: $0) }
            if !deferred { continuation.resume(returning: false) }
        }
        #expect(allowed)
        #expect(!startup.isSaving)
        #expect(startup.manualEntry == nil)
        #expect(startup.selectedAlbumID == album.id)
        #expect(try await LibraryPackage.open(at: original.url) == original)
        let store = try await startup.albumStore(for: original)
        #expect(try await store.album(id: album.id) == album)
        let summaries = try await store.summaries()
        #expect(summaries.map(\.id) == [album.id])
        #expect(summaries.first?.ratedCount == 0)
        let rating = try #require(try await RatingStore(writer: store.writer).rating(for: album.id))
        #expect(rating.startedAt == nil)
        #expect(rating.grade == nil)
        await expectQuit(allowed: true)
    }

    @Test
    func manualEntryRejectsWrongPagesStaleActionsAndTermination() async throws {
        let store = try await startup.albumStore(for: original)
        startup.beginManualEntry(in: original)
        #expect(startup.manualEntry == nil)
        startup.selectAlbum(nil, in: original)
        startup.beginManualEntry(in: .init(url: copy, id: original.id))
        #expect(startup.manualEntry == nil)

        startup.beginManualEntry(in: original)
        let cancelled = try #require(startup.manualEntry)
        startup.cancelManualEntry(cancelled)
        #expect(startup.canChangeLibrary)
        startup.beginManualEntry(in: original)
        let current = try #require(startup.manualEntry)
        startup.cancelManualEntry(cancelled)
        #expect(startup.submitManualAlbum(sampleAlbum(), from: cancelled) == nil)
        #expect(startup.manualEntry == current)
        #expect(try await store.summaries().isEmpty)
        await expectQuit(allowed: true) {
            #expect(startup.submitManualAlbum(sampleAlbum(), from: current) == nil)
        }
    }

    @Test(arguments: [false, true])
    func failedManualInsertKeepsEditorAndDefersFinderUntilRetryOrCancel(retry: Bool) async throws {
        try FileManager.default.copyItem(at: original.url, to: copy)
        let entry = try await startEntry()
        let store = try await startup.albumStore(for: original)
        try await store.writer.write { database in
            try database.execute(sql: """
            CREATE TEMP TRIGGER fail_session BEFORE INSERT ON rating_session
            BEGIN SELECT RAISE(ABORT, 'internal detail'); END
            """)
        }
        startup.chooseAnother()
        startup.selectAlbum(albumID, in: original)
        startup.openFromFinder(original.url)
        startup.openFromFinder(copy)
        #expect(startup.phase == .ready(original))
        let album = sampleAlbum()
        try #require(startup.submitManualAlbum(album, from: entry) != nil)
        await expectQuit(allowed: false)
        #expect(startup.saveFailure == "Could not add the album to the library.")
        #expect(startup.submitManualAlbum(album, from: entry) == nil)
        #expect(startup.selectedAlbumID == nil)
        let count = try await store.writer.read { database in
            try Int.fetchOne(database, sql: """
            SELECT (SELECT count(*) FROM album) + (SELECT count(*) FROM artist) + (SELECT count(*) FROM recording)
            """)
        }
        #expect(count == 0)

        await expectQuit(allowed: false) { startup.acknowledgeSaveFailure() }
        #expect(startup.saveFailure == nil)
        #expect(startup.phase == .ready(original))
        #expect(startup.manualEntry == entry)
        if retry {
            try await store.writer.write { try $0.execute(sql: "DROP TRIGGER fail_session") }
            let second = try #require(startup.submitManualAlbum(album, from: entry))
            await second.value
        } else {
            startup.cancelManualEntry(entry)
        }
        try await checkFinderDestination(expectedOriginal: retry ? album : nil)
    }

    private func checkFinderDestination(expectedOriginal: StoredAlbum?) async throws {
        await waitForFinder()
        let destination = LibraryPackage.Descriptor(url: copy, id: original.id)
        try #require(startup.phase == .ready(destination))
        #expect(startup.manualEntry == nil)
        #expect(startup.selectedAlbumID == nil)
        let other = try await startup.albumStore(for: destination)
        #expect(try await other.summaries().isEmpty)
        startup.chooseAnother()
        await startup.open(original.url)
        let reopened = try await startup.albumStore(for: original)
        #expect(try await reopened.album(id: albumID) == expectedOriginal)
        await expectQuit(allowed: true)
    }
}
