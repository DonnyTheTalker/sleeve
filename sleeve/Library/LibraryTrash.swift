import Darwin
import Foundation

struct LibraryTrash: Sendable {
    var relationship: @Sendable (URL) -> FileManager.URLRelationship? = { url in
        var result = FileManager.URLRelationship.other
        let files = FileManager.default
        let known = (try? files.getRelationship(&result, of: .trashDirectory, in: [], toItemAt: url)) != nil
        return known ? result : nil
    }

    var home: @Sendable () -> URL? = { LibraryTrash.accountHome }
    var volume: @Sendable (URL) -> URL? = { try? $0.resourceValues(forKeys: [.volumeURLKey]).volume }
    var userID = getuid()

    func contains(_ url: URL) -> Bool {
        let relation = relationship(url)
        if relation == .contains || relation == .same { return true }

        // The sandbox can report a different Trash or deny the relationship query.
        let path = url.pathComponents
        func matches(_ root: URL, _ suffix: [String]) -> Bool {
            if path.starts(with: root.pathComponents + suffix) { return true }
            // The opened directory and the account or volume root can use different aliases.
            let resolvedRoot = root.resolvingSymlinksInPath().pathComponents
            return url.resolvingSymlinksInPath().pathComponents.starts(with: resolvedRoot + suffix)
        }
        if path.contains(".Trash"), let home = home(), matches(home, [".Trash"]) { return true }
        if path.contains(".Trashes"), let volume = volume(url) {
            return matches(volume, [".Trashes", String(userID)])
        }
        return false
    }

    /// The app's home directory may be its container, not the account's home.
    private static let accountHome: URL? = {
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        let size = max(sysconf(_SC_GETPW_R_SIZE_MAX), 16384)
        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: size) { buffer in
            guard let base = buffer.baseAddress,
                  getpwuid_r(getuid(), &entry, base, size, &result) == 0,
                  result != nil, let path = entry.pw_dir else { return nil }
            return URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
        }
    }()
}
