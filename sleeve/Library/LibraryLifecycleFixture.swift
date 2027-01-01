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

            func album(
                _ artist: StoredAlbum.Artist, id: UUID, title: String, year: Int?, songs: [String]
            ) -> StoredAlbum {
                let credits = [artist]
                let tracks = songs.enumerated().map { index, song in
                    let recording = StoredAlbum.Recording(
                        id: UUID(), title: song, durationSeconds: nil, credits: credits
                    )
                    return StoredAlbum.Track(disc: 1, position: index + 1, recording: recording)
                }
                return StoredAlbum(id: id, title: title, year: year, credits: credits,
                                   edition: .init(id: UUID(), title: nil, tracks: tracks))
            }

            // Stable IDs let the UI tests check release order independently of row indices.
            let coast = StoredAlbum.Artist(id: UUID(), name: "Paper Coast")
            let soundLines = album(
                coast, id: UUID(uuidString: "D5A3FF38-4058-4A66-B56F-20346ABFA07E")!,
                title: "Sound Lines", year: 2016, songs: ["Blue Hour", "High Water", "Low Tide"]
            )
            let across = album(
                coast, id: UUID(uuidString: "04A7ED3A-0C09-45D6-A529-75BA4444D290")!,
                title: "Across the Water Beyond the Last Lighthouse", year: 2020, songs: ["Shallows", "First Light"]
            )
            let writer = try await bookmarks.writer(for: library)
            do {
                let store = AlbumStore(writer: writer)
                try await store.insert(across)
                try await store.insert(soundLines)

                let tower = StoredAlbum.Artist(id: UUID(), name: "Signal Tower")
                let firstID = UUID(uuidString: "A725A4D9-B331-4E50-BD00-A88F27BE7444")!
                for number in 1 ... 6 {
                    try await store.insert(album(
                        tower, id: number == 1 ? firstID : UUID(), title: "Beacon \(number)",
                        year: 2010 + number, songs: ["Relay \(number)"]
                    ))
                }
                try await store.insert(album(
                    tower, id: UUID(uuidString: "BCC553D3-B8DB-4294-BDA4-BCD137CBC161")!,
                    title: "Afterlight", year: nil, songs: ["Night Shift"]
                ))
            } catch {
                try? writer.close()
                throw error
            }
            try writer.close()
        }
    }
#endif
