@testable import sleeve
import SwiftUI
import XCTest

final class ArtistsLayoutTests: XCTestCase {
    @MainActor
    func testEmptyArtistsFitsNarrowAndRegularWindows() throws {
        let sizes = [CGSize(width: 360, height: 320), CGSize(width: 900, height: 600)]
        try render(ArtistsView(), named: "Artists", sizes: sizes)
        let empty = ArtistsView(artists: [], filter: .constant(""), addAlbum: {}, openAlbum: { _ in })
        try render(empty, named: "Empty library", sizes: sizes)
        let filtered = ArtistsView(artists: syntheticArtists, filter: .constant("No match"),
                                   addAlbum: {}, openAlbum: { _ in })
        try render(filtered, named: "No matches", sizes: sizes)
    }

    @MainActor
    func testSavedArtistsFitNarrowRegularAndWideWindows() throws {
        let grid = ArtistsView(artists: syntheticArtists, filter: .constant(""), addAlbum: {}, openAlbum: { _ in })
        let sizes = [CGSize(width: 360, height: 320), CGSize(width: 900, height: 600),
                     CGSize(width: 1440, height: 900)]
        try render(grid, named: "Saved artists", sizes: sizes) { bitmap in
            XCTAssertTrue(self.containsScore(bitmap), "The first scored album should be visible without scrolling")
        }
    }

    @MainActor
    func testManualAlbumSheetCoversTheGridAtMinimumAndDeskSizes() throws {
        let artists = syntheticArtists
        let grid = ArtistsView(artists: artists, filter: .constant(""), addAlbum: {}, openAlbum: { _ in })
        let url = URL(filePath: "/Test.library", directoryHint: .isDirectory)
        let library = LibraryPackage.Descriptor(url: url, id: UUID())
        let sheet = grid.manualAlbumSheet(for: .init(library: library)) { _ in
            ManualAlbumView(artists: artists, isSaving: false, cancel: {}, submit: { _ in })
        }
        let sizes = [CGSize(width: 360, height: 320), CGSize(width: 900, height: 600)]
        try render(sheet, named: "Manual album", sizes: sizes) { bitmap in
            XCTAssertFalse(self.containsScore(bitmap), "The artist's score should be hidden behind the editor")
        }
    }

    private var syntheticArtists: [LibraryArtist] {
        func artist(_ name: String) -> StoredAlbum.Artist {
            StoredAlbum.Artist(id: UUID(), name: name)
        }

        func album(
            _ artist: StoredAlbum.Artist, _ title: String, _ year: Int?,
            score: Score? = nil, progress: (rated: Int, total: Int) = (0, 3)
        ) -> AlbumStore.Summary {
            AlbumStore.Summary(id: UUID(), editionID: UUID(), title: title, year: year, credits: [artist],
                               score: score, ratedCount: progress.rated, trackCount: progress.total)
        }

        let arc = artist("Arc Light and the Midnight Orchestra from the Northern Coast")
        let brass = artist("Brass")
        let title = "A Very Long Album Title That Must Leave Room for the Year and Score"
        let summaries = [album(arc, title, 1990, score: .tierS, progress: (1, 3)),
                         album(arc, "Low Tide", 1991, progress: (1, 3)),
                         album(arc, "Lines", 1992),
                         album(arc, "Glass", 1993, score: .tierB),
                         album(arc, "Crossfade", 1994, progress: (3, 3)),
                         album(arc, "B Side", 1995, score: .tierC),
                         album(arc, "After Hours", nil, progress: (2, 3)),
                         album(brass, "Signal", 2011, score: .tierA),
                         album(brass, "Shore", nil, progress: (0, 0)),
                         album(artist("City Index"), "Line Break", nil, progress: (5, 6)),
                         album(artist("Drift Lines"), "Third Wave", 2007, score: .tierC),
                         album(artist("Echo Field"), "Mirror", 2012, progress: (1, 4)),
                         album(artist("Frame"), "Soft Cut", 2021, score: .tierD)]
        return LibraryArtist.grouped(summaries)
    }

    @MainActor
    private func containsScore(_ bitmap: NSBitmapImageRep) -> Bool {
        // Only the first album has a red S.
        for row in stride(from: 0, to: bitmap.pixelsHigh, by: 3) {
            for column in stride(from: 0, to: bitmap.pixelsWide, by: 3) {
                guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { continue }
                if color.redComponent > 0.8, color.redComponent - color.greenComponent > 0.4 { return true }
            }
        }
        return false
    }

    @MainActor
    private func render(
        _ artists: some View, named name: String, sizes: [CGSize], check: (NSBitmapImageRep) -> Void = { _ in }
    ) throws {
        let controller = NSHostingController(rootView: artists)
        let window = NSWindow(contentViewController: controller)
        window.appearance = NSAppearance(named: .darkAqua)

        for size in sizes {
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
            attachment.name = "\(name) - \(Int(size.width)) x \(Int(size.height))"
            attachment.lifetime = .keepAlways
            add(attachment)
            check(bitmap)
        }
    }
}
