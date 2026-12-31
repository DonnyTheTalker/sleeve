@testable import sleeve
import SwiftUI
import XCTest

final class ArtistsLayoutTests: XCTestCase {
    @MainActor
    func testEmptyArtistsFitsNarrowAndRegularWindows() throws {
        let controller = NSHostingController(rootView: ArtistsView())
        let window = NSWindow(contentViewController: controller)
        window.appearance = NSAppearance(named: .darkAqua)

        for size in [CGSize(width: 360, height: 320), CGSize(width: 900, height: 600)] {
            let fit = controller.sizeThatFits(in: size)
            XCTAssertLessThanOrEqual(fit.width, size.width)
            XCTAssertLessThanOrEqual(fit.height, size.height)

            window.setContentSize(size)
            let view = controller.view
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.bounds.size, size)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = NSImage(size: size)
            image.addRepresentation(bitmap)
            let attachment = XCTAttachment(image: image)
            attachment.name = "Artists - \(Int(size.width)) x \(Int(size.height))"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
