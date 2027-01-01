#if DEBUG
    import Foundation
    import ImageIO
    import Observation
    import UniformTypeIdentifiers

    /// A fresh lifecycle session can exercise the reader without opening a system panel.
    @MainActor
    @Observable
    final class ArtworkFixture {
        /// A missing environment injection in a test window must not expose a system panel.
        static let testing = ProcessInfo.processInfo.environment["SLEEVE_UI_TEST"] != nil

        private let root: URL?
        private var samples: [Sample] = []

        init(_ lifecycle: LibraryLifecycleFixture, names: String?) {
            root = lifecycle.newLibraryDirectory
            guard root != nil, let names, names.utf8.count <= 256 else { return }
            let fields = names.split(separator: ",", omittingEmptySubsequences: false)
            let values = fields.compactMap { Sample(rawValue: String($0)) }
            guard fields.count <= 32, values.count == fields.count else { return }
            samples = values
        }

        var available: Bool { !samples.isEmpty }

        @discardableResult
        func pick(into draft: ArtworkDraft) -> Task<Void, Never>? {
            guard let root, available, let ticket = draft.beginImport() else { return nil }
            let sample = samples.removeFirst()
            return draft.load(ticket: ticket) { try await sample.read(in: root) }
        }
    }

    private enum Sample: String, Sendable {
        case red, green, blue, invalid

        @concurrent
        func read(in root: URL) async throws -> ArtworkOriginal {
            try Task.checkCancellation()
            let data = try bytes()
            let folder = try DirectoryHandle(root)
            let name = UUID().uuidString + ".png"
            let flags = O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW
            let descriptor = openat(folder.descriptor, name, flags, 0o600)
            guard descriptor >= 0 else { throw ArtworkOriginal.Failure.invalidFile }
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? file.close() }
            let result: ArtworkOriginal?
            do {
                try file.write(contentsOf: data)
                try folder.verifyIdentity()
                result = try await ArtworkOriginal.read(from: root.appending(component: name))
            } catch {
                result = nil
            }
            var held = stat()
            let entry = try folder.identity(of: name, type: S_IFREG)
            guard fstat(descriptor, &held) == 0, held.st_dev == entry.device, held.st_ino == entry.inode,
                  unlinkat(folder.descriptor, name, 0) == 0, let result
            else { throw ArtworkOriginal.Failure.invalidFile }
            return result
        }

        private func bytes() throws -> Data {
            if self == .invalid { return Data([0]) }
            let width = self == .red ? 7 : (self == .green ? 3 : 9)
            let height = self == .red ? 3 : (self == .green ? 7 : 9)
            let data = NSMutableData()
            guard let pixels = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                let target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
            else { throw ArtworkOriginal.Failure.invalidImage }
            pixels.setFillColor(red: self == .red ? 1 : 0, green: self == .green ? 1 : 0,
                                blue: self == .blue ? 1 : 0, alpha: 1)
            pixels.fill(CGRect(x: 0, y: 0, width: width, height: height))
            guard let image = pixels.makeImage() else { throw ArtworkOriginal.Failure.invalidImage }
            CGImageDestinationAddImage(target, image, nil)
            guard CGImageDestinationFinalize(target) else { throw ArtworkOriginal.Failure.invalidImage }
            return data as Data
        }
    }
#endif
