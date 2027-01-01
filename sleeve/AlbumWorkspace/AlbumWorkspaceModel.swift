import Foundation
import Observation

struct TrackDropSource: Equatable {
    let albumID: UUID
    let sessionID: UUID
    let track: StoredAlbum.Track
    let score: Score?
}

enum TrackDropTarget: Equatable {
    case tier(Score?)
    case before(Score, AlbumRating.Position)
    case after(Score, AlbumRating.Position)
}

struct AlbumTrackSection {
    let score: Score?
    let tracks: [StoredAlbum.Track]
}

@MainActor
@Observable
final class AlbumWorkspaceModel {
    struct SaveScope {
        let begin: @MainActor () -> Bool
        let end: @MainActor (String?) -> Void
    }

    let albums: [StoredAlbum]
    private(set) var selectedIndex = 0
    private(set) var ratedSongCount = 0

    private enum SaveTarget: Hashable {
        case album(sessionID: UUID)
        case track(sessionID: UUID, recordingID: UUID)
        case order(sessionID: UUID, score: Score)
    }

    private let ratings: RatingStore
    private let saves: SaveScope?
    private var snapshots: [Int: Snapshot] = [:]
    private var pending: (id: UUID, task: Task<Void, Never>)?
    private var failedSaves: Set<SaveTarget> = []
    private var loadFailed = false

    init(albums: [StoredAlbum], ratings: RatingStore, saves: SaveScope? = nil) {
        precondition(!albums.isEmpty)
        self.albums = albums
        self.ratings = ratings
        self.saves = saves
    }

    var album: StoredAlbum { albums[selectedIndex] }
    var score: Score? { rating(at: selectedIndex)?.score }
    var isBusy: Bool { pending != nil }
    var ratedCount: Int { ratedCount(at: selectedIndex) }

    var errorMessage: String? {
        if loadFailed { return "Could not load ratings." }
        if failedSaves.count > 1 { return "Could not save some changes." }
        switch failedSaves.first {
        case .album: return "Could not save the album score."
        case .track: return "Could not save the track score."
        case .order: return "Could not save the track order."
        case nil: return nil
        }
    }

    var sections: [AlbumTrackSection] {
        let scores: [Score?] = [.tierS, .tierA, .tierB, .tierC, .tierD, nil]
        let tracks = snapshots[selectedIndex]?.tracks
        return scores.map { AlbumTrackSection(score: $0, tracks: tracks?[$0] ?? []) }
    }

    func rating(at index: Int) -> AlbumRating? {
        snapshots[index]?.rating
    }

    func ratedCount(at index: Int) -> Int {
        guard let snapshot = snapshots[index] else { return 0 }
        return snapshot.rating.tracks.count - (snapshot.tracks[nil]?.count ?? 0)
    }

    func load() async {
        await enqueue { [self] in
            await refresh()
            if !loadFailed { failedSaves.removeAll() }
        }.value
    }

    func select(_ index: Int) async {
        guard albums.indices.contains(index) else { return }
        selectedIndex = index
        if let pending {
            await pending.task.value
        } else {
            await load()
        }
    }

    func setScore(_ score: Score?) async {
        await submitScore(score)?.value
    }

    @discardableResult
    func submitScore(_ score: Score?) -> Task<Void, Never>? {
        let index = selectedIndex
        return save { [self] in
            guard let rating = rating(at: index) else { return nil }
            let target = SaveTarget.album(sessionID: rating.sessionID)
            do {
                try await ratings.setAlbumScore(score, albumID: albums[index].id, at: .now)
            } catch {
                return target
            }
            await refresh(afterSaving: target)
            return nil
        }
    }

    func setTrackScore(_ score: Score?, for track: StoredAlbum.Track, albumID: UUID) async {
        await submitTrackScore(score, for: track, albumID: albumID)?.value
    }

    @discardableResult
    func submitTrackScore(_ score: Score?, for track: StoredAlbum.Track, albumID: UUID) -> Task<Void, Never>? {
        let index = selectedIndex
        guard album.id == albumID, let source = dropSource(for: track) else { return nil }
        return save { [self] in
            guard rating(at: index)?.sessionID == source.sessionID else { return nil }
            return await saveScore(score, for: source)
        }
    }

    func dropSource(for track: StoredAlbum.Track) -> TrackDropSource? {
        guard let snapshot = snapshots[selectedIndex],
              let section = snapshot.tracks.first(where: { $0.value.contains(track) }) else { return nil }
        return TrackDropSource(albumID: album.id, sessionID: snapshot.rating.sessionID,
                               track: track, score: section.key)
    }

    func drop(_ source: TrackDropSource, on target: TrackDropTarget) async {
        await submitDrop(source, on: target)?.value
    }

    @discardableResult
    func submitDrop(_ source: TrackDropSource, on target: TrackDropTarget) -> Task<Void, Never>? {
        guard resolve(source, on: target) != nil else { return nil }
        return save { [self] in
            // A preceding save may have moved either row or shifted the insertion gap.
            guard let edit = resolve(source, on: target), let expected = rating(at: selectedIndex) else { return nil }
            switch edit {
            case let .score(score, insertionIndex):
                return await saveScore(score, for: source, insertionIndex: insertionIndex, expected: expected)
            case let .order(score, positions):
                let save = SaveTarget.order(sessionID: source.sessionID, score: score)
                do {
                    try await ratings.setOrder(positions, for: score, albumID: source.albumID, expected: expected)
                } catch is RatingStore.StaleRating {
                    await refresh()
                    return nil
                } catch {
                    return save
                }
                await refresh(afterSaving: save)
                return nil
            }
        }
    }

    private enum TrackEdit {
        case score(Score?, insertionIndex: Int?)
        case order(Score, [AlbumRating.Position])
    }

    private func resolve(_ source: TrackDropSource, on target: TrackDropTarget) -> TrackEdit? {
        guard dropSource(for: source.track) == source else { return nil }
        switch target {
        case let .tier(score):
            return score == source.score ? nil : .score(score, insertionIndex: nil)
        case let .before(score, anchor), let .after(score, anchor):
            guard var positions = snapshots[selectedIndex]?.tracks[score]?.map(\.slot),
                  let row = positions.firstIndex(of: anchor) else { return nil }
            let gap = target == .before(score, anchor) ? row : row + 1
            guard score == source.score else { return .score(score, insertionIndex: gap) }
            guard let from = positions.firstIndex(of: source.track.slot) else { return nil }
            let destination = from < gap ? gap - 1 : gap
            guard from != destination else { return nil }
            positions.remove(at: from)
            positions.insert(source.track.slot, at: destination)
            return .order(score, positions)
        }
    }

    private func saveScore(
        _ score: Score?,
        for source: TrackDropSource,
        insertionIndex: Int? = nil,
        expected: AlbumRating? = nil
    ) async -> SaveTarget? {
        let recordingID = source.track.recording.id
        let target = SaveTarget.track(sessionID: source.sessionID, recordingID: recordingID)
        do {
            try await ratings.setRecordingScore(score, recordingID: recordingID, albumID: source.albumID,
                                                insertionIndex: insertionIndex, expected: expected, at: .now)
        } catch is RatingStore.StaleRating {
            await refresh()
            return nil
        } catch {
            return target
        }
        await refresh(afterSaving: target)
        return nil
    }

    /// Register before the input handler returns, even if Quit is the very next event.
    private func save(_ operation: @escaping @MainActor () async -> SaveTarget?) -> Task<Void, Never>? {
        guard saves?.begin() != false else { return nil }
        return enqueue { [self] in
            let failure = await operation()
            if let failure { failedSaves.insert(failure) }
            saves?.end(failure != nil || loadFailed ? errorMessage : nil)
        }
    }

    /// Main-actor calls can interleave while the store is reading or writing.
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = pending?.task
        let id = UUID()
        let task = Task {
            await previous?.value
            await operation()
            if pending?.id == id { pending = nil }
        }
        pending = (id, task)
        return task
    }

    private func refresh(afterSaving target: SaveTarget? = nil) async {
        do {
            let current = try await ratings.snapshot(for: albums.map(\.id))
            var loaded: [Int: Snapshot] = [:]
            for (index, album) in albums.enumerated() {
                loaded[index] = try Snapshot(album: album, rating: current[album.id])
            }
            snapshots = loaded
            loadFailed = false
            if let target { failedSaves.remove(target) }
        } catch {
            snapshots = [:]
            loadFailed = true
        }
        let tracks = snapshots.values.lazy.flatMap(\.rating.tracks)
        ratedSongCount = Set(tracks.filter { $0.score != nil }.map(\.recordingID)).count
    }

    private enum Failure: Error { case inconsistentRating }

    private struct Snapshot {
        let rating: AlbumRating
        let tracks: [Score?: [StoredAlbum.Track]]

        init(album: StoredAlbum, rating: AlbumRating?) throws {
            guard let rating else { throw Failure.inconsistentRating }
            var positions: [AlbumRating.Position: StoredAlbum.Track] = [:]
            for track in album.edition.tracks {
                guard positions.updateValue(track, forKey: track.slot) == nil else { throw Failure.inconsistentRating }
            }
            var grouped: [Score?: [StoredAlbum.Track]] = [:]
            for slot in rating.tracks {
                let position = AlbumRating.Position(disc: slot.disc, position: slot.position)
                guard let track = positions.removeValue(forKey: position), track.recording.id == slot.recordingID else {
                    throw Failure.inconsistentRating
                }
                grouped[slot.score, default: []].append(track)
            }
            guard positions.isEmpty else { throw Failure.inconsistentRating }
            self.rating = rating
            tracks = grouped
        }
    }
}

extension StoredAlbum.Track {
    var slot: AlbumRating.Position { .init(disc: disc, position: position) }
}
