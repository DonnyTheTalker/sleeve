#if DEBUG
    import AppKit

    struct LibraryLifecycleFixture {
        let newLibraryDirectory: URL?
        let bookmarks: LibraryBookmarks

        init?(mode: String?, session: String?) {
            guard mode == "lifecycle" || mode == "lifecycle-reopen",
                  let session, let id = UUID(uuidString: session), session == id.uuidString else { return nil }
            let root = URL.temporaryDirectory.resolvingSymlinksInPath()
                .appending(component: "sleeve-lifecycle-\(id.uuidString)", directoryHint: .isDirectory)
            let file = root.appending(component: "LastLibrary.plist", directoryHint: .notDirectory)
            let package = root.appending(component: "sleeve.library", directoryHint: .isDirectory)

            if mode == "lifecycle" {
                guard mkdir(root.path, 0o700) == 0 else { return nil }
                newLibraryDirectory = root
            } else {
                let files = FileManager.default
                guard let folder = try? files.attributesOfItem(atPath: root.path),
                      folder[.type] as? FileAttributeType == .typeDirectory,
                      let selection = try? files.attributesOfItem(atPath: file.path),
                      selection[.type] as? FileAttributeType == .typeRegular else { return nil }
                newLibraryDirectory = nil
                _ = NotificationCenter.default.addObserver(
                    forName: NSApplication.willTerminateNotification, object: nil, queue: nil
                ) { _ in
                    try? FileManager.default.removeItem(at: root)
                }
            }

            var store = LibraryBookmarks(file: file, musicDirectory: root.appending(component: "Music"))
            // A real security-scoped bookmark can follow a package moved outside the fixture.
            let resolve = store.resolve
            store.resolve = { data in
                let resolved = try resolve(data)
                guard resolved.url.path == package.path else { throw CocoaError(.fileReadNoPermission) }
                return resolved
            }
            bookmarks = store
        }
    }
#endif
