import Foundation
import GRDB

extension AlbumStore {
    fileprivate struct TitleTarget: Sendable {
        let album: StoredAlbum
        let track: StoredAlbum.Track?

        var table: String { track == nil ? "album" : "recording" }
        var id: UUID { track?.recording.id ?? album.id }

        func validate(in database: Database) throws {
            guard let current = try AlbumStore.album(id: album.id, in: database),
                  current.edition.id == album.edition.id, current.credits == album.credits,
                  current.title.utf8.elementsEqual(album.title.utf8) else { throw TitleError.stale }
            if let track, !current.edition.tracks.contains(track) { throw TitleError.stale }
        }
    }

    struct SavedTitle: Sendable {
        let original: String
        let current: String
        var affectedAlbumCount: Int { albums.count }

        fileprivate let target: TitleTarget
        fileprivate weak var writer: (any DatabaseWriter)?
        fileprivate let albums: Set<UUID>
    }

    enum TitleError: Error, Equatable {
        case blank
        case missingTarget
        case stale
    }

    func title(for album: StoredAlbum, track: StoredAlbum.Track? = nil) async throws -> SavedTitle {
        let target = TitleTarget(album: album, track: track)
        return try await writer.read { try title(for: target, in: $0) }
    }

    func saveTitle(_ title: String, replacing expected: SavedTitle) async throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TitleError.blank }
        guard expected.writer === writer else { throw TitleError.stale }
        try await writer.write { database in
            let target = expected.target
            let saved = try self.title(for: target, in: database)
            guard saved.albums == expected.albums,
                  saved.original.utf8.elementsEqual(expected.original.utf8),
                  saved.current.utf8.elementsEqual(expected.current.utf8) else { throw TitleError.stale }
            guard !title.utf8.elementsEqual(saved.current.utf8) else { return }
            // Restoring the original removes the override; it never replaces the source title.
            try database.execute(sql: """
            UPDATE \(target.table) SET local_title = nullif(?, title) WHERE id = ?
            """, arguments: [title, target.id])
        }
    }

    private func title(for target: TitleTarget, in database: Database) throws -> SavedTitle {
        let row = try Row.fetchOne(database, sql: """
        SELECT title, coalesce(local_title, title) AS current_title FROM \(target.table) WHERE id = ?
        """, arguments: [target.id])
        guard let row else { throw TitleError.missingTarget }
        try target.validate(in: database)
        let albums: Set<UUID> = if let track = target.track {
            try UUID.fetchSet(database, sql: """
            SELECT DISTINCT album_id FROM track JOIN edition ON edition.id = track.edition_id
            WHERE recording_id = ?
            """, arguments: [track.recording.id])
        } else {
            [target.album.id]
        }
        return try SavedTitle(original: row.decode(forColumn: "title"), current: row.decode(forColumn: "current_title"),
                              target: target, writer: writer, albums: albums)
    }
}
