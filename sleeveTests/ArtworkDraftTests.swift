import Foundation
@testable import sleeve
import SwiftUI
import Testing

@MainActor
struct ArtworkDraftTests {
    private nonisolated static let file = URL(filePath: "/synthetic.png")

    #if DEBUG
        @Test
        func fixtureUsesOnlyFixedSamplesOnceAndCleansUp() async throws {
            let session = LibraryLifecycleFixture(mode: "lifecycle", session: UUID().uuidString)
            let lifecycle = try #require(session)
            let root = try #require(lifecycle.newLibraryDirectory)
            defer { #expect(rmdir(root.path) == 0) }
            let draft = ArtworkDraft()
            let malformed = ArtworkFixture(lifecycle, names: "red,arbitrary")
            #expect(!malformed.available)
            let fixture = ArtworkFixture(lifecycle, names: "red,invalid,green,blue")
            let expected = [(7, 3, false), (7, 3, true), (3, 7, false), (9, 9, false)]
            for (width, height, failed) in expected {
                let pending = try #require(fixture.pick(into: draft))
                await pending.value
                #expect(draft.preview?.width == width && draft.preview?.height == height)
                #expect((draft.error != nil) == failed)
                #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
            }
            #expect(!fixture.available)
            #expect(fixture.pick(into: draft) == nil)
        }
    #endif

    @Test
    func cancelledBeforeTaskStartsDoesNotRead() async throws {
        let draft = ArtworkDraft { _ in
            Issue.record("Read after cancellation")
            throw CancellationError()
        }
        let ticket = try #require(draft.beginImport())
        let pending = try #require(draft.receive(Self.file, ticket: ticket))
        draft.cancelImport()
        await pending.value
        #expect(!draft.busy)
        #expect(draft.error == nil)
        #expect(draft.change == nil)
    }

    @Test
    func rejectsLateDuplicateAndNonlocalDelivery() throws {
        let draft = ArtworkDraft { _ in
            Issue.record("Unexpected read")
            throw CancellationError()
        }
        let first = try #require(draft.beginImport())
        #expect(draft.beginImport() == nil)
        draft.cancelImport()
        let current = try #require(draft.beginImport())
        #expect(draft.receive(Self.file, ticket: first) == nil)
        #expect(draft.busy)
        let remote = try #require(URL(string: "https://example.invalid/art"))
        #expect(draft.receive(remote, ticket: current) == nil)
        #expect(draft.receive(Self.file, ticket: current) == nil)
        #expect(draft.editable && draft.error != nil)
    }

    @Test
    func manualReplacementKeepsOriginalBytesOnDecodeFailureUntilCleared() async throws {
        let original = try ArtworkOriginal(data: sampleArtwork())
        let draft = ArtworkDraft { source in
            dispatchPrecondition(condition: .notOnQueue(.main))
            if source == Self.file { return original }
            return try ArtworkOriginal(data: Data())
        }
        let read = try #require(draft.receive(Self.file, ticket: draft.beginImport()))
        await read.value
        let image = try #require(draft.preview)
        #expect(image.width == 7 && image.height == 3)
        #expect(image.bitmap.width == 7)
        let bad = URL(filePath: "/broken")
        let failed = try #require(draft.receive(bad, ticket: draft.beginImport()))
        await failed.value
        #expect(draft.preview?.bitmap === image.bitmap)
        #expect(draft.replacement?.data == original.data)
        #expect(draft.error == "Could not read this image.")
        draft.clear()
        #expect(draft.change == nil && draft.preview == nil && draft.error == nil)
    }

    @Test
    func failedReplacementAfterClearDoesNotLeaveClearArmed() async throws {
        let original = try ArtworkOriginal(data: sampleArtwork())
        let image = try await ArtworkPreview.make(original, longestEdge: 4)
        #expect(image.bitmap.width == 4 && image.width == 7)
        let draft = ArtworkDraft(current: image, hasOriginal: true) { _ in
            try ArtworkOriginal(data: Data())
        }
        draft.clear()
        #expect(draft.preview == nil && draft.canSubmit)
        let failed = try #require(draft.receive(Self.file, ticket: draft.beginImport()))
        await failed.value
        #expect(draft.preview?.bitmap === image.bitmap)
        #expect(!draft.canSubmit)
        #expect(draft.error != nil)
    }

    @Test
    func stagedClearMovesReturnToCancelButStillAllowsExplicitCommit() async throws {
        let draft = ArtworkDraft(hasOriginal: true)
        draft.clear()
        #expect(draft.cancelShortcut.key == .return && draft.cancelShortcut.modifiers.isEmpty)
        #expect(draft.applyShortcut == nil)
        let write = try #require(draft.submit { change in
            guard case .clear = change else { return nil }
            return Task { true }
        })
        let success = await write.value
        #expect(success)
    }

    @Test
    func onlyJointArtistMenuNamesTheTarget() {
        let artist = UUID()
        let album = UUID()
        let owner = ArtworkStore.Owner.portrait(artist: artist, album: album)
        let joint = ArtworkMenu(owner: owner, jointArtist: "Second Credit") {}
        #expect(joint.menuLabel == "Artist actions for Second Credit")
        #expect(joint.actionTitle == "Change Artist Photo for Second Credit…")
        #expect(joint.failureTitle == "Could not load the photo for Second Credit")
        for target in [owner, .portrait(artist: artist)] {
            let solo = ArtworkMenu(owner: target) {}
            #expect(solo.menuLabel == "Artist actions")
            #expect(solo.actionTitle == "Change Artist Photo…")
            #expect(solo.failureTitle == "Could not load the artist photo")
        }
        let cover = ArtworkMenu(owner: .cover(edition: UUID(), album: album)) {}
        #expect(cover.menuLabel == "Album actions")
        #expect(cover.actionTitle == "Change Cover…")
        #expect(cover.failureTitle == "Could not load the cover")
    }

    @Test
    func cancellingPickerAfterClearRestoresSavedState() async throws {
        let original = try ArtworkOriginal(data: sampleArtwork())
        let image = try await ArtworkPreview.make(original, longestEdge: 8)
        let draft = ArtworkDraft(current: image, hasOriginal: true)
        draft.clear()
        let ticket = try #require(draft.beginImport())
        draft.choosing = true
        #expect(!draft.canSubmit && !draft.canDismiss)
        draft.choosing = false
        draft.cancelImport()
        #expect(draft.preview?.bitmap === image.bitmap)
        #expect(draft.change == nil && !draft.canSubmit && draft.canClear)
        #expect(draft.error == nil && draft.canDismiss)
        #expect(draft.receive(Self.file, ticket: ticket) == nil)
        #expect(draft.submit { _ in Task { true } } == nil)
    }

    @Test
    func cancellingPickerRestoresUnreadableReferenceWithoutClearingIt() throws {
        let draft = ArtworkDraft(hasOriginal: true)
        draft.clear()
        _ = try #require(draft.beginImport())
        draft.cancelImport()
        #expect(draft.unavailable && draft.canClear)
        #expect(!draft.canSubmit && draft.change == nil && draft.error == nil)
    }

    @Test
    func cancellingPickerKeepsPendingReplacement() async throws {
        let original = try ArtworkOriginal(data: sampleArtwork())
        let draft = ArtworkDraft(hasOriginal: true) { _ in original }
        let pending = try #require(draft.receive(Self.file, ticket: draft.beginImport()))
        await pending.value
        let image = try #require(draft.preview)
        _ = try #require(draft.beginImport())
        draft.cancelImport()
        #expect(draft.preview?.bitmap === image.bitmap)
        #expect(draft.replacement?.data == original.data && draft.canSubmit)
        #expect(draft.cancelShortcut.key == .escape)
        #expect(draft.applyShortcut?.key == .return)
    }

    @Test
    func cancellationWhileReadingIgnoresLateSuccess() async throws {
        let original = try ArtworkOriginal(data: sampleArtwork())
        let image = try await ArtworkPreview.make(original, longestEdge: 8)
        let began = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let draft = ArtworkDraft(current: image, hasOriginal: true) { _ in
            began.continuation.finish()
            for await _ in resume.stream {}
            return original
        }
        let pending = try #require(draft.receive(Self.file, ticket: draft.beginImport()))
        for await _ in began.stream {}
        #expect(draft.busy && draft.canDismiss)
        draft.cancelImport()
        let current = try #require(draft.beginImport())
        resume.continuation.finish()
        await pending.value
        #expect(draft.busy && draft.error == nil && draft.change == nil)
        #expect(draft.preview?.bitmap === image.bitmap)
        draft.receive(nil, ticket: current)
        #expect(draft.editable)
    }

    @Test
    func missingOriginalCanBeClearedOnceAndUncertainWriteRequiresReload() async {
        let draft = ArtworkDraft(hasOriginal: true)
        #expect(draft.unavailable && draft.canClear && !draft.canSubmit)
        draft.clear()
        #expect(!draft.unavailable)
        var registered = false
        let result = draft.submit { change in
            guard case .clear = change else { return nil }
            registered = true
            return Task { false }
        }
        #expect(registered && !draft.canDismiss && draft.busy)
        #expect(draft.submit { _ in Task { true } } == nil)
        let succeeded = await result?.value
        #expect(succeeded == false && draft.error != nil && draft.canDismiss)
        #expect(!draft.canSubmit && draft.beginImport() == nil)
    }

    @Test
    func explicitSubmitUsesUnmodifiedOriginal() async throws {
        let original = try ArtworkOriginal(data: sampleArtwork())
        let draft = ArtworkDraft { _ in original }
        let pending = try #require(draft.receive(Self.file, ticket: draft.beginImport()))
        await pending.value
        let result = draft.submit { change in
            guard case let .replace(value) = change else { return nil }
            #expect(value.data == original.data)
            return Task { true }
        }
        let success = await result?.value
        #expect(success == true && !draft.editable)
    }
}

extension ArtworkDraftTests {
    @Test
    func transientSelectionFailureRetriesOnlyTheCurrentRequest() async throws {
        var requests: [Int] = []
        let result = await ArtworkRead<Int, String>.load(1, current: { 1 }, read: { key in
            requests.append(key)
            return requests.count == 1 ? nil : "verified"
        })
        #expect(requests == [1, 1])
        var read = try #require(result)
        read.retry(1)
        #expect(read.value(for: 1) == "verified")
        #expect(read.value(for: 2) == nil)
        #expect(!read.failed(for: 1))
    }

    @Test
    func persistentFailureOffersRetryWithoutAnEditableSelection() async throws {
        typealias Read = ArtworkRead<Int, String>
        var attempts = 0
        let result = await Read.load(1, current: { 1 }, read: { _ in
            attempts += 1
            return nil
        })
        var read = try #require(result)
        #expect(attempts == 2)
        #expect(read.failed(for: 1) && read.value(for: 1) == nil)
        read.retry(2)
        #expect(read.failed(for: 1) && !read.failed(for: 2))
        read.retry(1)
        #expect(!read.failed(for: 1) && read.value(for: 1) == nil)
        let retry = await Read.load(1, current: { 1 }, read: { _ in
            attempts += 1
            return "verified"
        })
        #expect(attempts == 3 && retry?.value(for: 1) == "verified")
    }

    @Test
    func obsoleteOrCancelledSelectionDoesNotRetryOrPublish() async {
        var key = 1
        var attempts = 0
        let obsolete = await ArtworkRead<Int, String>.load(1, current: { key }, read: { _ in
            attempts += 1
            key = 2
            return nil
        })
        #expect(attempts == 1 && obsolete == nil)
        let task = Task {
            let result = await ArtworkRead<Int, String>.load(1, current: { 1 }, read: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return "late"
            })
            return result == nil
        }
        #expect(await task.value)
    }
}
