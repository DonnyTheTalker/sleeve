#if DEBUG
    import GRDB
    import SwiftUI

    struct AlbumWorkspaceDemo: View {
        @State private var fixture: Result<DemoLibrary, Error>?

        var body: some View {
            switch fixture {
            case let .success(library):
                AlbumWorkspaceView(model: library.model, cover: { library.covers[$0] }, portrait: library.portrait)
            case .failure:
                Text("Could not prepare the demo library.")
            case nil:
                ProgressView().task {
                    do {
                        fixture = try await .success(DemoLibrary())
                    } catch {
                        fixture = .failure(error)
                    }
                }
            }
        }
    }

    private struct DemoLibrary {
        let model: AlbumWorkspaceModel
        let covers: [Image?]
        let portrait: Image?

        init() async throws {
            let queue = try DatabaseQueue()
            try await queue.write { database in
                for statement in AlbumSchema.statements + RatingSchema.statements {
                    try database.execute(sql: statement)
                }
            }
            let albums = Self.albums()
            let store = AlbumStore(writer: queue)
            for album in albums {
                try await store.insert(album)
            }
            let ratings = RatingStore(writer: queue)
            let second = albums[1]
            let date = Date()
            try await ratings.setAlbumGrade(.tierB, albumID: second.id, at: date)
            let grades: [Grade] = [.tierS, .tierA, .tierB, .tierD]
            for (track, grade) in zip(second.edition.tracks, grades) {
                try await ratings.setRecordingGrade(
                    grade, recordingID: track.recording.id, albumID: second.id, at: date
                )
            }
            model = await AlbumWorkspaceModel(albums: albums, ratings: ratings)
            covers = [DemoArtwork.tide.image, DemoArtwork.ferries.image]
            portrait = DemoArtwork.portrait.image
        }

        private static func albums() -> [StoredAlbum] {
            let credits = [StoredAlbum.Artist(id: UUID(), name: "Glass Meridian")]
            func recording(_ title: String) -> StoredAlbum.Recording {
                .init(id: UUID(), title: title, durationSeconds: nil, credits: credits)
            }
            func album(_ title: String, year: Int?, discs: [[StoredAlbum.Recording]]) -> StoredAlbum {
                let tracks = discs.enumerated().flatMap { disc, recordings in
                    recordings.enumerated().map { index, recording in
                        StoredAlbum.Track(disc: disc + 1, position: index + 1, recording: recording)
                    }
                }
                return StoredAlbum(id: UUID(), title: title, year: year, credits: credits,
                                   edition: .init(id: UUID(), title: nil, tracks: tracks))
            }

            let tide = ["Pale Sound", "June Glass", "Split Level", "Blue Quay", "Salt Index"].map(recording)
            let signal = recording("North Signal")
            let first = [signal] + ["Under the Cranes", "Open Channel", "Night Mooring",
                                    "The Distance Between the Lighthouse and the Last Light on the Shore",
                                    "Wash Line", "Static Buoy", "Out of Soundings", "Leeward", "Passenger Deck",
                                    "Tin Roof", "Offing"].map(recording)
            let second = [signal] + ["Cable House", "West Basin", "Quiet Cargo", "Channel Markers", "Low Bell",
                                     "The Other Side of Rain", "Folding Maps", "Lantern Room", "Dock Glass",
                                     "Lightship", "Terminal Violet"].map(recording)
            let ferries = "Where the Last Ferries Disappear Beyond the Breakwater"
            return [album("Tidal Print", year: 2016, discs: [tide]), album(ferries, year: nil, discs: [first, second])]
        }
    }
#endif
