import Darwin
import Foundation
import GRDB

enum LibraryPackage {
    private static let folders = ["Covers", "Portraits", "Backups"]
    private static let databaseName = "library.sqlite"

    struct CleanupFailure: Error {
        let primary: any Error
        let cleanup: any Error
    }

    static func create(at destination: URL, beforePublish: (URL) throws -> Void = { _ in }) async throws {
        let target = destination.absoluteURL
        let path = target.path
        guard target.isFileURL, (target.host() ?? "").isEmpty,
              target.query() == nil, target.fragment() == nil,
              path.hasPrefix("/"), target.pathExtension == "library",
              // Reject encoded separators and NULs that would change the filesystem path.
              target.path(percentEncoded: false) == (target.hasDirectoryPath ? path + "/" : path)
        else {
            throw CocoaError(.fileWriteInvalidFileName)
        }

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

    private static func initializeDatabase(in package: URL) async throws {
        let queue = try DatabaseQueue(path: package.appending(component: databaseName).path)
        try await queue.write { database in
            try database.execute(sql: """
            CREATE TABLE library_metadata (
                singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                library_id BLOB NOT NULL CHECK (length(library_id) = 16),
                schema_version INTEGER NOT NULL CHECK (schema_version > 0),
                package_version INTEGER NOT NULL CHECK (package_version > 0),
                grade_change_version INTEGER NOT NULL CHECK (grade_change_version > 0),
                rating_snapshot_version INTEGER NOT NULL CHECK (rating_snapshot_version > 0)
            ) STRICT
            """)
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
