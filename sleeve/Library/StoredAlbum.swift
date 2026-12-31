import Foundation

struct StoredAlbum: Equatable, Sendable {
    let id: UUID
    let title: String
    let year: Int?
    let credits: [Artist]
    let edition: Edition

    struct Artist: Equatable, Sendable {
        let id: UUID
        let name: String
    }

    struct Edition: Equatable, Sendable {
        let id: UUID
        let title: String?
        let tracks: [Track]
    }

    struct Track: Equatable, Sendable {
        let disc: Int
        let position: Int
        let recording: Recording
    }

    struct Recording: Equatable, Sendable {
        let id: UUID
        let title: String
        let durationSeconds: Int?
        let credits: [Artist]
    }
}
