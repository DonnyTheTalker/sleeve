import Foundation

enum LibrarySelection {
    case create, open, locate
}

extension LibraryStartup {
    enum Phase: Equatable {
        case choosing
        case busy
        case ready(LibraryPackage.Descriptor)
        case locate
        case failed(String)
    }

    var canChangeLibrary: Bool { isIdle && manualEntry == nil && artworkEdit == nil && !albumPage.isEditing }

    func accept(_ selection: LibrarySelection, url: URL?, from source: Phase) async {
        guard let url, phase == source, canChangeLibrary else { return }
        // A direct panel must not tear down the current workspace on Cancel.
        switch (source, selection) {
        case (.ready, .create), (.ready, .open): chooseAnother()
        case (.choosing, .create), (.choosing, .open), (.locate, .locate): break
        default: return
        }
        switch selection {
        case .create: await create(in: url)
        case .open, .locate: await open(url)
        }
    }
}

extension LibraryPackage.Session {
    @concurrent
    func hasCurrentPackage() async -> Bool {
        // The live session pins the package, its selected path and database identity.
        (try? artwork.files.verify()) != nil
    }
}
