import Darwin
import Foundation

struct ArtworkFiles: Sendable {
    enum SyncTarget { case file, directory }

    struct RestorationFailure: Error {
        let primary: any Error
        let restore: any Error
        let recoveryPath: String
    }

    var move: @Sendable (DirectoryHandle, String, DirectoryHandle, String) throws -> Void = { src, name, dst, target in
        // A relative destination would follow a folder moved outside the package.
        let path = dst.url.appending(component: target, directoryHint: .notDirectory).path
        try dst.verifyIdentity()
        try check(renameatx_np(src.descriptor, name, AT_FDCWD, path, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)))
    }

    var synchronize: @Sendable (Int32, SyncTarget) throws -> Void = { descriptor, target in
        let result = target == .file ? fcntl(descriptor, F_FULLFSYNC) : fsync(descriptor)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Even a folder the user cannot list must remain the same real directory.
    private enum Folder: Sendable {
        case available(DirectoryHandle)
        case denied(String, EntryIdentity)

        init(_ name: String, in package: DirectoryHandle) throws {
            do {
                self = try .available(DirectoryHandle(package.url.appending(component: name), in: package))
            } catch let error as POSIXError where error.code == .EACCES || error.code == .EPERM {
                self = try .denied(name, package.identity(of: name, type: S_IFDIR))
            }
        }

        func verify(in package: DirectoryHandle) throws {
            switch self {
            case let .available(handle):
                try handle.verifyIdentity()
            case let .denied(name, identity):
                guard try package.identity(of: name, type: S_IFDIR) == identity else { throw POSIXError(.ESTALE) }
            }
        }
    }

    private let package: DirectoryHandle
    // A bookmark can resolve to the physical directory instead of the selected shortcut.
    private let selectedPath: String?
    private let covers: Folder
    private let portraits: Folder
    private let databaseName: String
    private let database: EntryIdentity
    /// File work can outlive a queued database read.
    private let access: LibraryPackage.Access

    init(package: DirectoryHandle, databaseName: String, access: LibraryPackage.Access, selected: URL? = nil) throws {
        self.package = package
        selectedPath = selected?.path
        try package.verifyIdentity(alsoAt: selectedPath)
        self.databaseName = databaseName
        self.access = access
        database = try package.identity(of: databaseName, type: S_IFREG)
        covers = try Folder("Covers", in: package)
        portraits = try Folder("Portraits", in: package)
    }

    func verify(_ required: ArtworkSchema? = nil) throws {
        try package.verifyIdentity(alsoAt: selectedPath)
        try covers.verify(in: package)
        try portraits.verify(in: package)
        guard try package.identity(of: databaseName, type: S_IFREG) == database else {
            throw LibraryPackage.OpenError.invalidPackage
        }
        if let required { _ = try directory(required) }
    }

    private func directory(_ kind: ArtworkSchema) throws -> DirectoryHandle {
        guard case let .available(handle) = kind == .cover ? covers : portraits else {
            throw LibraryPackage.OpenError.inaccessible
        }
        return handle
    }

    func original(_ revision: UUID, digest: Data, in kind: ArtworkSchema) throws -> ArtworkOriginal? {
        try verify()
        let source = try directory(kind)
        let bytes = try? ArtworkOriginal.snapshot(in: source.descriptor, name: revision.uuidString)
        try verify()
        guard let bytes, let image = try? ArtworkOriginal(data: bytes), image.digest == digest else { return nil }
        return image
    }

    /// Keep the inode pinned through publication so a replacement cannot reuse its identity.
    struct Staged: Sendable {
        fileprivate let workspace: DirectoryHandle
        fileprivate var pin: FileHandle?
        fileprivate let identity: EntryIdentity
        fileprivate let data: Data
        let revision: UUID

        fileprivate func verify(_ name: String, in directory: DirectoryHandle) throws {
            guard try directory.identity(of: name, type: S_IFREG) == identity,
                  try ArtworkOriginal.snapshot(in: directory.descriptor, name: name) == data,
                  try directory.identity(of: name, type: S_IFREG) == identity
            else { throw POSIXError(.ESTALE) }
        }

        func discard() {
            defer { try? pin?.close() }
            guard (try? workspace.verifyIdentity()) != nil else { return }
            if (try? workspace.identity(of: revision.uuidString, type: S_IFREG)) == identity {
                _ = unlinkat(workspace.descriptor, revision.uuidString, 0)
            }
            try? workspace.removeIfEmpty()
        }
    }

    func stage(_ image: ArtworkOriginal, revision: UUID) throws -> Staged {
        try verify()
        let url = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                              appropriateFor: package.url, create: true)
        let workspace = try DirectoryHandle(url)
        do {
            let flags = O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW
            let descriptor = openat(workspace.descriptor, revision.uuidString, flags, 0o600)
            guard descriptor >= 0 else { throw fileError() }
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var held = stat()
            guard fstat(descriptor, &held) == 0 else { throw fileError() }
            let identity = EntryIdentity(device: held.st_dev, inode: held.st_ino, type: S_IFREG)
            var staged = Staged(workspace: workspace, identity: identity, data: image.data, revision: revision)
            do {
                try file.write(contentsOf: image.data)
                try synchronize(descriptor, .file)
                let pin = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
                guard pin >= 0 else { throw fileError() }
                staged.pin = FileHandle(fileDescriptor: pin, closeOnDealloc: true)
                try file.close()
                try workspace.verifyIdentity()
                try staged.verify(revision.uuidString, in: workspace)
                return staged
            } catch {
                staged.discard()
                throw error
            }
        } catch {
            try? workspace.removeIfEmpty()
            throw error
        }
    }

    func publish(_ staged: Staged, in kind: ArtworkSchema) throws {
        let name = staged.revision.uuidString
        let destination = try directory(kind)
        try verify()
        try staged.workspace.verifyIdentity()
        guard try staged.workspace.identity(of: name, type: S_IFREG) == staged.identity else {
            throw POSIXError(.ESTALE)
        }
        try Task.checkCancellation()
        try move(staged.workspace, name, destination, name)
        do {
            try synchronize(destination.descriptor, .directory)
        } catch {
            // Still inside the write closure: COMMIT has not been attempted.
            try retract(staged, from: destination, after: error)
            throw error
        }
        try staged.verify(name, in: destination)
        try verify()
    }

    /// Keep a racing substitution in the package even if the original name is occupied again.
    private func retract(_ staged: Staged, from destination: DirectoryHandle, after failure: any Error) throws {
        let name = staged.revision.uuidString
        let folder = "Recovery-\(UUID().uuidString)"
        var attributes = stat()
        guard (try? verify()) != nil, (try? staged.verify(name, in: destination)) != nil,
              mkdirat(destination.descriptor, folder, 0o700) == 0,
              let recovery = try? DirectoryHandle(destination.url.appending(component: folder), in: destination),
              fstat(recovery.descriptor, &attributes) == 0, attributes.st_uid == geteuid(),
              attributes.st_mode & 0o077 == 0
        else { return }
        defer {
            try? recovery.removeIfEmpty()
            _ = fsync(destination.descriptor)
        }
        guard (try? recovery.verifyIdentity()) != nil,
              (try? move(destination, name, recovery, name)) != nil else { return }
        if (try? recovery.verifyIdentity()) != nil, (try? staged.verify(name, in: recovery)) != nil {
            _ = unlinkat(recovery.descriptor, name, 0)
            return
        }

        do {
            try recovery.verifyIdentity()
            try move(recovery, name, destination, name)
        } catch {
            _ = fsync(recovery.descriptor)
            let path = "\(destination.url.lastPathComponent)/\(folder)/\(name)"
            throw RestorationFailure(primary: failure, restore: error, recoveryPath: path)
        }
    }

    private func fileError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
