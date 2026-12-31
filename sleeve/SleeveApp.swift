import AppKit
import SwiftUI

@main
@MainActor
struct SleeveApp: App {
    @State private var startup = LibraryStartup()
    @State private var pendingPanel: NSOpenPanel?

    var body: some Scene {
        Window("sleeve", id: "artists") {
            LibraryChooser(startup: startup, pendingPanel: $pendingPanel)
                .frame(minWidth: 360, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
                .preferredColorScheme(.dark)
                .handlesExternalEvents(preferring: ["file:"], allowing: ["file:"])
                .onOpenURL { url in
                    guard startup.hasStorage, url.isFileURL else { return }
                    let panel = pendingPanel
                    pendingPanel = nil
                    startup.openFromFinder(url)
                    panel?.cancel(nil)
                }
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
