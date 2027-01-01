import Foundation

struct ManualAlbumDraft: Equatable, Sendable {
    struct Disc: Identifiable, Equatable, Sendable {
        let id = UUID()
        var tracks = [Track(placeholder: .initial)]

        var trackCount: Int { albumTracks.count }

        fileprivate var albumTracks: ArraySlice<Track> {
            guard tracks.last?.isEmptyPlaceholder(.automatic) == true else { return tracks[...] }
            return tracks.dropLast()
        }

        mutating func advance(after id: UUID) -> UUID? {
            guard let index = tracks.firstIndex(where: { $0.id == id }),
                  !tracks[index].title.trimmed.isEmpty, tracks[index].hasValidDuration else { return nil }
            if index + 1 < tracks.count { return tracks[index + 1].id }

            let next = Track(placeholder: .automatic)
            tracks.append(next)
            return next.id
        }
    }

    enum Placeholder: Sendable { case initial, automatic }

    struct Track: Identifiable, Equatable, Sendable {
        let id = UUID()
        var title = "" {
            didSet {
                if title != oldValue { placeholder = nil }
            }
        }

        var duration = "" {
            didSet {
                if duration != oldValue { placeholder = nil }
            }
        }

        private(set) var placeholder: Placeholder?

        func isEmptyPlaceholder(_ kind: Placeholder) -> Bool {
            placeholder == kind && title.isEmpty && duration.isEmpty
        }

        fileprivate var hasValidDuration: Bool {
            let value = duration.trimmed
            return value.isEmpty || ManualAlbumDraft.durationSeconds(value) != nil
        }
    }

    var title = ""
    var year = ""
    var credits: [StoredAlbum.Artist] = []
    var discs = [Disc()]

    var hasChanges: Bool {
        guard title.isEmpty, year.isEmpty, credits.isEmpty, discs.count == 1,
              discs[0].tracks.count == 1 else { return true }
        let track = discs[0].tracks[0]
        return !track.title.isEmpty || !track.duration.isEmpty
    }

    func isDuplicate(in artists: [LibraryArtist]) -> Bool {
        let name = title.trimmed
        guard !name.isEmpty, !credits.isEmpty else { return false }
        let selected = Set(credits.map(\.id))
        return artists.contains { artist in
            guard selected.contains(artist.id) else { return false }
            return artist.albums.contains { album in
                album.title.trimmed.caseInsensitiveCompare(name) == .orderedSame &&
                    album.credits.contains { $0.id == artist.id }
            }
        }
    }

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
            disc.albumTracks.enumerated().map { index, track in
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
            let tracks = disc.albumTracks
            guard !tracks.isEmpty else { return "Add a track to disc \(number)." }
            for (index, track) in tracks.enumerated() {
                guard trackIDs.insert(track.id).inserted else {
                    return "Remove the duplicate track \(index + 1) on disc \(number)."
                }
                guard !track.title.trimmed.isEmpty else {
                    return "Enter a title for track \(index + 1) on disc \(number)."
                }
                if !track.hasValidDuration {
                    return "Use m:ss for track \(index + 1) on disc \(number) or leave the duration blank."
                }
            }
        }
        return nil
    }

    static func durationSeconds(_ duration: String) -> Int? {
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
