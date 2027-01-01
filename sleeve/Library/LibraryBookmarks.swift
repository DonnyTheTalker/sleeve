import Darwin
import Foundation
import GRDB

struct LibraryBookmarks: Sendable {
    struct Selection: Codable {
        let id: UUID
        let bookmark: Data
    }

    enum Failure: Error {
        case differentLibrary
        case cannotSave
        case nestedLibrary
        case invalidMusicFolder
        case inTrash
    }

    let file: URL
    let musicDirectory: URL
    var make: @Sendable (URL) throws -> Data = { url in
        try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    var resolve: @Sendable (Data) throws -> (url: URL, stale: Bool) = { data in
        var stale = false
        let url = try URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope, .withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        )
        return (url, stale)
    }

    var beginAccess: @Sendable (URL) -> (@Sendable () -> Void)? = { url in
        guard url.startAccessingSecurityScopedResource() else { return nil }
        return { url.stopAccessingSecurityScopedResource() }
    }

    var trash = LibraryTrash()
    var publish: LibraryPackage.Publish = LibraryPackage.publish

    func load() async throws -> Selection? {
        do {
            return try PropertyListDecoder().decode(Selection.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    func reopen(_ selection: Selection) async throws -> LibraryPackage.Descriptor? {
        guard let resolved = try? resolve(selection.bookmark),
              let endAccess = beginAccess(resolved.url) else { return nil }
        defer { endAccess() }

        do {
            let location = try checkedLocation(resolved.url)
            let opened = try await LibraryPackage.open(location)
            guard opened.id == selection.id else { return nil }
            if resolved.stale { try save(opened, at: location) }
            return opened
        } catch Failure.inTrash, LibraryPackage.OpenError.missing, LibraryPackage.OpenError.inaccessible {
            return nil
        }
    }

    func writer(for library: LibraryPackage.Descriptor) async throws -> DatabaseQueue {
        try await session(for: library).writer
    }

    func session(for library: LibraryPackage.Descriptor) async throws -> LibraryPackage.Session {
        guard let selection = try await load() else { throw LibraryPackage.OpenError.inaccessible }
        guard selection.id == library.id else { throw Failure.differentLibrary }
        let resolved = try resolve(selection.bookmark).url
        guard let endAccess = beginAccess(resolved) else { throw LibraryPackage.OpenError.inaccessible }
        let access = LibraryPackage.Access(endAccess)
        let location = try checkedLocation(resolved)
        guard location.directory.url.resolvingSymlinksInPath().path == library.url.resolvingSymlinksInPath().path else {
            throw Failure.differentLibrary
        }
        return try await LibraryPackage.session(for: library, at: location, access: access)
    }

    func select(_ url: URL, creating: Bool, expectedID: UUID?) async throws -> LibraryPackage.Descriptor {
        try Task.checkCancellation()
        // A panel can grant access directly, without a separate scope to balance.
        let endAccess = beginAccess(url)
        defer { endAccess?() }

        if creating {
            let destination = try destination(in: url)
            return try await LibraryPackage.create(destination, publish: publish) { location in
                try await select(location, expectedID: expectedID)
            }
        }
        return try await select(checkedLocation(url), expectedID: expectedID)
    }

    private func select(
        _ location: LibraryPackage.Location, expectedID: UUID?
    ) async throws -> LibraryPackage.Descriptor {
        let opened = try await LibraryPackage.open(location)
        if let expectedID, opened.id != expectedID { throw Failure.differentLibrary }
        try Task.checkCancellation()
        try save(opened, at: location)
        return opened
    }

    private func checkedLocation(_ url: URL) throws -> LibraryPackage.Location {
        let location: LibraryPackage.Location
        do {
            location = try LibraryPackage.Location(url)
        } catch {
            // A missing or malformed item in Trash must still receive the Trash response.
            if isInTrash(url) { throw Failure.inTrash }
            throw error
        }
        guard !isInTrash(url, actual: location.directory.url) else { throw Failure.inTrash }
        try location.verify()
        return location
    }

    private func isInTrash(_ url: URL, actual: URL? = nil) -> Bool {
        guard url.isFileURL, (url.host() ?? "").isEmpty else { return false }
        if trash.contains(url) { return true }
        let physical = actual ?? url.resolvingSymlinksInPath()
        return physical.path != url.path && trash.contains(physical)
    }

    private func destination(in parent: URL) throws -> LibraryPackage.Destination {
        guard parent.isFileURL, (parent.host() ?? "").isEmpty,
              parent.query() == nil, parent.fragment() == nil else { throw CocoaError(.fileWriteInvalidFileName) }

        // Check the selected path and the opened directory: an ancestor may be a symlink.
        let directory = try DirectoryHandle(parent, pinPath: true)
        let actual = directory.url
        guard !isInTrash(parent, actual: actual) else { throw Failure.inTrash }
        let components = parent.pathComponents + actual.pathComponents
        guard !components.contains(where: { $0.lowercased().hasSuffix(".library") }) else {
            throw Failure.nestedLibrary
        }

        let isMusic = parent.standardizedFileURL.path == musicDirectory.standardizedFileURL.path ||
            actual.path == musicDirectory.resolvingSymlinksInPath().path
        try directory.verifyIdentity()
        let folder = isMusic ? parent.appending(component: "sleeve", directoryHint: .isDirectory) : parent
        let url = folder.appending(component: "sleeve.library", directoryHint: .isDirectory)
        guard isMusic else { return .init(url: url, parent: directory) }
        do {
            let child = actual.appending(component: "sleeve", directoryHint: .isDirectory)
            return try .init(url: url, parent: DirectoryHandle(child, in: directory))
        } catch let error as POSIXError where error.code == .ENOENT {
            // Publish the new Music child and its package together, never an empty placeholder.
            return .init(url: url, parent: directory, enclosingFolder: "sleeve")
        } catch {
            throw Failure.invalidMusicFolder
        }
    }

    private func save(_ opened: LibraryPackage.Descriptor, at location: LibraryPackage.Location) throws {
        do {
            let selection = try Selection(id: opened.id, bookmark: make(opened.url))
            let data = try PropertyListEncoder().encode(selection)
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try location.verify()
            try data.write(to: file, options: .atomic)
        } catch LibraryPackage.OpenError.inaccessible {
            throw LibraryPackage.OpenError.inaccessible
        } catch {
            throw Failure.cannotSave
        }
    }
}
