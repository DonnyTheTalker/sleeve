import Foundation

/// A single album is removed for all of its artists. Repeated positions are not separate losses.
struct AlbumRemovalImpact: Sendable {
    let removedRecordings: Set<UUID>
    let removedScoreCount: Int
    let retainedRecordingCount: Int
    let retainedJointAlbumCount: Int

    init(
        albumID: UUID, albumScored: Bool, scoredRecordings: Set<UUID>,
        tracks: [(album: UUID, recording: UUID)],
        albumCredits: [(album: UUID, artist: UUID)]
    ) {
        let recordings = Set(tracks.filter { $0.album == albumID }.map(\.recording))
        let elsewhere = Set(tracks.filter { $0.album != albumID }.map(\.recording))
        let lost = recordings.subtracting(elsewhere)
        removedRecordings = lost
        retainedRecordingCount = recordings.count - lost.count
        removedScoreCount = lost.intersection(scoredRecordings).count + (albumScored ? 1 : 0)

        let credited = Set(albumCredits.filter { $0.album == albumID }.map(\.artist))
        let remaining = albumCredits.filter { $0.album != albumID }
        let groups = Dictionary(grouping: remaining, by: \.album)
        retainedJointAlbumCount = groups.values.count { credits in
            let artists = Set(credits.map(\.artist))
            return artists.count > 1 && !artists.isDisjoint(with: credited)
        }
    }
}
