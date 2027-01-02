import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct LibraryChooser: View {
    let startup: LibraryStartup
    @Binding var pendingPanel: NSOpenPanel?

    var body: some View {
        content.focusedSceneValue(\.libraryCommand, command)
    }

    /// Keep a single Command-O binding through launch, choosing and automatic reopen.
    private var command: LibraryCommand {
        let phase = startup.phase
        let available = pendingPanel == nil && startup.canChangeLibrary
        if phase == .choosing {
            return LibraryCommand(title: "Open Library…", isEnabled: available) {
                guard startup.phase == .choosing else { return }
                select(.open)
            }
        }
        let ready = if case .ready = phase { true } else { false }
        return LibraryCommand(title: "Change Library…", isEnabled: ready && available) {
            guard ready, startup.phase == phase, pendingPanel == nil else { return }
            startup.chooseAnother()
        }
    }

    @ViewBuilder private var content: some View {
        switch startup.phase {
        case .choosing:
            prompt("Choose Library", symbol: "opticaldisc") {
                Button("New Library…") { select(.create) }
                    .keyboardShortcut("n")
                Button("Open Library…") { select(.open) }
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
                    .environment(\.libraryActions, actions(for: library))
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

    private func actions(for library: LibraryPackage.Descriptor) -> LibraryActions? {
        guard startup.canChangeLibrary, pendingPanel == nil else { return nil }
        return LibraryActions(
            create: { select(.create, from: library) },
            open: { select(.open, from: library) },
            reveal: {
                Task {
                    await startup.revealLibrary(library) { url in
                        #if DEBUG
                            guard startup.lifecycle == nil else { return }
                        #endif
                        guard pendingPanel == nil else { return }
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
            }
        )
    }

    private func select(_ selection: LibrarySelection, from library: LibraryPackage.Descriptor? = nil) {
        let phase = library.map(LibraryStartup.Phase.ready) ?? (selection == .locate ? .locate : .choosing)
        guard startup.hasStorage, startup.phase == phase, startup.canChangeLibrary, pendingPanel == nil else { return }
        #if DEBUG
            if let fixture = startup.lifecycle {
                let url: URL? = switch selection {
                case .create: library == nil ? fixture.newLibraryDirectory : fixture.menuLibraryDirectory
                case .open:
                    fixture.newLibraryDirectory?.appending(component: "sleeve.library", directoryHint: .isDirectory)
                case .locate: nil
                }
                Task { await startup.accept(selection, url: url, from: phase) }
                return
            }
        #endif
        guard let window = NSApp.mainWindow, window.attachedSheet == nil else { return }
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
                await startup.accept(selection, url: response == .OK ? panel.url : nil, from: phase)
            }
        }
    }
}
