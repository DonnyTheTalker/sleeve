import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct LibraryChooser: View {
    let startup: LibraryStartup
    @Binding var pendingPanel: NSOpenPanel?

    var body: some View {
        switch startup.phase {
        case .choosing:
            prompt("Choose Library", symbol: "opticaldisc") {
                Button("New Library…") { select(.create) }
                    .keyboardShortcut("n")
                Button("Open Library…") { select(.open) }
                    .keyboardShortcut("o")
                if startup.canCancelChoice {
                    Button("Cancel", action: startup.cancelChoice)
                        .keyboardShortcut(.cancelAction)
                }
            }
        case .busy:
            ProgressView()
                .accessibilityLabel("Loading library")
        case let .ready(library):
            if startup.hasStorage {
                LibraryWorkspace(startup: startup, library: library)
                    .id(library.id)
                    .id(library.url)
            } else {
                ArtistsView()
            }
        case .locate:
            prompt(
                "Locate Library", symbol: "folder.badge.questionmark",
                message: "Your last library is unavailable. It may have moved or be on a disconnected drive."
            ) {
                Button("Choose Another Library", action: startup.chooseAnother)
                Button("Locate Library…") { select(.locate) }
                    .keyboardShortcut(.defaultAction)
            }
        case let .failed(message):
            prompt("Library Unavailable", symbol: "exclamationmark.triangle", message: message) {
                Button("Try Again", action: startup.retryChoice)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func prompt(
        _ title: String, symbol: String, message: String? = nil, @ViewBuilder actions: () -> some View
    ) -> some View {
        VStack(spacing: 20) {
            Image(systemName: symbol)
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 28, weight: .semibold, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                if let message {
                    Text(message)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12, content: actions)
                VStack(spacing: 8, content: actions)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
        .padding(24)
    }

    private enum Selection {
        case create, open, locate
    }

    private func select(_ selection: Selection) {
        #if DEBUG
            if let fixture = startup.lifecycle {
                if selection == .create, let directory = fixture.newLibraryDirectory {
                    Task { await startup.create(in: directory) }
                }
                return
            }
        #endif
        guard startup.hasStorage, pendingPanel == nil,
              let window = NSApp.mainWindow, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = selection == .create
        panel.canChooseFiles = selection != .create
        panel.canCreateDirectories = selection == .create
        panel.treatsFilePackagesAsDirectories = false
        if selection == .create {
            panel.directoryURL = .musicDirectory
            panel.prompt = "Create Library"
            panel.message = """
            Choose your Music folder to create Music/sleeve/sleeve.library.
            Choose another folder to create sleeve.library directly inside it.
            """
        } else {
            panel.allowedContentTypes = [UTType(exportedAs: "app.sleeve.sleeve.library", conformingTo: .package)]
            panel.prompt = selection == .locate ? "Locate Library" : "Open Library"
            panel.message = "Select a .library package."
        }

        pendingPanel = panel
        panel.beginSheetModal(for: window) { response in
            Task {
                // Finder can supersede the sheet even after OK but before this task runs.
                guard pendingPanel === panel else { return }
                pendingPanel = nil
                guard response == .OK, let url = panel.url else { return }
                if selection == .create {
                    await startup.create(in: url)
                } else {
                    await startup.open(url)
                }
            }
        }
    }
}
