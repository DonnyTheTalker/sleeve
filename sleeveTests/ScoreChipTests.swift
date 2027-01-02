@testable import sleeve
import SwiftUI
import XCTest

final class ScoreChipTests: XCTestCase {
    @MainActor
    func testSelectedChipsMatchTrackBands() throws {
        let scores: [Score?] = [.tierS, .tierA, .tierB, .tierC, .tierD, nil]
        for score in scores {
            let renderer = ImageRenderer(content: HStack(spacing: 0) {
                ScoreChip(score: score, size: 32, active: true)
                TrackBand.color(score).frame(width: 32, height: 32)
            })
            renderer.scale = 2
            let bitmap = try NSBitmapImageRep(cgImage: XCTUnwrap(renderer.cgImage))
            let label = score?.rawValue ?? "?"
            // Sample the flat interiors, clear of the letter and rounded corners.
            let chip = try XCTUnwrap(bitmap.colorAt(x: 8, y: 32)?.usingColorSpace(.sRGB))
            let band = try XCTUnwrap(bitmap.colorAt(x: 96, y: 32)?.usingColorSpace(.sRGB))
            XCTAssertEqual(chip.redComponent, band.redComponent, accuracy: 0.01, label)
            XCTAssertEqual(chip.greenComponent, band.greenComponent, accuracy: 0.01, label)
            XCTAssertEqual(chip.blueComponent, band.blueComponent, accuracy: 0.01, label)
        }
    }
}
