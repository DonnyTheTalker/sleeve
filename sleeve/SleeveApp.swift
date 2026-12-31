import SwiftUI

@main
@MainActor
struct SleeveApp: App {
    @State private var startup = LibraryStartup()

    var body: some Scene {
        Window("sleeve", id: "artists") {
            LibraryChooser(startup: startup)
                .frame(minWidth: 360, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
                .preferredColorScheme(.dark)
                .task { await startup.start() }
        }
        .defaultSize(width: 900, height: 600)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .newItem) {
                if case .ready = startup.phase {
                    Button("Change Library…", action: startup.chooseAnother)
                        .keyboardShortcut("o")
                }
            }
        }
    }
}
