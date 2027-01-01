import Foundation

enum Score: String, Sendable {
    case tierS = "S"
    case tierA = "A"
    case tierB = "B"
    case tierC = "C"
    case tierD = "D"
}

struct AlbumRating: Equatable, Sendable {
    let sessionID: UUID
    let startedAt: Date?
    let score: Score?
    let tracks: [Track]

    struct Track: Equatable, Sendable {
        let disc: Int
        let position: Int
        let recordingID: UUID
        let score: Score?
    }

    struct Position: Hashable, Sendable {
        let disc: Int
        let position: Int
    }
}
