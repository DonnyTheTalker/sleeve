import SwiftUI

@main
@MainActor
struct SleeveApp: App {
    var body: some Scene {
        Window("sleeve", id: "artists") {
            ArtistsView()
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 900, height: 600)
        .windowResizability(.contentMinSize)
    }
}
