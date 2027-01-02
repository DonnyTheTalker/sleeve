#if DEBUG
    import AppKit
    import GRDB

    struct LibraryLifecycleFixture {
        let newLibraryDirectory: URL?
        let bookmarks: LibraryBookmarks
        private let seedPackage: URL?
        private let menuPackage: URL?

        var menuLibraryDirectory: URL? { menuPackage?.deletingLastPathComponent() }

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

            if mode == "lifecycle", ProcessInfo.processInfo.environment["SLEEVE_UI_TEST_MENU_LIBRARY"] == "1" {
                let folder = root.appending(component: "Second", directoryHint: .isDirectory)
                guard mkdir(folder.path, 0o700) == 0 else { return nil }
                menuPackage = folder.appending(component: "sleeve.library", directoryHint: .isDirectory)
            } else {
                menuPackage = nil
            }

            var store = LibraryBookmarks(file: file, musicDirectory: root.appending(component: "Music"))
            // A real security-scoped bookmark can follow a package moved outside the fixture.
            let resolve = store.resolve
            store.resolve = { [menuPackage] data in
                let resolved = try resolve(data)
                if resolved.url.path == package.path { return resolved }
                guard let menuPackage, resolved.url.path == menuPackage.path,
                      resolved.url.resolvingSymlinksInPath().path == menuPackage.path
                else { throw CocoaError(.fileReadNoPermission) }
                return resolved
            }
            bookmarks = store
        }

        private typealias Song = (id: UUID, title: String)

        private func paperCoastSongs(sharing: Bool) -> (soundLines: [Song], across: [Song]) {
            guard sharing else {
                return ([(UUID(), "Blue Hour"), (UUID(), "High Water"), (UUID(), "Low Tide")],
                        [(UUID(), "Shallows"), (UUID(), "First Light")])
            }

            let shared: Song = (UUID(uuidString: "BC53502B-27EB-4D85-B2AE-C0FC1D23A972")!, "Blue Hour")
            let namesake: Song = (UUID(uuidString: "02CD4A62-A658-490B-A46A-774D295CD08E")!, "Blue Hour")
            let lowTide: Song = (UUID(uuidString: "AF7C750D-722A-432E-A92B-A7B9B638DD39")!, "Low Tide")
            return ([shared, shared, lowTide], [shared, namesake])
        }

        private func album(
            _ artist: StoredAlbum.Artist, id: UUID, title: String, year: Int?, songs: [Song],
            partner: StoredAlbum.Artist? = nil
        ) -> StoredAlbum {
            let credits = [artist]
            let tracks = songs.enumerated().map { index, song in
                let recording = StoredAlbum.Recording(
                    id: song.id, title: song.title, durationSeconds: nil, credits: credits
                )
                return StoredAlbum.Track(disc: 1, position: index + 1, recording: recording)
            }
            // An album partner must not change the credits on an existing recording.
            let albumCredits = partner.map { [$0, artist] } ?? credits
            return StoredAlbum(id: id, title: title, year: year, credits: albumCredits,
                               edition: .init(id: UUID(), title: nil, tracks: tracks))
        }

        func seedIfRequested(_ library: LibraryPackage.Descriptor) async throws {
            guard let seedPackage, library.url != menuPackage else { return }
            guard library.url == seedPackage,
                  library.url.resolvingSymlinksInPath().path == seedPackage.path
            else {
                throw CocoaError(.fileWriteNoPermission)
            }

            // Stable IDs let the UI tests check release order independently of row indices.
            let coast = StoredAlbum.Artist(id: UUID(), name: "Paper Coast")
            let environment = ProcessInfo.processInfo.environment
            let sharing = environment["SLEEVE_UI_TEST_SHARED_RECORDING"] == "1"
            let joint = sharing && environment["SLEEVE_UI_TEST_JOINT_ALBUM"] == "1"
            let songs = paperCoastSongs(sharing: sharing)
            let soundLines = album(
                coast, id: UUID(uuidString: "D5A3FF38-4058-4A66-B56F-20346ABFA07E")!,
                title: "Sound Lines", year: 2016, songs: songs.soundLines
            )
            let across = album(
                coast, id: UUID(uuidString: "04A7ED3A-0C09-45D6-A529-75BA4444D290")!,
                title: "Across the Water Beyond the Last Lighthouse", year: 2020, songs: songs.across,
                partner: joint ? .init(id: UUID(), name: "East Bay") : nil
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
                        year: 2010 + number, songs: [(UUID(), "Relay \(number)")]
                    ))
                }
                try await store.insert(album(
                    tower, id: UUID(uuidString: "BCC553D3-B8DB-4294-BDA4-BCD137CBC161")!,
                    title: "Afterlight", year: nil, songs: [(UUID(), "Night Shift")]
                ))
            } catch {
                try? writer.close()
                throw error
            }
            try writer.close()
        }
    }
#endif
