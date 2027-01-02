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
        let originalTitle: String
        let title: String
        let durationSeconds: Int?
        let credits: [Artist]

        init(id: UUID, title: String, durationSeconds: Int?, credits: [Artist], localTitle: String? = nil) {
            self.id = id
            originalTitle = title
            self.title = localTitle ?? title
            self.durationSeconds = durationSeconds
            self.credits = credits
        }
    }
}
