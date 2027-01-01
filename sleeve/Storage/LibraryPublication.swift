import Darwin
import Foundation

extension LibraryPackage {
    struct Destination {
        let url: URL
        let parent: DirectoryHandle
        var enclosingFolder: String?

        var name: String { enclosingFolder ?? url.lastPathComponent }
    }

    typealias Publish = @Sendable (Int32, String, DirectoryHandle, String) throws -> Void

    static func publish(_ source: Int32, _ name: String, _ parent: DirectoryHandle, _ leaf: String) throws {
        // A relative rename would follow the held directory if it moved into Trash.
        // Use its original physical path, never the selected alias or a newly resolved path.
        let target = parent.url.appending(component: leaf, directoryHint: .isDirectory).path
        try parent.verifyIdentity()
        try moveExclusively(source, name, AT_FDCWD, target)
    }

    private static func moveExclusively(_ source: Int32, _ name: String, _ parent: Int32, _ target: String) throws {
        try check(renameatx_np(source, name, parent, target, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)))
    }

    private static func stagingDirectory(for parent: DirectoryHandle) throws -> DirectoryHandle {
        // A system replacement directory can be a sibling that moves with the selected tree.
        let temporary = try DirectoryHandle(.temporaryDirectory, pinPath: true)
        if try temporary.identity(of: ".", type: S_IFDIR).device == parent.identity(of: ".", type: S_IFDIR).device {
            return try temporary.createPackageDirectory(named: UUID().uuidString)
        }
        // Atomic publication on another volume needs a workspace on that volume.
        let url = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: parent.url, create: true
        )
        return try DirectoryHandle(url, pinPath: true)
    }

    static func create<Result>(
        _ destination: Destination, publish: Publish, beforePublish: (URL) throws -> Void = { _ in },
        accept: (Location) async throws -> Result
    ) async throws -> Result {
        guard isPackageURL(destination.url) else { throw CocoaError(.fileWriteInvalidFileName) }
        let parent = destination.parent
        try parent.verifyIdentity()
        let workspace = try stagingDirectory(for: parent)
        defer { try? workspace.removeIfEmpty() }

        let container = try destination.enclosingFolder.map { _ in try workspace.createPackageDirectory() }
        defer { try? container?.removeIfEmpty() }
        let package = try container?.createPackageDirectory(named: destination.url.lastPathComponent)
            ?? workspace.createPackageDirectory()
        let publication: Publication
        var snapshot: Data?
        var owned: [String: EntryIdentity] = [:]
        do {
            try await populate(package, owned: &owned)
            let database = try package.databaseBytes()
            snapshot = database
            publication = Publication(
                destination: destination, workspace: workspace, container: container,
                package: package, entries: owned, database: database
            )
            try beforePublish(package.url)

            try publication.verify(publication.source, at: workspace, as: publication.name)
            try publish(workspace.descriptor, publication.name, parent, destination.name)
        } catch let primary {
            do {
                if let snapshot, try package.databaseBytes(limit: snapshot.count) != snapshot {
                    throw POSIXError(.ESTALE)
                }
                try package.discard(owned)
            } catch {
                throw CleanupFailure(primary: primary, cleanup: error)
            }
            throw primary
        }

        return try await publication.complete(accept)
    }

    /// Keep the staging handles alive until the new selection is committed.
    private struct Publication {
        let destination: Destination
        let workspace: DirectoryHandle
        let container: DirectoryHandle?
        let package: DirectoryHandle
        let entries: [String: EntryIdentity]
        let database: Data

        var source: DirectoryHandle { container ?? package }
        var name: String { source.url.lastPathComponent }

        func complete<Result>(_ accept: (Location) async throws -> Result) async throws -> Result {
            do {
                return try await accept(location())
            } catch let primary {
                do {
                    try retract()
                } catch {
                    throw CleanupFailure(primary: primary, cleanup: error)
                }
                throw primary
            }
        }

        private func location() throws -> Location {
            try destination.parent.verifyIdentity()
            let location = try Location(destination.url)
            try verify(source, at: destination.parent, as: destination.name)
            guard try location.directory.identity(of: ".", type: S_IFDIR) == package.identity(of: ".", type: S_IFDIR)
            else { throw POSIXError(.ESTALE) }
            try destination.parent.verifyIdentity()
            return location
        }

        /// The parent may have moved. Use only its held descriptor, never the selected alias.
        /// A published package is never unlinked, even after it returns to private staging.
        private func retract() throws {
            let parent = destination.parent
            if let container {
                guard try parent.identity(of: destination.name, type: S_IFDIR) ==
                    container.identity(of: ".", type: S_IFDIR) else { throw POSIXError(.ESTALE) }
                let folder = try container.currentDirectory()
                let children = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
                try folder.verifyIdentity()
                if children != [package.url.lastPathComponent] {
                    // Someone else is using the new Music folder. Leave it and its other contents in place.
                    return try retract(package, from: container, as: package.url.lastPathComponent)
                }
            }
            try retract(source, from: parent, as: destination.name)
        }

        private func retract(_ item: DirectoryHandle, from parent: DirectoryHandle, as leaf: String) throws {
            try verify(item, at: parent, as: leaf)
            try moveExclusively(parent.descriptor, leaf, workspace.descriptor, name)
            do {
                try verify(item, at: workspace, as: name)
            } catch {
                // A concurrent replacement must not be deleted or overwrite a newer destination.
                try moveExclusively(workspace.descriptor, name, parent.descriptor, leaf)
                throw error
            }
        }

        func verify(_ item: DirectoryHandle, at parent: DirectoryHandle, as leaf: String) throws {
            let held = try item.identity(of: ".", type: S_IFDIR)
            guard try parent.identity(of: leaf, type: S_IFDIR) == held else { throw POSIXError(.ESTALE) }
            if item !== package {
                let folder = try item.currentDirectory()
                let children = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
                let child = package.url.lastPathComponent
                guard children == [child],
                      try folder.identity(of: child, type: S_IFDIR) == package.identity(of: ".", type: S_IFDIR)
                else { throw POSIXError(.ESTALE) }
                try folder.verifyIdentity()
            }
            let current = try package.currentDirectory()
            try current.verifyContents(entries)
            guard try current.databaseBytes(limit: database.count) == database else { throw POSIXError(.ESTALE) }
            try current.verifyContents(entries)
            try current.verifyIdentity()
            guard try parent.identity(of: leaf, type: S_IFDIR) == held else { throw POSIXError(.ESTALE) }
        }
    }
}

private extension DirectoryHandle {
    func currentDirectory() throws -> DirectoryHandle {
        guard let physical = Self.physicalURL(of: descriptor) else { throw POSIXError(.ESTALE) }
        let current = try DirectoryHandle(physical, pinPath: true)
        guard try current.identity(of: ".", type: S_IFDIR) == identity(of: ".", type: S_IFDIR)
        else { throw POSIXError(.ESTALE) }
        return current
    }

    func databaseBytes(limit: Int? = nil) throws -> Data {
        let file = openat(descriptor, "library.sqlite", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        try check(file)
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        try check(fstat(file, &info))
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_size > 0,
              limit == nil || Int(info.st_size) == limit,
              let data = try handle.read(upToCount: Int(info.st_size)), data.count == info.st_size
        else { throw POSIXError(.ESTALE) }
        return data
    }
}
