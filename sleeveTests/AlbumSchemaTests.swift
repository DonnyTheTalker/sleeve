import Foundation
import GRDB
@testable import sleeve
import Testing

final class AlbumSchemaTests {
    private let package: URL
    private var path: String { package.appending(component: "library.sqlite").path }

    init() async throws {
        let url = URL.temporaryDirectory.appending(component: "\(UUID()).library", directoryHint: .isDirectory)
        try await LibraryPackage.create(at: url)
        package = url
    }

    deinit {
        try? FileManager.default.removeItem(at: package)
    }

    @Test
    func newLibraryHasEmptyStrictTables() async throws {
        let queue = try DatabaseQueue(path: path)
        try await queue.read { database in
            let tables = try String.fetchAll(database, sql: """
            SELECT name FROM pragma_table_list
            WHERE schema = 'main' AND name NOT GLOB 'sqlite_*' AND strict = 1
            ORDER BY name
            """)
            try #require(tables == ["album", "album_credit", "artist", "artist_portrait", "edition", "edition_cover",
                                    "grade_change", "library_metadata", "rating_order", "rating_session", "recording",
                                    "recording_credit", "recording_grade", "track"])
            for table in tables where table != "library_metadata" {
                #expect(try Int.fetchOne(database, sql: "SELECT count(*) FROM \(table)") == 0)
            }
        }
        try queue.close()
    }

    @Test
    func enforcesIdentitiesCreditsAndPositions() async throws {
        let queue = try DatabaseQueue(path: path)
        try await queue.write { database in
            try database.execute(sql: """
            INSERT INTO artist VALUES (zeroblob(16), 'Artist');
            INSERT INTO album (id, title) VALUES (zeroblob(16), 'Album');
            INSERT INTO rating_session (id, album_id) VALUES (randomblob(16), zeroblob(16));
            INSERT INTO edition VALUES (zeroblob(16), zeroblob(16), NULL);
            INSERT INTO recording (id, title, duration_seconds)
            VALUES (zeroblob(16), 'Title', NULL), (randomblob(16), 'Title', 0);
            INSERT INTO album_credit VALUES (zeroblob(16), 1, zeroblob(16));
            INSERT INTO recording_credit VALUES (zeroblob(16), 1, zeroblob(16));
            INSERT INTO track VALUES (zeroblob(16), 1, 1, zeroblob(16)), (zeroblob(16), 2, 1, zeroblob(16));
            """)

            let violations = ["INSERT INTO artist VALUES (randomblob(15), 'Artist')",
                              "INSERT INTO album (id, title, year) VALUES ('1234567890123456', 'Album', 2000)",
                              "INSERT INTO recording (id, title) VALUES (zeroblob(16), 'Duplicate ID')",
                              "UPDATE artist SET name = '  '",
                              "UPDATE album SET title = char(9, 10)",
                              "UPDATE recording SET title = ''",
                              "UPDATE album SET local_title = char(9, 10, 160)",
                              "UPDATE recording SET local_title = char(0x200B, 0x3000)",
                              "UPDATE edition SET title = char(160)",
                              "UPDATE album SET year = 0",
                              "UPDATE album SET year = 10000",
                              "UPDATE recording SET duration_seconds = -1",
                              "UPDATE recording SET duration_seconds = 1.5",
                              "UPDATE edition SET album_id = randomblob(16)",
                              "UPDATE album_credit SET artist_id = randomblob(16)",
                              "UPDATE recording_credit SET recording_id = randomblob(16)",
                              "UPDATE album_credit SET position = 0",
                              "UPDATE recording_credit SET position = -1",
                              "INSERT INTO album_credit SELECT * FROM album_credit",
                              "INSERT INTO recording_credit SELECT * FROM recording_credit",
                              "INSERT INTO track SELECT * FROM track",
                              "UPDATE track SET disc = 0 WHERE disc = 1",
                              "UPDATE track SET position = 0",
                              "UPDATE track SET recording_id = randomblob(16)",
                              "UPDATE track SET edition_id = NULL"]
            for statement in violations {
                do {
                    try database.execute(sql: statement)
                    Issue.record("Invalid album data accepted: \(statement)")
                } catch let error as DatabaseError {
                    #expect(error.resultCode == .SQLITE_CONSTRAINT)
                }
            }
        }
        try queue.close()
        _ = try await LibraryPackage.open(at: package)
    }
}
