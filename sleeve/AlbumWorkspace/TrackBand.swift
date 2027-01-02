import SwiftUI

enum TrackBand {
    static func color(_ score: Score?) -> Color {
        guard let score else { return Color(red: 0.42, green: 0.42, blue: 0.44) }
        return palette(score).fill
    }

    static func artistText(_ score: Score) -> Color {
        palette(score).artistText
    }

    /// Pairs each band fill with a lighter shade of the same hue for text on dark rows.
    private static func palette(_ score: Score) -> (fill: Color, artistText: Color) {
        switch score {
        case .tierS: (Color(red: 0.82, green: 0.23, blue: 0.14), Color(red: 1.00, green: 0.45, blue: 0.37))
        case .tierA: (Color(red: 0.74, green: 0.35, blue: 0.03), Color(red: 1.00, green: 0.69, blue: 0.43))
        case .tierB: (Color(red: 0.13, green: 0.52, blue: 0.30), Color(red: 0.42, green: 0.88, blue: 0.62))
        case .tierC: (Color(red: 0.13, green: 0.45, blue: 0.75), Color(red: 0.42, green: 0.72, blue: 1.00))
        case .tierD: (Color(red: 0.34, green: 0.36, blue: 0.56), Color(red: 0.67, green: 0.70, blue: 1.00))
        }
    }
}
