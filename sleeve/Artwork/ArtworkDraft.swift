import Foundation
import ImageIO
import Observation

struct ArtworkPreview: Sendable {
    let bitmap: CGImage
    let width: Int
    let height: Int

    @concurrent
    static func make(_ original: ArtworkOriginal, longestEdge: Int) async throws -> Self {
        try Task.checkCancellation()
        let size = min(longestEdge, max(original.width, original.height))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: size,
                                        kCGImageSourceShouldCacheImmediately: true]
        guard let source = CGImageSourceCreateWithData(original.data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw ArtworkOriginal.Failure.invalidImage }
        return Self(bitmap: image, width: original.width, height: original.height)
    }
}

enum ArtworkChange: Sendable {
    case replace(ArtworkOriginal)
    case clear
}

@MainActor
@Observable
final class ArtworkDraft {
    private enum Save { case editing, writing, finished, reload }
    private var save = Save.editing
    private var ticket: UUID?
    @ObservationIgnored private var reader: Task<Void, Never>?
    private let read: @Sendable (URL) async throws -> ArtworkOriginal
    private let hasOriginal: Bool
    private let current: ArtworkPreview?
    private(set) var preview: ArtworkPreview?
    private(set) var change: ArtworkChange?
    private(set) var error: String?
    var choosing = false

    init(
        current: ArtworkPreview? = nil, hasOriginal: Bool = false,
        read: @escaping @Sendable (URL) async throws -> ArtworkOriginal = ArtworkOriginal.read(from:)
    ) {
        self.current = current
        preview = current
        self.hasOriginal = hasOriginal
        self.read = read
    }

    var replacement: ArtworkOriginal? {
        if case let .replace(original) = change { original } else { nil }
    }

    var busy: Bool { choosing || ticket != nil || save == .writing }
    var editable: Bool { !busy && save == .editing }
    var canDismiss: Bool { !choosing && (save == .editing || save == .reload) }
    var canClear: Bool { replacement != nil || (hasOriginal && change == nil) }
    var isClearing: Bool {
        if case .clear = change { true } else { false }
    }

    var canSubmit: Bool { editable && change != nil }
    var unavailable: Bool { hasOriginal && change == nil && current == nil }

    func clear() {
        guard editable, canClear else { return }
        change = hasOriginal ? .clear : nil
        preview = nil
        error = nil
    }

    func beginImport() -> UUID? {
        guard editable else { return nil }
        // Choosing a replacement supersedes Clear even if the picker is cancelled.
        if isClearing {
            change = nil
            preview = current
        }
        error = nil
        ticket = UUID()
        return ticket
    }

    func cancelImport() {
        reader?.cancel()
        reader = nil
        ticket = nil
        choosing = false
    }

    @discardableResult
    func receive(_ url: URL?, ticket request: UUID?) -> Task<Void, Never>? {
        guard let request, ticket == request, reader == nil else { return nil }
        guard let url, url.isFileURL else {
            importFailed()
            ticket = nil
            return nil
        }
        return load(ticket: request) { [read] in try await read(url) }
    }

    func load(
        ticket request: UUID, using source: @escaping @Sendable () async throws -> ArtworkOriginal
    ) -> Task<Void, Never>? {
        guard ticket == request, reader == nil else { return nil }
        reader = Task {
            defer {
                if ticket == request {
                    ticket = nil
                    reader = nil
                }
            }
            guard ticket == request, !Task.isCancelled else { return }
            do {
                let original = try await source()
                let thumbnail = try await ArtworkPreview.make(original, longestEdge: 512)
                guard ticket == request, !Task.isCancelled else { return }
                change = .replace(original)
                preview = thumbnail
            } catch {
                if ticket == request, !Task.isCancelled { importFailed() }
            }
        }
        return reader
    }

    private func importFailed() {
        error = "Could not read this image."
    }

    /// The host registers the save before returning its task. Cancellation is not rollback.
    func submit(_ start: (ArtworkChange) -> Task<Bool, Never>?) -> Task<Bool, Never>? {
        guard canSubmit, let change else { return nil }
        save = .writing
        error = nil
        let write = start(change)
        return Task {
            let committed = await write?.value == true
            save = committed ? .finished : .reload
            if !committed { error = "Could not confirm changes. Reopen to check the saved image." }
            return committed
        }
    }
}
