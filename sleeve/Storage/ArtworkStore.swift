import Foundation
import GRDB

struct ArtworkStore: Sendable {
    enum Failure: Error, Equatable { case stale }

    enum Owner: Equatable, Sendable {
        case cover(edition: UUID, album: UUID)
        case portrait(artist: UUID, album: UUID? = nil)

        fileprivate var kind: ArtworkSchema {
            switch self {
            case .cover: .cover
            case .portrait: .portrait
            }
        }

        fileprivate var id: UUID {
            switch self {
            case let .cover(edition, _): edition
            case let .portrait(artist, _): artist
            }
        }

        fileprivate func validate(in database: Database) throws {
            let exists: Bool? = switch self {
            case let .cover(edition, album):
                try Bool.fetchOne(database, sql: "SELECT 1 FROM edition WHERE id = ? AND album_id = ?",
                                  arguments: [edition, album])
            case let .portrait(artist, album):
                try Bool.fetchOne(database, sql: """
                SELECT 1 FROM artist WHERE id = ? AND (? IS NULL OR EXISTS (
                    SELECT 1 FROM album_credit WHERE album_id = ? AND artist_id = artist.id
                ))
                """, arguments: [artist, album, album])
            }
            guard exists == true else { throw Failure.stale }
        }
    }

    struct Selection: Equatable, Sendable {
        let owner: Owner
        let revision: UUID?
        fileprivate let digest: Data?
        fileprivate let session: UUID
        var hasOriginal: Bool { digest != nil }
    }

    let writer: DatabaseQueue
    let libraryID: UUID
    let files: ArtworkFiles
    private let session = UUID()

    func selection(for owner: Owner) async throws -> Selection {
        try files.verify(owner.kind)
        let choice = try await writer.read { try selection(for: owner, in: $0) }
        try files.verify(owner.kind)
        return choice
    }

    private func selection(for owner: Owner, in database: Database) throws -> Selection {
        guard try UUID.fetchOne(database, sql: "SELECT library_id FROM library_metadata") == libraryID else {
            throw Failure.stale
        }
        try owner.validate(in: database)
        let sql = "SELECT revision, digest FROM \(owner.kind.rawValue) WHERE owner_id = ?"
        let row = try Row.fetchOne(database, sql: sql, arguments: [owner.id])
        return try Selection(owner: owner, revision: row?.decode(UUID.self, forColumn: "revision"),
                             digest: row?.decode(Data?.self, forColumn: "digest"), session: session)
    }

    func original(for choice: Selection) async throws -> ArtworkOriginal? {
        guard choice.session == session else { throw Failure.stale }
        try Task.checkCancellation()
        var image: ArtworkOriginal?
        if let revision = choice.revision, let digest = choice.digest {
            image = try files.original(revision, digest: digest, in: choice.owner.kind)
        }
        guard try await selection(for: choice.owner) == choice else { throw Failure.stale }
        return image
    }

    func insert(_ album: StoredAlbum, cover: ArtworkOriginal?) async throws {
        let owner = Owner.cover(edition: album.edition.id, album: album.id)
        let empty = Selection(owner: owner, revision: nil, digest: nil, session: session)
        _ = try await save(cover, replacing: empty, inserting: album)
    }

    @discardableResult
    func replace(_ choice: Selection, with image: ArtworkOriginal) async throws -> Selection {
        try await save(image, replacing: choice)
    }

    @discardableResult
    func clear(_ choice: Selection) async throws -> Selection {
        try await save(nil, replacing: choice)
    }

    private func save(
        _ image: ArtworkOriginal?, replacing expected: Selection, inserting album: StoredAlbum? = nil
    ) async throws -> Selection {
        guard expected.session == session else { throw Failure.stale }
        try Task.checkCancellation()
        try files.verify(album != nil && image == nil ? nil : expected.owner.kind)
        let revision = UUID()
        let staged = try image.map { try files.stage($0, revision: revision) }
        defer { staged?.discard() }
        try Task.checkCancellation()
        return try await writer.write { database in
            try files.verify()
            if let album { try AlbumStore.insert(album, in: database) }
            let owner = expected.owner
            guard try selection(for: owner, in: database) == expected else { throw Failure.stale }
            if image == nil, !expected.hasOriginal {
                try files.verify()
                return expected
            }

            try database.execute(sql: """
            INSERT INTO \(owner.kind.rawValue) (owner_id, revision, digest) VALUES (?, ?, ?)
            ON CONFLICT(owner_id) DO UPDATE SET revision = excluded.revision, digest = excluded.digest
            WHERE revision = ?
            """, arguments: [owner.id, revision, image?.digest, expected.revision])
            guard database.changesCount == 1 else { throw Failure.stale }
            try Task.checkCancellation()
            if let staged {
                try files.publish(staged, in: owner.kind)
            } else {
                try files.verify()
            }
            return Selection(owner: owner, revision: revision, digest: image?.digest, session: session)
        }
    }
}
