import Darwin
import Foundation
import GRDB
import SQLite3

enum LibraryPackage {
    private static let folders = ["Covers", "Portraits", "Backups"]
    private static let databaseName = "library.sqlite"

    struct CleanupFailure: Error {
        let primary: any Error
        let cleanup: any Error
    }

    struct Descriptor: Equatable, Sendable {
        let url: URL
        let id: UUID
    }

    final class Access: Sendable {
        private let end: @Sendable () -> Void

        init(_ end: @escaping @Sendable () -> Void) {
            self.end = end
        }

        deinit { end() }
    }

    enum Format: String, CaseIterable {
        case schema = "schema_version"
        case package = "package_version"
        case gradeChange = "grade_change_version"
        case ratingSnapshot = "rating_snapshot_version"
    }

    enum OpenError: Error, Equatable {
        case missing
        case inaccessible
        case invalidPackage
        case damagedDatabase
        case unsupportedVersion(Format, Int64)
    }

    static func open(at source: URL) async throws -> Descriptor {
        try await withValidatedPackage(at: source) { ($0, false) }
    }

    static func writer(for library: Descriptor, access: Access) async throws -> DatabaseQueue {
        try await withValidatedPackage(at: library.url) { opened in
            guard opened.id == library.id else { throw OpenError.invalidPackage }
            let mode = URLQueryItem(name: "mode", value: "rw")
            let uri = opened.url.appending(component: databaseName).appending(queryItems: [mode])
            var configuration = Configuration()
            // GRDB retains the configuration through the last queued operation and connection teardown.
            configuration.prepareDatabase { database in
                try withExtendedLifetime(access) {
                    try database.execute(sql: "PRAGMA trusted_schema = OFF")
                    // macOS may persist WAL sidecars after close. Keep the journal mode, not the sidecars.
                    var persist: Int32 = 0
                    let connection = database.sqliteConnection
                    guard sqlite3_db_readonly(connection, "main") == 0,
                          sqlite3_file_control(connection, "main", SQLITE_FCNTL_PERSIST_WAL, &persist) == SQLITE_OK,
                          try UUID.fetchOne(database, sql: "SELECT library_id FROM library_metadata") == opened.id
                    else { throw OpenError.inaccessible }
                }
            }
            let queue = try DatabaseQueue(path: uri.absoluteString, configuration: configuration)
            let activeWAL = try queue.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") == "wal" }
            return (queue, activeWAL)
        }
    }

    private static func withValidatedPackage<Result>(
        at source: URL, _ body: (Descriptor) throws -> (value: Result, activeWAL: Bool)
    ) async throws -> Result {
        let url = source.absoluteURL
        guard isPackageURL(url) else { throw OpenError.invalidPackage }
        do {
            let package: DirectoryHandle
            do {
                package = try DirectoryHandle(url)
            } catch let error as POSIXError where error.code == .ENOENT {
                throw OpenError.missing
            }

            let entries = try requiredEntries(in: package)
            let identity = try await readIdentity(in: url)
            guard try requiredEntries(in: package) == entries else { throw OpenError.invalidPackage }
            let (result, activeWAL) = try body(Descriptor(url: url, id: identity))
            guard try requiredEntries(in: package, activeWAL: activeWAL) == entries else {
                throw OpenError.invalidPackage
            }
            return result
        } catch let error as POSIXError {
            switch error.code {
            case .ENOENT, .ELOOP, .ENOTDIR, .ESTALE: throw OpenError.invalidPackage
            default: throw OpenError.inaccessible
            }
        } catch let error as DatabaseError {
            switch error.resultCode {
            case .SQLITE_CANTOPEN, .SQLITE_IOERR, .SQLITE_BUSY: throw OpenError.inaccessible
            default: throw OpenError.damagedDatabase
            }
        }
    }

    private static func requiredEntries(
        in package: DirectoryHandle, activeWAL: Bool = false
    ) throws -> [EntryIdentity] {
        try package.verifyIdentity()
        var entries = try folders.map { try package.identity(of: $0, type: S_IFDIR) }
        try entries.append(package.identity(of: databaseName, type: S_IFREG))
        // An immutable connection would silently ignore pending changes in a journal.
        for suffix in ["-wal", "-shm", "-journal"] {
            var entry = stat()
            if fstatat(package.descriptor, databaseName + suffix, &entry, AT_SYMLINK_NOFOLLOW) == -1 {
                if errno != ENOENT { try check(-1) }
                continue
            }
            // Only a freshly opened WAL connection can have created a shared index and an empty log.
            guard activeWAL, entry.st_mode & S_IFMT == S_IFREG, entry.st_nlink == 1,
                  suffix == "-shm" || (suffix == "-wal" && entry.st_size == 0)
            else { throw OpenError.invalidPackage }
        }
        return entries
    }

    private static func readIdentity(in url: URL) async throws -> UUID {
        var configuration = Configuration()
        configuration.readonly = true
        // Read-only alone can still create SQLite sidecars for a closed WAL database.
        let immutable = URLQueryItem(name: "immutable", value: "1")
        let uri = url.appending(component: databaseName).appending(queryItems: [immutable])
        let queue = try DatabaseQueue(path: uri.absoluteString, configuration: configuration)
        let identity = try await queue.read { try validateMetadata(in: $0) }
        try queue.close()
        return identity
    }

    private static func validateMetadata(in database: Database) throws -> UUID {
        try database.execute(sql: "PRAGMA trusted_schema = OFF")
        guard try database.tableExists("library_metadata"),
              try String.fetchAll(database, sql: "PRAGMA integrity_check") == ["ok"]
        else { throw OpenError.damagedDatabase }

        // A newer schema may no longer have the other version-one columns.
        let rows = try Row.fetchAll(database, sql: """
        SELECT singleton, schema_version FROM library_metadata LIMIT 2
        """)
        guard rows.count == 1, let marker = rows.first,
              case .int64(1) = (marker["singleton"] as DatabaseValue).storage
        else { throw OpenError.damagedDatabase }
        try checkVersion(.schema, in: marker)

        // ANALYZE may add these statistics tables, depending on the SQLite build.
        let definitions = try String.fetchAll(database, sql: """
        SELECT coalesce(sql, '') FROM sqlite_schema
        WHERE NOT (type = 'table' AND name = tbl_name AND (
            (name = 'sqlite_stat1' AND sql IS 'CREATE TABLE sqlite_stat1(tbl,idx,stat)') OR
            (name = 'sqlite_stat4' AND sql IS 'CREATE TABLE sqlite_stat4(tbl,idx,neq,nlt,ndlt,sample)')
        ))
        LIMIT ?
        """, arguments: [schema.count + 1])
        guard definitions.sorted() == schema.sorted(),
              try Row.fetchOne(database, sql: "PRAGMA foreign_key_check") == nil,
              try Row.fetchOne(database, sql: AlbumSchema.invalidRows) == nil,
              try Row.fetchOne(database, sql: RatingSchema.invalidRows) == nil,
              let row = try Row.fetchOne(database, sql: "SELECT * FROM library_metadata"),
              case .blob = (row["library_id"] as DatabaseValue).storage,
              let identity = UUID.fromDatabaseValue(row["library_id"])
        else { throw OpenError.damagedDatabase }

        for format in Format.allCases where format != .schema {
            try checkVersion(format, in: row)
        }
        return identity
    }

    private static func checkVersion(_ format: Format, in row: Row) throws {
        guard case let .int64(version) = (row[format.rawValue] as DatabaseValue).storage, version > 0 else {
            throw OpenError.damagedDatabase
        }
        guard version == 1 else { throw OpenError.unsupportedVersion(format, version) }
    }

    private static func isPackageURL(_ target: URL) -> Bool {
        let path = target.path
        return target.isFileURL && (target.host() ?? "").isEmpty &&
            target.query() == nil && target.fragment() == nil &&
            path.hasPrefix("/") && target.pathExtension == "library" &&
            // Reject encoded separators and NULs that would change the filesystem path.
            target.path(percentEncoded: false) == (target.hasDirectoryPath ? path + "/" : path)
    }

    static func create(at destination: URL, beforePublish: (URL) throws -> Void = { _ in }) async throws {
        let target = destination.absoluteURL
        guard isPackageURL(target) else { throw CocoaError(.fileWriteInvalidFileName) }

        let parent = try DirectoryHandle(target.deletingLastPathComponent())
        // Keep the source out of the destination's potentially shared namespace.
        let workspaceURL = try FileManager.default.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: parent.url,
            create: true
        )
        let workspace = try DirectoryHandle(workspaceURL)
        defer { try? workspace.removeIfEmpty() }

        let package = try workspace.createPackageDirectory()
        var owned: [String: EntryIdentity] = [:]
        do {
            for folder in folders {
                try check(mkdirat(package.descriptor, folder, 0o700))
                owned[folder] = try package.identity(of: folder, type: S_IFDIR)
            }
            try package.verifyIdentity()
            // Reserve the file before GRDB opens it so a failed initialization can also be rolled back.
            let file = openat(package.descriptor, databaseName, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
            try check(file)
            try check(close(file))
            owned[databaseName] = try package.identity(of: databaseName, type: S_IFREG)
            try await initializeDatabase(in: package.url)
            try package.verifyContents(owned)
            try beforePublish(package.url)

            try parent.verifyIdentity()
            try package.verifyContents(owned)
            try check(renameatx_np(
                workspace.descriptor, package.url.lastPathComponent,
                parent.descriptor, target.lastPathComponent,
                UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)
            ))
        } catch let primary {
            do {
                try package.discard(owned)
            } catch {
                throw CleanupFailure(primary: primary, cleanup: error)
            }
            throw primary
        }
    }

    private static let metadataTable = """
    CREATE TABLE library_metadata (
        singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
        library_id BLOB NOT NULL CHECK (length(library_id) = 16),
        schema_version INTEGER NOT NULL CHECK (schema_version > 0),
        package_version INTEGER NOT NULL CHECK (package_version > 0),
        grade_change_version INTEGER NOT NULL CHECK (grade_change_version > 0),
        rating_snapshot_version INTEGER NOT NULL CHECK (rating_snapshot_version > 0)
    ) STRICT
    """

    private static let schema = [metadataTable] + AlbumSchema.statements + RatingSchema.statements

    private static func initializeDatabase(in package: URL) async throws {
        let queue = try DatabaseQueue(path: package.appending(component: databaseName).path)
        try await queue.write { database in
            for statement in schema {
                try database.execute(sql: statement)
            }
            try database.execute(sql: """
            INSERT INTO library_metadata (
                singleton, library_id, schema_version, package_version, grade_change_version, rating_snapshot_version
            ) VALUES (1, ?, 1, 1, 1, 1)
            """, arguments: [UUID()])
        }
        try queue.close()
    }
}

private func check(_ result: Int32) throws {
    if result == -1 {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

private struct EntryIdentity: Equatable {
    let device: dev_t
    let inode: ino_t
    let type: mode_t
}

private final class DirectoryHandle {
    let url: URL
    let descriptor: Int32
    private let parent: DirectoryHandle?
    private let name: String

    init(_ url: URL, in parent: DirectoryHandle? = nil) throws {
        self.url = url
        self.parent = parent
        name = parent == nil ? url.path : url.lastPathComponent
        descriptor = openat(parent?.descriptor ?? AT_FDCWD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        try check(descriptor)
    }

    deinit {
        close(descriptor)
    }

    func verifyIdentity() throws {
        try parent?.verifyIdentity()
        var held = stat()
        var current = stat()
        try check(fstat(descriptor, &held))
        try check(fstatat(parent?.descriptor ?? AT_FDCWD, name, &current, AT_SYMLINK_NOFOLLOW))
        guard held.st_dev == current.st_dev, held.st_ino == current.st_ino else {
            throw POSIXError(.ESTALE)
        }
    }

    func createPackageDirectory() throws -> DirectoryHandle {
        let name = "Package"
        try check(mkdirat(descriptor, name, 0o700))
        let created = try identity(of: name, type: S_IFDIR)
        do {
            return try DirectoryHandle(url.appending(component: name), in: self)
        } catch let primary {
            do {
                guard try identity(of: name, type: S_IFDIR) == created else { throw POSIXError(.ESTALE) }
                try check(unlinkat(descriptor, name, AT_REMOVEDIR))
            } catch {
                throw LibraryPackage.CleanupFailure(primary: primary, cleanup: error)
            }
            throw primary
        }
    }

    func identity(of name: String, type: mode_t) throws -> EntryIdentity {
        var entry = stat()
        try check(fstatat(descriptor, name, &entry, AT_SYMLINK_NOFOLLOW))
        guard entry.st_mode & S_IFMT == type else { throw POSIXError(.ESTALE) }
        if type == S_IFREG, entry.st_nlink != 1 { throw POSIXError(.ESTALE) }
        return EntryIdentity(device: entry.st_dev, inode: entry.st_ino, type: type)
    }

    func verifyContents(_ expected: [String: EntryIdentity]) throws {
        try verifyIdentity()
        let files = FileManager.default
        let names = try files.contentsOfDirectory(atPath: url.path)
        guard Set(names) == Set(expected.keys) else { throw POSIXError(.ESTALE) }
        for (name, entry) in expected {
            guard try identity(of: name, type: entry.type) == entry else { throw POSIXError(.ESTALE) }
            if entry.type == S_IFDIR {
                let path = url.appending(component: name).path
                guard try files.contentsOfDirectory(atPath: path).isEmpty else { throw POSIXError(.ESTALE) }
            }
        }
    }

    func discard(_ owned: [String: EntryIdentity]) throws {
        // Check the entire set before unlinking anything. A closed database owns no journal.
        try verifyContents(owned)
        for (name, entry) in owned {
            try check(unlinkat(descriptor, name, entry.type == S_IFDIR ? AT_REMOVEDIR : 0))
        }
        try removeIfEmpty()
    }

    func removeIfEmpty() throws {
        try verifyIdentity()
        try check(unlinkat(parent?.descriptor ?? AT_FDCWD, name, AT_REMOVEDIR))
    }
}
