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

    private enum SaveTarget: Hashable {
        case album(sessionID: UUID)
        case track(sessionID: UUID, recordingID: UUID)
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
        if failedSaves.count > 1 { return "Could not save some grades." }
        switch failedSaves.first {
        case .album: return "Could not save the album grade."
        case .track: return "Could not save the track grade."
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
        guard album.id == albumID, album.edition.tracks.contains(track),
              let sessionID = rating(at: index)?.sessionID else { return }
        let recordingID = track.recording.id
        await enqueue { [self] in
            guard rating(at: index)?.sessionID == sessionID else { return }
            let target = SaveTarget.track(sessionID: sessionID, recordingID: recordingID)
            do {
                try await ratings.setRecordingGrade(grade, recordingID: recordingID, albumID: albumID, at: .now)
            } catch {
                failedSaves.insert(target)
                return
            }
            let linked = albums.indices.filter { index in
                albums[index].edition.tracks.contains { $0.recording.id == recordingID }
            }
            await refresh(linked, afterSaving: target)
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
            if let target {
                failedSaves.remove(target)
            } else {
                failedSaves.removeAll()
            }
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
