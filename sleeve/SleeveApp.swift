import AppKit
import SwiftUI

@main
@MainActor
struct SleeveApp: App {
    @NSApplicationDelegateAdaptor(SleeveAppDelegate.self) private var delegate
    @State private var pendingPanel: NSOpenPanel?

    private var startup: LibraryStartup { delegate.startup }

    #if DEBUG
        private let isAlbumDemo = ProcessInfo.processInfo.environment["SLEEVE_UI_TEST"] == "album"
    #else
        private let isAlbumDemo = false
    #endif

    var body: some Scene {
        Window("sleeve", id: "artists") {
            #if DEBUG
                if isAlbumDemo {
                    AlbumWorkspaceDemo()
                        .navigationTitle("Album Preview")
                        .frame(minWidth: 360, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
                        .preferredColorScheme(.dark)
                } else {
                    library
                }
            #else
                library
            #endif
        }
        .defaultSize(width: isAlbumDemo ? 1240 : 900, height: isAlbumDemo ? 820 : 600)
        .windowResizability(.contentMinSize)
        .commands { LibraryCommands() }
    }

    private var library: some View {
        LibraryChooser(startup: startup, pendingPanel: $pendingPanel)
            .frame(minWidth: 360, maxWidth: .infinity, minHeight: minimumHeight, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
            .preferredColorScheme(.dark)
            .alert(startup.manualEntry == nil ? "Rating changes" : "Add album", isPresented: Binding(
                get: { !startup.isSaving && startup.saveFailure != nil },
                set: { if !$0 { startup.acknowledgeSaveFailure() } }
            )) {
                Button("OK") {}
            } message: {
                Text(startup.saveFailure ?? "")
            }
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

    private var minimumHeight: CGFloat {
        if case .ready = startup.phase, startup.selectedAlbumID != nil { return 480 }
        return 320
    }
}

extension FocusedValues {
    @Entry var libraryCommand: LibraryCommand?
}

struct LibraryCommand {
    let title: String
    let isEnabled: Bool
    let perform: @MainActor () -> Void
}

private struct LibraryCommands: Commands {
    @FocusedValue(\.libraryCommand) private var command

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(command?.title ?? "Change Library…") { command?.perform() }
                .keyboardShortcut("o")
                .disabled(command?.isEnabled != true)
        }
    }
}

@MainActor
private final class SleeveAppDelegate: NSObject, NSApplicationDelegate {
    let startup = LibraryStartup()

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let deferred = startup.deferTermination { sender.reply(toApplicationShouldTerminate: $0) }
        return deferred ? .terminateLater : .terminateNow
    }
}
