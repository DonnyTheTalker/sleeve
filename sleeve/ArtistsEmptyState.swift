import Foundation

enum ArtistsEmptyState: Equatable {
    case emptyLibrary
    case noMatches

    init(filter: String) {
        self = filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .emptyLibrary : .noMatches
    }
}
