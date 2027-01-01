import AppKit
import SwiftUI

enum TrackRowID: Hashable {
    case header(Grade?)
    case track(AlbumRating.Position)
}

private struct TrackDropRegion: Equatable {
    let grade: Grade?
    let frame: CGRect
}

@MainActor
extension View {
    func trackDropRegion(_ id: TrackRowID, grade: Grade?, in drag: TrackDrag) -> some View {
        let space = drag.content
        // Measure in content coordinates so scrolling only changes one offset.
        return onGeometryChange(for: TrackDropRegion.self) { proxy in
            TrackDropRegion(grade: grade, frame: proxy.frame(in: .named(space)))
        } action: { region in
            drag.regions[id] = region
        }
    }
}

@MainActor
@Observable
final class TrackDrag {
    struct Hit {
        let target: TrackDropTarget
        let frame: CGRect?
    }

    struct BarGuard {
        static let margin: CGFloat = 10
        let start: CGPoint
        let cell: CGRect

        func blocks(_ point: CGPoint) -> Bool {
            let bounds = cell.insetBy(dx: -Self.margin, dy: -Self.margin)
            return bounds.contains(point) && hypot(point.x - start.x, point.y - start.y) < 20
        }
    }

    let space = UUID()
    let content = UUID()
    let barHeight: CGFloat = 40
    var scroll: ScrollGeometry?
    fileprivate var regions: [TrackRowID: TrackDropRegion] = [:]
    private(set) var source: TrackDropSource?
    private(set) var location = CGPoint.zero
    private(set) var isTracking = false
    private var barGuard: BarGuard?
    private var escapeMonitor: Any?

    var isInside: Bool {
        guard source != nil, let scroll else { return false }
        return CGRect(origin: .zero, size: scroll.containerSize).contains(location)
    }

    private func barCell(at point: CGPoint, count: Int, topMargin: CGFloat = 0) -> (index: Int, frame: CGRect)? {
        guard let scroll, count > 0 else { return nil }
        let size = scroll.containerSize
        let top = size.height - barHeight
        guard point.y >= top - topMargin, CGRect(origin: .zero, size: size).contains(point) else { return nil }
        let width = size.width / CGFloat(count)
        let index = min(Int(point.x / width), count - 1)
        return (index, CGRect(x: CGFloat(index) * width, y: top, width: width, height: barHeight))
    }

    func hit(at point: CGPoint, grades: [Grade?]) -> Hit? {
        guard let scroll, CGRect(origin: .zero, size: scroll.containerSize).contains(point) else { return nil }
        if let cell = barCell(at: point, count: grades.count) {
            guard barGuard?.blocks(point) != true else { return nil }
            return Hit(target: .tier(grades[cell.index]), frame: nil)
        }
        let offset = scroll.contentOffset.y
        let local = CGPoint(x: point.x, y: point.y + offset)
        guard let (id, region) = regions.first(where: { $0.value.frame.contains(local) }) else { return nil }
        let frame = region.frame.offsetBy(dx: 0, dy: -offset)
        guard case let .track(slot) = id, let grade = region.grade else {
            return Hit(target: .tier(region.grade), frame: frame)
        }
        let target: TrackDropTarget = point.y < frame.midY ? .before(grade, slot) : .after(grade, slot)
        return Hit(target: target, frame: frame)
    }

    func update(_ value: DragGesture.Value, track: StoredAlbum.Track, model: AlbumWorkspaceModel) {
        if !isTracking {
            isTracking = true
            guard !model.isBusy, let source = model.dropSource(for: track) else { return }
            self.source = source
            // A press just above the emerging bar can drift into it before the drag starts.
            let origin = barCell(at: value.startLocation, count: model.sections.count, topMargin: BarGuard.margin)
            barGuard = origin.map { BarGuard(start: value.startLocation, cell: $0.frame) }
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53, let self else { return event }
                MainActor.assumeIsolated { cancel() }
                return nil
            }
        }
        location = value.location
        if let barGuard, !barGuard.blocks(location) { self.barGuard = nil }
    }

    func cancel() {
        // Keep the gesture claimed until release, even if the pointer moves again after Escape.
        source = nil
        barGuard = nil
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
    }

    func reset() {
        cancel()
        isTracking = false
    }
}

struct TrackDragGesture: ViewModifier {
    let track: StoredAlbum.Track
    let model: AlbumWorkspaceModel
    let drag: TrackDrag

    @GestureState private var tracking = false

    func body(content: Content) -> some View {
        content
            .highPriorityGesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .named(drag.space))
                    .updating($tracking) { _, tracking, _ in tracking = true }
                    .onChanged { value in
                        drag.update(value, track: track, model: model)
                    }
                    .onEnded { value in
                        defer { drag.reset() }
                        guard !model.isBusy, let source = drag.source else { return }
                        let grades = model.sections.map(\.grade)
                        guard let hit = drag.hit(at: value.location, grades: grades) else { return }
                        Task { await model.drop(source, on: hit.target) }
                    }
            )
            .onChange(of: tracking) {
                if !tracking { drag.reset() }
            }
    }
}
