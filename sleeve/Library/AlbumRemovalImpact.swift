import Foundation

/// A recording shared only inside the selection is lost once, even across several albums.
struct AlbumRemovalImpact: Sendable {
    let removedRecordings: Set<UUID>
    let removedArtistID: UUID?
    let removedScoreCount: Int
    let retainedRecordingCount: Int
    let retainedJointAlbumCount: Int

    init(
        albumIDs: Set<UUID>, selectedArtistID: UUID?, scoredAlbumCount: Int, scoredRecordings: Set<UUID>,
        tracks: [(album: UUID, recording: UUID)],
        albumCredits: [(album: UUID, artist: UUID)],
        recordingCredits: [(recording: UUID, artist: UUID)]
    ) {
        let recordings = Set(tracks.filter { albumIDs.contains($0.album) }.map(\.recording))
        let elsewhere = Set(tracks.filter { !albumIDs.contains($0.album) }.map(\.recording))
        let lost = recordings.subtracting(elsewhere)
        removedRecordings = lost
        retainedRecordingCount = recordings.count - lost.count
        removedScoreCount = lost.intersection(scoredRecordings).count + scoredAlbumCount

        let credited = Set(albumCredits.filter { albumIDs.contains($0.album) }.map(\.artist))
        let remaining = albumCredits.filter { !albumIDs.contains($0.album) }
        // Losing a final credit never selects an artist for deletion.
        removedArtistID = selectedArtistID.flatMap { artist in
            let hasAlbum = remaining.contains { $0.artist == artist }
            let hasRecording = recordingCredits.contains { $0.artist == artist && !lost.contains($0.recording) }
            return hasAlbum || hasRecording ? nil : artist
        }

        let groups = Dictionary(grouping: remaining, by: \.album)
        retainedJointAlbumCount = groups.values.count { credits in
            let artists = Set(credits.map(\.artist))
            return artists.count > 1 && !artists.isDisjoint(with: credited)
        }
    }
}
