import CryptoKit
import Foundation
import GRDB
@testable import sleeve
import Testing

final class LibraryV1Tests {
    private let files = FileManager.default
    private let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
    private let library: LibraryPackage.Descriptor
    private let album: StoredAlbum
    private let artist = StoredAlbum.Artist(id: UUID(), name: "Circuit")
    private let recording = StoredAlbum.Recording(id: UUID(), title: "Loop", durationSeconds: 30, credits: [])

    init() async throws {
        let track = StoredAlbum.Track(disc: 1, position: 1, recording: recording)
        album = StoredAlbum(id: UUID(), title: "Side", year: 2001, credits: [artist],
                            edition: .init(id: UUID(), title: nil, tracks: [track]))
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        let package = root.appending(component: "Source.library", directoryHint: .isDirectory)
        try await LibraryPackage.create(at: package)
        library = try await LibraryPackage.open(at: package)
    }

    deinit { try? files.removeItem(at: root) }

    @Test
    func freshPackageMatchesVersionOne() async throws {
        let entries = try files.contentsOfDirectory(atPath: library.url.path)
        #expect(entries.sorted() == ["Backups", "Covers", "Portraits", "library.sqlite"])
        for name in ["Backups", "Covers", "Portraits"] {
            #expect(try files.contentsOfDirectory(atPath: library.url.appending(component: name).path).isEmpty)
        }
        let queue = try await LibraryPackage.session(for: library, access: .init {}).writer
        try await queue.read { [library] database in
            // Exact UTF-8 DDL, binary sorted and NUL-separated. Version changes need a new baseline, not a rehash.
            let sql = try String.fetchAll(database, sql: """
            SELECT coalesce(sql, '') FROM sqlite_schema ORDER BY sql COLLATE BINARY
            """)
            #expect(sql.count == 22)
            let digest = SHA256.hash(data: Data(sql.joined(separator: "\0").utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            #expect(hex == "ccadbccdc0726c8d65fe93f58a60a65d4a20395ac63aac8a0a2e08f307effd17")

            let ids = try String.fetchAll(database, sql: """
            SELECT hex(library_id) FROM library_metadata
            WHERE singleton = 1 AND schema_version = 1 AND package_version = 1
              AND grade_change_version = 1 AND rating_snapshot_version = 1
            """)
            #expect(ids == [library.id.uuidString.replacingOccurrences(of: "-", with: "")])
        }
        try queue.close()
    }

    @Test
    func storedScoresAndChangeRecordsUseVersionOneEncodings() async throws {
        let queue = try await LibraryPackage.session(for: library, access: .init {}).writer
        try await AlbumStore(writer: queue).insert(album)
        let ratings = RatingStore(writer: queue)
        let steps: [(Score?, String?)] = [(.tierS, "S"), (.tierA, "A"), (.tierB, "B"),
                                          (.tierC, "C"), (.tierD, "D"), (nil, nil)]
        for (index, step) in steps.enumerated() {
            let (score, code) = step
            let time = Date(timeIntervalSince1970: 100.125 + Double(index))
            try await ratings.setAlbumScore(score, albumID: album.id, at: time)
            try await ratings.setRecordingScore(score, recordingID: recording.id, albumID: album.id, at: time)
            let previous = index == 0 ? nil : steps[index - 1].1
            try await queue.read { [recording] database in
                let current = try String.fetchAll(database, sql: "SELECT grade FROM recording_grade")
                #expect(current == [code].compactMap { $0 })
                let session = try Bool.fetchOne(database, sql: """
                SELECT grade IS ? AND started_at = 100.125 FROM rating_session
                """, arguments: [code])
                #expect(session == true)
                let changes = try Bool.fetchAll(database, sql: """
                SELECT recording_id IS NOT NULL FROM grade_change
                WHERE format_version = 1 AND changed_at = ? AND old_grade IS ? AND new_grade IS ?
                  AND session_id = (SELECT id FROM rating_session)
                  AND (recording_id IS NULL OR recording_id = ?)
                ORDER BY id
                """, arguments: [time.timeIntervalSince1970, previous, code, recording.id])
                #expect(changes == [false, true])
            }
        }
        try await queue.read { database in
            let actions = try Bool.fetchOne(database, sql: """
            SELECT count(*) = 12 AND count(DISTINCT action_id) = 12 FROM grade_change
            """)
            #expect(actions == true)
        }
        try queue.close()
        #expect(try await LibraryPackage.open(at: library.url) == library)
    }

    @Test
    func titlesAndOriginalFilesTravelWithThePackage() async throws {
        let session = try await LibraryPackage.session(for: library, access: .init {})
        let cover = try sampleArtwork()
        let portrait = try sampleArtwork(0.9)
        try await session.artwork.insert(album, cover: ArtworkOriginal(data: cover))
        let artistOwner = ArtworkStore.Owner.portrait(artist: artist.id)
        let empty = try await session.artwork.selection(for: artistOwner)
        try await session.artwork.replace(empty, with: ArtworkOriginal(data: portrait))
        let store = AlbumStore(writer: session.writer)
        let displayed = try #require(try await store.album(id: album.id))
        try await store.saveTitle("Side B", replacing: store.title(for: displayed))
        let renamed = try #require(try await store.album(id: album.id))
        let track = try #require(renamed.edition.tracks.first)
        try await store.saveTitle("Outro", replacing: store.title(for: renamed, track: track))
        try session.writer.close()

        let moved = root.appending(component: "Moved.library", directoryHint: .isDirectory)
        try files.moveItem(at: library.url, to: moved)
        let opened = try await LibraryPackage.open(at: moved)
        #expect(opened.id == library.id)
        let reopened = try await LibraryPackage.session(for: opened, access: .init {})
        try await reopened.writer.read { database in
            let titles = try Bool.fetchOne(database, sql: """
            SELECT album.title = 'Side' AND album.local_title = 'Side B'
               AND recording.title = 'Loop' AND recording.local_title = 'Outro'
            FROM album CROSS JOIN recording
            """)
            #expect(titles == true)
        }
        let coverOwner = ArtworkStore.Owner.cover(edition: album.edition.id, album: album.id)
        let images = [("Covers", "edition_cover", coverOwner, album.edition.id, cover),
                      ("Portraits", "artist_portrait", artistOwner, artist.id, portrait)]
        for (folder, table, owner, identifier, data) in images {
            let revision = try await reopened.writer.read { database in
                try UUID.fetchOne(database, sql: """
                SELECT revision FROM \(table) WHERE owner_id = ? AND digest = ?
                """, arguments: [identifier, Data(SHA256.hash(data: data))])
            }
            let name = try #require(revision).uuidString
            let directory = moved.appending(component: folder)
            #expect(try files.contentsOfDirectory(atPath: directory.path) == [name])
            #expect(try Data(contentsOf: directory.appending(component: name)) == data)
            let saved = try await reopened.artwork.selection(for: owner)
            #expect(try await reopened.artwork.original(for: saved)?.data == data)
        }
        try reopened.writer.close()
    }
}
