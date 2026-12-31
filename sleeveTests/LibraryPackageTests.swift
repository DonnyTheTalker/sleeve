import Foundation
import GRDB
@testable import sleeve
import Testing

final class LibraryPackageTests {
    private let files = FileManager.default
    private let root: URL

    init() throws {
        let directory = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        root = directory
    }

    deinit {
        try? files.removeItem(at: root)
    }

    @Test
    func closedPackageSurvivesTransfer() async throws {
        let original = root.appending(component: "Side A #1 \u{97F3} 100%.library", directoryHint: .isDirectory)
        try await LibraryPackage.create(at: original)
        #expect(try contents(of: original) == ["Backups", "Covers", "Portraits", "library.sqlite"])
        for folder in ["Backups", "Covers", "Portraits"] {
            #expect(try contents(of: original.appending(component: folder)).isEmpty)
        }
        let identity = try checkDatabase(in: original)
        let opened = try await LibraryPackage.open(at: original)
        #expect(opened.url == original)
        #expect(opened.id == identity)

        let copy = root.appending(component: "Moved.library")
        try files.copyItem(at: original, to: copy)
        try files.removeItem(at: original)
        await #expect(throws: LibraryPackage.OpenError.missing) { try await LibraryPackage.open(at: original) }
        #expect(!files.fileExists(atPath: original.path))
        let moved = try await LibraryPackage.open(at: copy)
        #expect(moved.url == copy)
        #expect(moved.id == identity)
        await #expect(throws: POSIXError(.EEXIST)) { try await LibraryPackage.create(at: copy) }
        #expect(try checkDatabase(in: copy) == identity)

        try await LibraryPackage.create(at: original)
        #expect(try checkDatabase(in: original) != identity)
        #expect(try contents(of: root).count == 2)
    }

    @Test
    func metadataRejectsInvalidIdentitiesAndVersions() async throws {
        let package = root.appending(component: "Constraints.library")
        try await LibraryPackage.create(at: package)
        let identity = try checkDatabase(in: package)
        let queue = try DatabaseQueue(path: package.appending(component: "library.sqlite").path)
        try await queue.write { database in
            func expectConstraint(_ statement: String) throws {
                do {
                    try database.execute(sql: statement)
                    Issue.record("Invalid metadata accepted: \(statement)")
                } catch let error as DatabaseError {
                    #expect(error.resultCode == .SQLITE_CONSTRAINT)
                }
            }
            try expectConstraint("INSERT INTO library_metadata VALUES (2, randomblob(16), 1, 1, 1, 1)")
            try expectConstraint("UPDATE library_metadata SET library_id = x'00'")
            try expectConstraint("UPDATE library_metadata SET schema_version = 0")
            try expectConstraint("UPDATE library_metadata SET package_version = -1")
            try expectConstraint("UPDATE library_metadata SET grade_change_version = NULL")
            try expectConstraint("UPDATE library_metadata SET rating_snapshot_version = 1.5")
        }
        try queue.close()
        #expect(try checkDatabase(in: package) == identity)
    }

    @Test
    func rejectsInvalidDestinationsWithoutCreatingParents() async throws {
        let remote = try #require(URL(string: "https://example.invalid\(root.path)/Remote.library"))
        let host = try #require(URL(string: "file://example.invalid\(root.path)/Host.library"))
        let invalid = ["Bad%00Name.library", "Bad%2FName.library", "Name.library?x=1", "Name.library#fragment"]
        let paths = [".library", "NoExtension", "Name.library.bak", "Missing/Name.library", "File/Name.library"]
        try Data().write(to: root.appending(component: "File"))
        let urls = try invalid.map { try #require(URL(string: $0, relativeTo: root)) }
        for target in [remote, host] + urls + paths.map({ root.appending(path: $0) }) {
            await #expect(throws: (any Error).self) { try await LibraryPackage.create(at: target) }
            await #expect(throws: LibraryPackage.OpenError.self) { try await LibraryPackage.open(at: target) }
        }
        #expect(try contents(of: root) == ["File"])
    }

    @Test
    func preservesEveryKindOfExistingDestination() async throws {
        let empty = root.appending(component: "Empty.library", directoryHint: .isDirectory)
        let damaged = root.appending(component: "Damaged.library")
        let file = root.appending(component: "File.library")
        let link = root.appending(component: "Link.library")
        let missing = root.appending(component: "Missing")
        let database = damaged.appending(component: "library.sqlite")
        let marker = Data("Do not replace".utf8)
        try files.createDirectory(at: empty, withIntermediateDirectories: false)
        try files.createDirectory(at: damaged, withIntermediateDirectories: false)
        try marker.write(to: database)
        try marker.write(to: file)
        try files.createSymbolicLink(at: link, withDestinationURL: missing)

        for target in [empty, damaged, file, link] {
            await #expect(throws: (any Error).self) { try await LibraryPackage.create(at: target) }
            await #expect(throws: LibraryPackage.OpenError.invalidPackage) { try await LibraryPackage.open(at: target) }
        }

        #expect(try contents(of: empty).isEmpty)
        #expect(try contents(of: damaged) == ["library.sqlite"])
        #expect(try Data(contentsOf: database) == marker)
        #expect(try Data(contentsOf: file) == marker)
        #expect(try files.destinationOfSymbolicLink(atPath: link.path) == missing.path)
        #expect(try contents(of: root) == ["Damaged.library", "Empty.library", "File.library", "Link.library"])
    }

    @Test
    func failedPublicationLeavesNoWorkDirectory() async throws {
        let target = root.appending(component: String(repeating: "x", count: 256) + ".library")
        var staging: URL?
        await #expect(throws: POSIXError(.ENAMETOOLONG)) {
            try await LibraryPackage.create(at: target) { staging = $0 }
        }
        let source = try #require(staging)
        #expect(!files.fileExists(atPath: source.path))
        #expect(!files.fileExists(atPath: source.deletingLastPathComponent().path))
        #expect(try contents(of: root).isEmpty)
    }

    enum ChildChange: String, CaseIterable {
        case database = "library.sqlite"
        case journal = "library.sqlite-journal"
        case extra = ".unexpected"
        case nested = "Portraits/Marker"
        case directory = "Covers"
        case symlink = "Backups"
    }

    @Test(arguments: ChildChange.allCases, [false, true])
    func refusesChangedChildren(_ change: ChildChange, occupied: Bool) async throws {
        let target = root.appending(component: "Target.library")
        let displaced = root.appending(component: "Displaced")
        let sentinel = root.appending(component: "Sentinel")
        let marker = Data("Unrelated content".utf8)
        try marker.write(to: sentinel)
        if occupied {
            try files.createDirectory(at: target, withIntermediateDirectories: false)
            try marker.write(to: target.appending(component: "Existing"))
        }

        var staging: URL?
        await #expect(throws: (any Error).self) {
            try await LibraryPackage.create(at: target) { source in
                let entry = source.appending(path: change.rawValue)
                if [.database, .directory, .symlink].contains(change) {
                    try files.moveItem(at: entry, to: displaced)
                }
                switch change {
                case .directory:
                    try files.createDirectory(at: entry, withIntermediateDirectories: false)
                case .symlink:
                    try files.createSymbolicLink(at: entry, withDestinationURL: displaced)
                default:
                    try files.moveItem(at: sentinel, to: entry)
                }
                staging = source
            }
        }

        let source = try #require(staging)
        if occupied {
            #expect(try Data(contentsOf: target.appending(component: "Existing")) == marker)
        } else {
            #expect(!files.fileExists(atPath: target.path))
        }
        let preserved = root.appending(component: "Preserved")
        try files.moveItem(at: source, to: preserved)
        #expect(rmdir(source.deletingLastPathComponent().path) == 0)
        let entry = preserved.appending(path: change.rawValue)
        switch change {
        case .directory:
            #expect(try contents(of: entry).isEmpty)
        case .symlink:
            #expect(try files.destinationOfSymbolicLink(atPath: entry.path) == displaced.path)
        default:
            #expect(try Data(contentsOf: entry) == marker)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func refusesSubstitutedSource(occupied: Bool, useLink: Bool) async throws {
        let target = root.appending(component: "Target.library")
        let original = root.appending(component: "Displaced")
        let unrelated = root.appending(component: "Unrelated")
        let marker = Data("Unrelated content".utf8)
        try files.createDirectory(at: unrelated, withIntermediateDirectories: false)
        try marker.write(to: unrelated.appending(component: "Marker"))
        if occupied {
            try files.createDirectory(at: target, withIntermediateDirectories: false)
            try marker.write(to: target.appending(component: "Existing"))
        }

        var replacement: URL?
        await #expect(throws: (any Error).self) {
            try await LibraryPackage.create(at: target) { source in
                try files.moveItem(at: source, to: original)
                if useLink {
                    try files.createSymbolicLink(at: source, withDestinationURL: unrelated)
                } else {
                    try files.moveItem(at: unrelated, to: source)
                }
                replacement = source
            }
        }

        let source = try #require(replacement)
        if occupied {
            #expect(try Data(contentsOf: target.appending(component: "Existing")) == marker)
        } else {
            #expect(!files.fileExists(atPath: target.path))
        }
        if useLink {
            #expect(try files.destinationOfSymbolicLink(atPath: source.path) == unrelated.path)
            #expect(unlink(source.path) == 0)
        } else {
            try files.moveItem(at: source, to: unrelated)
        }
        #expect(try Data(contentsOf: unrelated.appending(component: "Marker")) == marker)
        _ = rmdir(source.deletingLastPathComponent().path)
    }

    @Test
    func cleanupCannotMaskOriginalFailure() async throws {
        let target = root.appending(component: "Failure.library")
        let displaced = root.appending(component: "Displaced")
        do {
            try await LibraryPackage.create(at: target) { source in
                try files.moveItem(at: source, to: displaced)
                throw POSIXError(.ENOSPC)
            }
            Issue.record("Creation succeeded after a failure")
        } catch let failure as LibraryPackage.CleanupFailure {
            #expect((failure.primary as? POSIXError)?.code == .ENOSPC)
            #expect((failure.cleanup as? POSIXError)?.code == .ENOENT)
        }
        #expect(try contents(of: root) == ["Displaced"])
    }

    @Test
    func onlyOneConcurrentCreatorPublishes() async throws {
        let target = root.appending(component: "Race.library")
        let successes = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0 ..< 8 {
                group.addTask {
                    do {
                        try await LibraryPackage.create(at: target)
                        return 1
                    } catch let error as POSIXError where error.code == .EEXIST {
                        return 0
                    }
                }
            }
            return try await group.reduce(0, +)
        }
        #expect(successes == 1)
        #expect(try contents(of: root) == ["Race.library"])
        _ = try checkDatabase(in: target)
    }
}

private extension LibraryPackageTests {
    func contents(of directory: URL) throws -> [String] {
        try files.contentsOfDirectory(atPath: directory.path).sorted()
    }

    func checkDatabase(in package: URL) throws -> UUID {
        var configuration = Configuration()
        configuration.readonly = true
        let path = package.appending(component: "library.sqlite").path
        let queue = try DatabaseQueue(path: path, configuration: configuration)
        let identity = try queue.read { database in
            #expect(try String.fetchAll(database, sql: "PRAGMA integrity_check") == ["ok"])
            let rows = try Row.fetchAll(database, sql: "SELECT * FROM library_metadata")
            try #require(rows.count == 1)
            let row = rows[0]
            for column in ["schema_version", "package_version", "grade_change_version", "rating_snapshot_version"] {
                let version: Int = row[column]
                #expect(version == 1)
            }
            return try #require(row["library_id"] as UUID?)
        }
        try queue.close()
        return identity
    }
}
