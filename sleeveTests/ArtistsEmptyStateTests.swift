@testable import sleeve
import Testing

struct ArtistsEmptyStateTests {
    @Test(arguments: ["", "   ", "\t\n", "\u{00A0}"])
    func blankFilterShowsEmptyLibrary(_ filter: String) {
        #expect(ArtistsEmptyState(filter: filter) == .emptyLibrary)
    }

    @Test(arguments: ["A", "  Echo  ", "\u{97F3}"])
    func nonblankFilterShowsNoMatches(_ filter: String) {
        #expect(ArtistsEmptyState(filter: filter) == .noMatches)
    }
}
