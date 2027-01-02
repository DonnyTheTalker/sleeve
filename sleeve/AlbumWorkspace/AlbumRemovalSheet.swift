import SwiftUI

struct AlbumRemovalSheet: View {
    let request: AlbumRemoval
    let startup: LibraryStartup
    let confirm: () -> Void
    @FocusState private var cancelFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            heading
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let error = request.error {
                        Text(error)
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("removal.error")
                    } else if let summary = request.summary {
                        albumDetails(summary)
                        Divider()
                        impact(summary)
                    } else {
                        ProgressView("Checking album")
                            .frame(maxWidth: .infinity, minHeight: 240)
                    }
                }
                .font(.system(size: 14))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 12)
            }
            .frame(minHeight: 205, idealHeight: 304, maxHeight: 304)
            if request.summary != nil {
                Text("This can\u{2019}t be undone.")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
            }
            Divider()
            footer
        }
        .frame(minWidth: 360, idealWidth: 440, maxWidth: 440)
        .background(Color(red: 0.12, green: 0.12, blue: 0.13))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("removal.sheet")
        .interactiveDismissDisabled()
        .defaultFocus($cancelFocused, true)
        .task { await startup.loadRemoval(request) }
        .onChange(of: request.error) {
            if let error = request.error { AccessibilityNotification.Announcement(error).post() }
        }
    }

    private var heading: some View {
        HStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up").font(.system(size: 17)).accessibilityHidden(true)
            Text("sleeve").font(.system(size: 20, weight: .bold))
            Divider().frame(height: 18)
            Text("Remove album?")
                .font(.system(size: 16, weight: .bold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("removal.heading")
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, minHeight: 55, alignment: .leading)
        .background(.white.opacity(0.04))
    }

    private func albumDetails(_ summary: AlbumRemoval.Summary) -> some View {
        HStack(spacing: 16) {
            ArtworkDisplay(
                owner: .cover(edition: request.album.edition.id, album: request.album.id),
                name: summary.title, longestEdge: 128
            ) { artwork in
                AlbumCover(image: artwork?.image)
            }
            .frame(width: 64, height: 64)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(summary.title)
                    .font(.system(size: 20, weight: .bold))
                    .accessibilityIdentifier("removal.title")
                Text(summary.details)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("removal.details")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func impact(_ summary: AlbumRemoval.Summary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: "trash").foregroundStyle(.red).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("Removed from your library")
                    .font(.system(size: 15, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(summary.lost).accessibilityIdentifier("removal.lost")
                Text(summary.scores).foregroundStyle(.secondary).accessibilityIdentifier("removal.scores")
                if summary.isJoint {
                    Text("Removed for all credited artists.").foregroundStyle(.secondary)
                }
            }
        }
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: "checkmark.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("Kept in your library")
                    .font(.system(size: 15, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(summary.shared).accessibilityIdentifier("removal.shared")
                    if summary.hasSharedSongs { Text("and any saved scores") }
                }
                Text(summary.joint).foregroundStyle(.secondary).accessibilityIdentifier("removal.joint")
            }
        }
    }

    private func cancel() {
        startup.endRemoval(request)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            Button("Cancel", role: .cancel, action: cancel)
                .keyboardShortcut(.defaultAction)
                .focused($cancelFocused)
                .background {
                    // Cancel owns Return. Register Escape separately, even when no button has focus.
                    Button(action: cancel) { Color.clear }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        .focusable(false)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .disabled(startup.isSaving)
                .accessibilityIdentifier("removal.cancel")
            Button("Remove Album", role: .destructive, action: confirm)
                .onKeyPress(.return) {
                    cancel()
                    return .handled
                }
                .disabled(!request.canConfirm || !startup.isIdle)
                .accessibilityIdentifier("removal.confirm")
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.white.opacity(0.04))
    }
}
