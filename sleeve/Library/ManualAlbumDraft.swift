import Foundation

struct ManualAlbumDraft: Equatable, Sendable {
    struct Disc: Identifiable, Equatable, Sendable {
        let id = UUID()
        var tracks = [Track()]
    }

    struct Track: Identifiable, Equatable, Sendable {
        let id = UUID()
        var title = ""
        var duration = ""
    }

    var title = ""
    var year = ""
    var credits: [StoredAlbum.Artist] = []
    var discs = [Disc()]

    var validationError: String? {
        guard !title.trimmed.isEmpty else { return "Enter an album title." }
        let value = year.trimmed
        if !value.isEmpty {
            guard value.allSatisfy(\.isNumber), let number = Int(value), (1 ... 9999).contains(number) else {
                return "Enter a year from 1 to 9999 or leave it blank."
            }
        }
        guard !credits.isEmpty else { return "Choose or create an artist." }
        guard credits.allSatisfy({ !$0.name.trimmed.isEmpty }) else { return "Enter an artist name." }
        guard Set(credits.map(\.id)).count == credits.count else { return "Choose each artist only once." }
        return trackValidationError
    }

    func makeAlbum() throws -> StoredAlbum {
        if let validationError { throw ValidationError(errorDescription: validationError) }
        let tracks = discs.enumerated().flatMap { discIndex, disc in
            disc.tracks.enumerated().map { index, track in
                let recording = StoredAlbum.Recording(
                    id: UUID(), title: track.title.trimmed,
                    durationSeconds: Self.durationSeconds(track.duration.trimmed), credits: credits
                )
                return StoredAlbum.Track(disc: discIndex + 1, position: index + 1, recording: recording)
            }
        }
        return StoredAlbum(id: UUID(), title: title.trimmed, year: Int(year.trimmed), credits: credits,
                           edition: .init(id: UUID(), title: nil, tracks: tracks))
    }

    private struct ValidationError: LocalizedError {
        let errorDescription: String?
    }

    private var trackValidationError: String? {
        guard !discs.isEmpty else { return "Add a disc." }
        var discIDs = Set<UUID>()
        var trackIDs = Set<UUID>()
        for (discIndex, disc) in discs.enumerated() {
            let number = discIndex + 1
            guard discIDs.insert(disc.id).inserted else { return "Remove the duplicate disc \(number)." }
            guard !disc.tracks.isEmpty else { return "Add a track to disc \(number)." }
            for (index, track) in disc.tracks.enumerated() {
                guard trackIDs.insert(track.id).inserted else {
                    return "Remove the duplicate track \(index + 1) on disc \(number)."
                }
                guard !track.title.trimmed.isEmpty else {
                    return "Enter a title for track \(index + 1) on disc \(number)."
                }
                let duration = track.duration.trimmed
                if !duration.isEmpty, Self.durationSeconds(duration) == nil {
                    return "Use m:ss for track \(index + 1) on disc \(number) or leave the duration blank."
                }
            }
        }
        return nil
    }

    private static func durationSeconds(_ duration: String) -> Int? {
        let parts = duration.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 2,
              parts[0].allSatisfy(\.isNumber), parts[1].allSatisfy(\.isNumber),
              let minutes = Int(parts[0]), let seconds = Int(parts[1]), seconds < 60,
              minutes <= (Int.max - seconds) / 60 else { return nil }
        return minutes * 60 + seconds
    }
}

private extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
