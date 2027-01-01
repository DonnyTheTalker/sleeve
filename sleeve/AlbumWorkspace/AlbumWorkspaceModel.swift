import Foundation
import Observation

struct TrackDropSource: Equatable {
    let albumID: UUID
    let sessionID: UUID
    let track: StoredAlbum.Track
    let grade: Grade?
}

enum TrackDropTarget: Equatable {
    case tier(Grade?)
    case before(Grade, AlbumRating.Position)
    case after(Grade, AlbumRating.Position)
}

struct AlbumTrackSection {
    let grade: Grade?
    let tracks: [StoredAlbum.Track]
}

@MainActor
@Observable
final class AlbumWorkspaceModel {
    let albums: [StoredAlbum]
    private(set) var selectedIndex = 0
    private(set) var ratedSongCount = 0

    private enum SaveTarget: Hashable {
        case album(sessionID: UUID)
        case track(sessionID: UUID, recordingID: UUID)
        case order(sessionID: UUID, grade: Grade)
    }

    private let ratings: RatingStore
    private var snapshots: [Int: Snapshot] = [:]
    private var pending: Task<Void, Never>?
    private var failedSaves: Set<SaveTarget> = []
    private var loadFailed = false

    init(albums: [StoredAlbum], ratings: RatingStore) {
        precondition(!albums.isEmpty)
        self.albums = albums
        self.ratings = ratings
    }

    var album: StoredAlbum { albums[selectedIndex] }
    var grade: Grade? { rating(at: selectedIndex)?.grade }
    var isBusy: Bool { pending != nil }
    var ratedCount: Int { ratedCount(at: selectedIndex) }

    var errorMessage: String? {
        if loadFailed { return "Could not load ratings." }
        if failedSaves.count > 1 { return "Could not save some changes." }
        switch failedSaves.first {
        case .album: return "Could not save the album grade."
        case .track: return "Could not save the track grade."
        case .order: return "Could not save the track order."
        case nil: return nil
        }
    }

    var sections: [AlbumTrackSection] {
        let grades: [Grade?] = [.tierS, .tierA, .tierB, .tierC, .tierD, nil]
        let tracks = snapshots[selectedIndex]?.tracks
        return grades.map { AlbumTrackSection(grade: $0, tracks: tracks?[$0] ?? []) }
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
            await refresh(albums.indices)
            if !loadFailed { failedSaves.removeAll() }
        }
    }

    func select(_ index: Int) async {
        guard albums.indices.contains(index) else { return }
        selectedIndex = index
        if let pending {
            await pending.value
        } else {
            await load()
        }
    }

    func setGrade(_ grade: Grade?) async {
        let index = selectedIndex
        await enqueue { [self] in
            guard let rating = rating(at: index) else { return }
            let target = SaveTarget.album(sessionID: rating.sessionID)
            do {
                try await ratings.setAlbumGrade(grade, albumID: albums[index].id, at: .now)
            } catch {
                failedSaves.insert(target)
                return
            }
            await refresh([index], afterSaving: target)
        }
    }

    func setTrackGrade(_ grade: Grade?, for track: StoredAlbum.Track, albumID: UUID) async {
        let index = selectedIndex
        guard album.id == albumID, let source = dropSource(for: track) else { return }
        await enqueue { [self] in
            guard rating(at: index)?.sessionID == source.sessionID else { return }
            await saveGrade(grade, for: source)
        }
    }

    func dropSource(for track: StoredAlbum.Track) -> TrackDropSource? {
        guard let snapshot = snapshots[selectedIndex],
              let section = snapshot.tracks.first(where: { $0.value.contains(track) }) else { return nil }
        return TrackDropSource(albumID: album.id, sessionID: snapshot.rating.sessionID,
                               track: track, grade: section.key)
    }

    func drop(_ source: TrackDropSource, on target: TrackDropTarget) async {
        guard resolve(source, on: target) != nil else { return }
        await enqueue { [self] in
            // A preceding save may have moved either row or shifted the insertion gap.
            guard let edit = resolve(source, on: target), let expected = rating(at: selectedIndex) else { return }
            switch edit {
            case let .grade(grade, insertionIndex):
                await saveGrade(grade, for: source, insertionIndex: insertionIndex, expected: expected)
            case let .order(grade, positions):
                let index = selectedIndex
                let save = SaveTarget.order(sessionID: source.sessionID, grade: grade)
                do {
                    try await ratings.setOrder(positions, for: grade, albumID: source.albumID, expected: expected)
                } catch is RatingStore.StaleRating {
                    await refresh(albums.indices)
                    return
                } catch {
                    failedSaves.insert(save)
                    return
                }
                await refresh([index], afterSaving: save)
            }
        }
    }

    private enum TrackEdit {
        case grade(Grade?, insertionIndex: Int?)
        case order(Grade, [AlbumRating.Position])
    }

    private func resolve(_ source: TrackDropSource, on target: TrackDropTarget) -> TrackEdit? {
        guard dropSource(for: source.track) == source else { return nil }
        switch target {
        case let .tier(grade):
            return grade == source.grade ? nil : .grade(grade, insertionIndex: nil)
        case let .before(grade, anchor), let .after(grade, anchor):
            guard var positions = snapshots[selectedIndex]?.tracks[grade]?.map(\.slot),
                  let row = positions.firstIndex(of: anchor) else { return nil }
            let gap = target == .before(grade, anchor) ? row : row + 1
            guard grade == source.grade else { return .grade(grade, insertionIndex: gap) }
            guard let from = positions.firstIndex(of: source.track.slot) else { return nil }
            let destination = from < gap ? gap - 1 : gap
            guard from != destination else { return nil }
            positions.remove(at: from)
            positions.insert(source.track.slot, at: destination)
            return .order(grade, positions)
        }
    }

    private func saveGrade(
        _ grade: Grade?,
        for source: TrackDropSource,
        insertionIndex: Int? = nil,
        expected: AlbumRating? = nil
    ) async {
        let recordingID = source.track.recording.id
        let target = SaveTarget.track(sessionID: source.sessionID, recordingID: recordingID)
        do {
            try await ratings.setRecordingGrade(grade, recordingID: recordingID, albumID: source.albumID,
                                                insertionIndex: insertionIndex, expected: expected, at: .now)
        } catch is RatingStore.StaleRating {
            await refresh(albums.indices)
            return
        } catch {
            failedSaves.insert(target)
            return
        }
        let linked = albums.indices.filter { index in
            albums[index].edition.tracks.contains { $0.recording.id == recordingID }
        }
        await refresh(linked, afterSaving: target)
    }

    /// Main-actor calls can interleave while the store is reading or writing.
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) async {
        let previous = pending
        let task = Task {
            await previous?.value
            await operation()
        }
        pending = task
        await task.value
        if pending == task { pending = nil }
    }

    private func refresh(_ indices: some Sequence<Int>, afterSaving target: SaveTarget? = nil) async {
        do {
            var loaded = snapshots
            for index in indices {
                let album = albums[index]
                let rating = try await ratings.rating(for: album.id)
                loaded[index] = try Snapshot(album: album, rating: rating)
            }
            snapshots = loaded
            loadFailed = false
            if let target { failedSaves.remove(target) }
        } catch {
            snapshots = [:]
            loadFailed = true
        }
        let tracks = snapshots.values.lazy.flatMap(\.rating.tracks)
        ratedSongCount = Set(tracks.filter { $0.grade != nil }.map(\.recordingID)).count
    }

    private enum Failure: Error { case inconsistentRating }

    private struct Snapshot {
        let rating: AlbumRating
        let tracks: [Grade?: [StoredAlbum.Track]]

        init(album: StoredAlbum, rating: AlbumRating?) throws {
            guard let rating else { throw Failure.inconsistentRating }
            var positions: [AlbumRating.Position: StoredAlbum.Track] = [:]
            for track in album.edition.tracks {
                guard positions.updateValue(track, forKey: track.slot) == nil else { throw Failure.inconsistentRating }
            }
            var grouped: [Grade?: [StoredAlbum.Track]] = [:]
            for slot in rating.tracks {
                let position = AlbumRating.Position(disc: slot.disc, position: slot.position)
                guard let track = positions.removeValue(forKey: position), track.recording.id == slot.recordingID else {
                    throw Failure.inconsistentRating
                }
                grouped[slot.grade, default: []].append(track)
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
