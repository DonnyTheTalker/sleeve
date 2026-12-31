import Foundation
import Observation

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
    private(set) var errorMessage: String?

    private let ratings: RatingStore
    private var snapshots: [Int: Snapshot] = [:]
    private var pending: Task<Void, Never>?

    init(albums: [StoredAlbum], ratings: RatingStore) {
        precondition(!albums.isEmpty)
        self.albums = albums
        self.ratings = ratings
    }

    var album: StoredAlbum { albums[selectedIndex] }
    var grade: Grade? { rating(at: selectedIndex)?.grade }
    var isBusy: Bool { pending != nil }
    var ratedCount: Int { ratedCount(at: selectedIndex) }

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
        await enqueue { await self.refresh(self.albums.indices) }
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
            guard rating(at: index) != nil else { return }
            do {
                try await ratings.setAlbumGrade(grade, albumID: albums[index].id, at: .now)
            } catch {
                errorMessage = "Could not save the album grade."
                return
            }
            await refresh([index])
        }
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

    private func refresh(_ indices: some Sequence<Int>) async {
        do {
            var loaded = snapshots
            for index in indices {
                let album = albums[index]
                let rating = try await ratings.rating(for: album.id)
                loaded[index] = try Snapshot(album: album, rating: rating)
            }
            snapshots = loaded
            errorMessage = nil
        } catch {
            snapshots = [:]
            errorMessage = "Could not load ratings."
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
                let position = AlbumRating.Position(disc: track.disc, position: track.position)
                guard positions.updateValue(track, forKey: position) == nil else { throw Failure.inconsistentRating }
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
