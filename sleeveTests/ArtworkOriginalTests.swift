import CoreGraphics
import Foundation
import ImageIO
@testable import sleeve
import Testing
import UniformTypeIdentifiers

func sampleArtwork(_ shade: CGFloat = 0.3) throws -> Data {
    let context = try #require(CGContext(data: nil, width: 7, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: shade, green: 0.5, blue: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 7, height: 3))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
}

final class ArtworkOriginalTests {
    private let files = FileManager.default
    private let root = URL.temporaryDirectory.appending(component: UUID().uuidString)

    init() throws {
        try files.createDirectory(at: root, withIntermediateDirectories: false)
    }

    deinit { try? files.removeItem(at: root) }

    @Test
    func snapshotsTinyOriginalBeforeSourceChanges() async throws {
        let file = root.appending(component: "Source ? #1 %.bin")
        let bytes = try sampleArtwork()
        try bytes.write(to: file)
        let image = try await ArtworkOriginal.read(from: file)
        try sampleArtwork(0.9).write(to: file)
        #expect(image.data == bytes)
        #expect(image.width == 7)
        #expect(image.height == 3)
    }

    @Test
    func refusesInvalidAndTruncatedInput() async throws {
        let bytes = try sampleArtwork()
        let file = root.appending(component: "Image.png")
        for data in [Data(), Data("not an image".utf8), Data(bytes.prefix(36)), Data(bytes.prefix(bytes.count / 2))] {
            try data.write(to: file)
            await #expect(throws: (any Error).self) { try await ArtworkOriginal.read(from: file) }
        }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 128 << 20)
        try handle.close()
        await #expect(throws: (any Error).self) { try await ArtworkOriginal.read(from: file) }
    }

    @Test
    func refusesRedirectsAndSpecialFiles() async throws {
        let file = root.appending(component: "Image")
        let link = root.appending(component: "Link")
        let parent = root.appending(component: "Parent")
        let pipe = root.appending(component: "Pipe")
        try sampleArtwork().write(to: file)
        try files.createSymbolicLink(at: link, withDestinationURL: file)
        try files.createSymbolicLink(at: parent, withDestinationURL: root)
        try #require(mkfifo(pipe.path, 0o600) == 0)
        let remote = try #require(URL(string: "https://example.invalid/x.png"))
        let invalid = try #require(URL(string: file.absoluteString + "%00.png"))
        for url in [link, parent.appending(component: "Image"), pipe, root, remote, invalid] {
            await #expect(throws: (any Error).self) { try await ArtworkOriginal.read(from: url) }
        }
        #expect(try Data(contentsOf: file) == sampleArtwork())
    }
}
