import SwiftUI

@MainActor
struct TitleActions {
    let startup: LibraryStartup
    let page: UUID
    let album: StoredAlbum

    func open(track: StoredAlbum.Track?) {
        startup.beginTitleEdit(on: album, page: page, track: track)
    }
}

extension EnvironmentValues {
    @Entry var titleActions: TitleActions?
}

struct TitleEditor: View {
    let edit: TitleEdit
    let startup: LibraryStartup
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            heading
            Divider()
            VStack(alignment: .leading, spacing: 18) {
                albumDetails
                if let original = edit.original {
                    field
                    source(original)
                    if let impact = edit.impact {
                        Divider()
                        HStack(spacing: 10) {
                            Image(systemName: "info.circle").accessibilityHidden(true)
                            Text(impact)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("title.impact")
                        }
                        .foregroundStyle(.secondary)
                    }
                } else if edit.error == nil {
                    ProgressView("Loading title")
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 100)
                }
                if let error = edit.error {
                    Text(error)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("title.error")
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
            Divider()
            footer
        }
        .frame(minWidth: 360, idealWidth: 440, maxWidth: 440)
        .background(Color(red: 0.12, green: 0.12, blue: 0.13))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("title.editor")
        .interactiveDismissDisabled()
        .task { await startup.loadTitle(edit) }
        .onChange(of: edit.error) {
            if let error = edit.error { AccessibilityNotification.Announcement(error).post() }
        }
    }

    private var heading: some View {
        HStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up").font(.system(size: 17)).accessibilityHidden(true)
            Text("sleeve").font(.system(size: 20, weight: .bold))
            Divider().frame(height: 18)
            Text(edit.track == nil ? "Rename album" : "Edit track title")
                .font(.system(size: 16, weight: .bold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("title.heading")
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, minHeight: 55, alignment: .leading)
        .background(.white.opacity(0.04))
    }

    private var albumDetails: some View {
        let album = edit.album
        let credits = album.credits.map(\.name).joined(separator: ", ")
        return HStack(spacing: 14) {
            ArtworkDisplay(
                owner: .cover(edition: album.edition.id, album: album.id), name: album.title, longestEdge: 96
            ) { artwork in
                AlbumCover(image: artwork?.image)
            }
            .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(album.title)
                    .font(.system(size: 17, weight: .bold))
                    .lineLimit(1)
                    .help(album.title)
                HStack(spacing: 4) {
                    Text(credits).lineLimit(1).help(credits)
                    if let track = edit.track {
                        let disc = album.edition.tracks.last?.disc == 1 ? "" : "Disc \(track.disc), "
                        Text(verbatim: "\u{00B7} \(disc)Track \(track.position)").fixedSize()
                    }
                }
                .foregroundStyle(.secondary)
            }
        }
    }

    private var field: some View {
        let label = edit.track == nil ? "Album title" : "Track title"
        return VStack(alignment: .leading, spacing: 6) {
            Text(label).fontWeight(.semibold).foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(label, text: Binding(get: { edit.draft }, set: { edit.update($0) }))
                .labelsHidden()
                .font(.system(size: 16))
                .controlSize(.large)
                .focused($focused)
                .disabled(!edit.editable)
                .accessibilityLabel(label)
                .accessibilityIdentifier("title.field")
                .onAppear { focused = edit.editable }
        }
    }

    private func source(_ original: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text("Original:").foregroundStyle(.secondary).fixedSize()
            Text(original)
                .fontWeight(.semibold)
                .lineLimit(2)
                .help(original)
                .accessibilityIdentifier("title.original")
            Spacer(minLength: 4)
            Button("Restore Original") {
                edit.restore()
                focused = true
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.tint)
            .fontWeight(.semibold)
            .fixedSize()
            .disabled(!edit.editable)
            .accessibilityIdentifier("title.restore")
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            Button("Cancel", role: .cancel) { startup.endTitleEdit(edit) }
                .keyboardShortcut(.cancelAction)
                .disabled(startup.isSaving)
                .accessibilityIdentifier("title.cancel")
            Button("Save") { startup.submitTitle(edit) }
                .keyboardShortcut(.defaultAction)
                .disabled(!edit.canSave || !startup.isIdle)
                .accessibilityIdentifier("title.save")
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.white.opacity(0.04))
    }
}
