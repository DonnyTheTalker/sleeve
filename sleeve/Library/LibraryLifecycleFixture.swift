#if DEBUG
    import AppKit
    import GRDB

    struct LibraryLifecycleFixture {
        let newLibraryDirectory: URL?
        let bookmarks: LibraryBookmarks
        private let seedPackage: URL?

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
                seedPackage = ProcessInfo.processInfo.environment["SLEEVE_UI_TEST_SEED_ALBUM"] == "1" ? package : nil
            } else {
                let files = FileManager.default
                guard let folder = try? files.attributesOfItem(atPath: root.path),
                      folder[.type] as? FileAttributeType == .typeDirectory,
                      let selection = try? files.attributesOfItem(atPath: file.path),
                      selection[.type] as? FileAttributeType == .typeRegular else { return nil }
                newLibraryDirectory = nil
                seedPackage = nil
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

        func seedIfRequested(_ library: LibraryPackage.Descriptor) async throws {
            guard let seedPackage else { return }
            guard library.url == seedPackage,
                  library.url.resolvingSymlinksInPath().path == seedPackage.path
            else {
                throw CocoaError(.fileWriteNoPermission)
            }

            let credits = [StoredAlbum.Artist(id: UUID(), name: "Paper Coast")]
            let tracks = ["Blue Hour", "High Water", "Low Tide"].enumerated().map { index, title in
                let recording = StoredAlbum.Recording(id: UUID(), title: title, durationSeconds: nil, credits: credits)
                return StoredAlbum.Track(disc: 1, position: index + 1, recording: recording)
            }
            let album = StoredAlbum(id: UUID(), title: "Sound Lines", year: 2016, credits: credits,
                                    edition: .init(id: UUID(), title: nil, tracks: tracks))
            let writer = try await bookmarks.writer(for: library)
            do {
                try await AlbumStore(writer: writer).insert(album)
            } catch {
                try? writer.close()
                throw error
            }
            try writer.close()
        }
    }
#endif
