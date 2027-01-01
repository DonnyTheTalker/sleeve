import AppKit
import SwiftUI

struct ManualPasteShortcut: NSViewRepresentable {
    let isPresenting: Bool
    let perform: () -> Bool

    func handle(_ event: NSEvent, windowNumber: Int) -> Bool {
        guard event.type == .keyDown, event.windowNumber == windowNumber,
              event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
        else { return false }
        // Some layouts remap letters while Command is held.
        if isPresenting { return event.characters == "\r" }
        return event.characters?.lowercased() == "v" && perform()
    }

    final class Monitor: NSView {
        var shortcut: ManualPasteShortcut?
        var token: Any?
    }

    func makeNSView(context _: Context) -> Monitor {
        let view = Monitor()
        // Run before Edit > Paste. Returning the event keeps native selection and undo intact.
        view.token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            let handled = MainActor.assumeIsolated {
                guard let view, let shortcut = view.shortcut, let window = view.window,
                      window.isKeyWindow, event.window === window, window.attachedSheet == nil
                else { return false }
                return shortcut.handle(event, windowNumber: window.windowNumber)
            }
            return handled ? nil : event
        }
        return view
    }

    func updateNSView(_ view: Monitor, context _: Context) {
        view.shortcut = self
    }

    static func dismantleNSView(_ view: Monitor, coordinator _: ()) {
        if let token = view.token { NSEvent.removeMonitor(token) }
        view.shortcut = nil
    }
}

extension ManualPasteRequest {
    static func fromKeyboard(
        discs: [ManualAlbumDraft.Disc], focus: ManualFocus?, readPaste: () -> String
    ) -> Self? {
        guard let focus, let index = discs.firstIndex(where: focus.belongsToDisc) else { return nil }
        let source = readPaste()
        let first = source.drop(while: \.isWhitespace)
        guard first.drop(while: { !$0.isNewline }).contains(where: { !$0.isWhitespace }) else { return nil }
        return Self(disc: discs[index], number: index + 1, source: source, previousFocus: focus)
    }

    func cancel(current: inout Self?, focus: inout ManualFocus?) {
        guard current?.id == id else { return }
        current = nil
        focus = previousFocus
    }
}
