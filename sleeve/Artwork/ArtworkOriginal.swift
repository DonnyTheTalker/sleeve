import CryptoKit
import Darwin
import Foundation
import ImageIO

struct ArtworkOriginal: Sendable {
    enum Failure: Error {
        case invalidURL
        case invalidFile
        case changedFile
        case invalidImage
    }

    private static let byteLimit = 64 * 1024 * 1024
    private static let pixelLimit = 32 * 1024 * 1024

    let data: Data
    let digest: Data
    let width: Int
    let height: Int

    static func read(from source: URL) async throws -> ArtworkOriginal {
        try Task.checkCancellation()
        let url = source.absoluteURL
        guard url.isFileURL, (url.host() ?? "").isEmpty, url.query() == nil, url.fragment() == nil,
              url.path.hasPrefix("/"), !url.pathComponents.contains(".."),
              url.path(percentEncoded: false) == url.path else { throw Failure.invalidURL }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let data = try snapshot(in: AT_FDCWD, name: physicalPath(url.path))
        try Task.checkCancellation()
        return try ArtworkOriginal(data: data)
    }

    /// Expand only macOS temporary directory aliases, never links in user-controlled components.
    private static func physicalPath(_ path: String) -> String {
        for root in ["/var", "/tmp"] where path.hasPrefix(root + "/") {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: root)) == "private" + root {
                return "/private" + path
            }
        }
        return path
    }

    /// Read a bounded, owned snapshot. Never retain a provider URL or a mapping of the source.
    static func snapshot(in directory: Int32, name: String) throws -> Data {
        var entry = stat()
        guard fstatat(directory, name, &entry, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              entry.st_mode & S_IFMT == S_IFREG, entry.st_nlink == 1 else { throw Failure.invalidFile }
        let flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY
        let descriptor = openat(directory, name, flags)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var before = stat()
        guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_dev == entry.st_dev, before.st_ino == entry.st_ino,
              before.st_nlink == 1, before.st_size > 0, before.st_size <= byteLimit
        else { throw Failure.invalidFile }
        guard let data = try file.read(upToCount: Int(before.st_size) + 1), data.count == before.st_size else {
            throw Failure.changedFile
        }
        var after = stat()
        guard fstatat(directory, name, &after, AT_SYMLINK_NOFOLLOW_ANY) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard after.st_dev == before.st_dev, after.st_ino == before.st_ino,
              after.st_nlink == 1, after.st_size == before.st_size,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec
        else { throw Failure.changedFile }
        try file.close()
        return data
    }

    init(data input: Data) throws {
        guard !input.isEmpty, input.count <= Self.byteLimit else { throw Failure.invalidImage }
        let data = input.withUnsafeBytes { Data($0) }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1 ... 16384).contains(width), (1 ... 16384).contains(height),
              width <= Self.pixelLimit / height,
              let decoded = CGImageSourceCreateImageAtIndex(source, 0, options),
              decoded.width == width, decoded.height == height,
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw Failure.invalidImage }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let rotated = (5 ... 8).contains(orientation)
        self.width = rotated ? height : width
        self.height = rotated ? width : height
        self.data = data
        digest = Data(SHA256.hash(data: data))
    }
}
