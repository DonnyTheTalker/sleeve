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

        guard !isInTrash(resolved.url) else { return nil }
        let opened: LibraryPackage.Descriptor
        do {
            opened = try await LibraryPackage.open(at: resolved.url)
        } catch LibraryPackage.OpenError.missing, LibraryPackage.OpenError.inaccessible {
            return nil
        }
        guard opened.id == selection.id else { return nil }
        if resolved.stale { try save(opened) }
        return opened
    }

    func writer(for library: LibraryPackage.Descriptor) async throws -> DatabaseQueue {
        guard let selection = try await load() else { throw LibraryPackage.OpenError.inaccessible }
        guard selection.id == library.id else { throw Failure.differentLibrary }
        let resolved = try resolve(selection.bookmark).url
        guard let endAccess = beginAccess(resolved) else { throw LibraryPackage.OpenError.inaccessible }
        let access = LibraryPackage.Access(endAccess)
        guard !isInTrash(resolved) else { throw Failure.inTrash }
        guard resolved.resolvingSymlinksInPath().path == library.url.resolvingSymlinksInPath().path else {
            throw Failure.differentLibrary
        }
        return try await LibraryPackage.writer(for: .init(url: resolved, id: library.id), access: access)
    }

    func select(_ url: URL, creating: Bool, expectedID: UUID?) async throws -> LibraryPackage.Descriptor {
        try Task.checkCancellation()
        // A panel can grant access directly, without a separate scope to balance.
        let endAccess = beginAccess(url)
        defer { endAccess?() }

        let target: URL
        if creating {
            target = try destination(in: url)
            try await LibraryPackage.create(at: target)
        } else {
            guard !isInTrash(url) else { throw Failure.inTrash }
            target = url
        }
        let opened = try await LibraryPackage.open(at: target)
        if let expectedID, opened.id != expectedID { throw Failure.differentLibrary }
        try Task.checkCancellation()
        try save(opened)
        return opened
    }

    private func isInTrash(_ url: URL, actual: URL? = nil) -> Bool {
        guard url.isFileURL, (url.host() ?? "").isEmpty else { return false }
        if trash.contains(url) { return true }
        let physical = actual ?? url.resolvingSymlinksInPath()
        return physical.path != url.path && trash.contains(physical)
    }

    private func destination(in parent: URL) throws -> URL {
        guard parent.isFileURL, (parent.host() ?? "").isEmpty,
              parent.query() == nil, parent.fragment() == nil else { throw CocoaError(.fileWriteInvalidFileName) }
        let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(directory) }

        // Check the selected path and the opened directory: an ancestor may be a symlink.
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(directory, F_GETPATH, &buffer) == 0,
              let end = buffer.firstIndex(of: 0),
              let path = String(validating: buffer[..<end], as: UTF8.self) else { throw CocoaError(.fileReadUnknown) }
        let actual = URL(filePath: path, directoryHint: .isDirectory)
        guard !isInTrash(parent, actual: actual) else { throw Failure.inTrash }
        let components = parent.pathComponents + actual.pathComponents
        guard !components.contains(where: { $0.lowercased().hasSuffix(".library") }) else {
            throw Failure.nestedLibrary
        }

        var folder = parent
        let isMusic = parent.standardizedFileURL.path == musicDirectory.standardizedFileURL.path ||
            actual.path == musicDirectory.resolvingSymlinksInPath().path
        if isMusic {
            var entry = stat()
            guard mkdirat(directory, "sleeve", 0o700) == 0 || errno == EEXIST,
                  fstatat(directory, "sleeve", &entry, AT_SYMLINK_NOFOLLOW) == 0,
                  entry.st_mode & S_IFMT == S_IFDIR else { throw Failure.invalidMusicFolder }
            folder = parent.appending(component: "sleeve", directoryHint: .isDirectory)
        }
        return folder.appending(component: "sleeve.library", directoryHint: .isDirectory)
    }

    private func save(_ opened: LibraryPackage.Descriptor) throws {
        do {
            let selection = try Selection(id: opened.id, bookmark: make(opened.url))
            let data = try PropertyListEncoder().encode(selection)
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            throw Failure.cannotSave
        }
    }
}
