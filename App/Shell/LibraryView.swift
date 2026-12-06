import AppKit
import SwiftUI

/// The library: native, so it scrolls at the display's full refresh rate. Games are listed here
/// once downloads exist; for now it shows which install this is.
struct LibraryView: View {
    let identity: AppIdentity

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Library")
                    .font(.largeTitle.weight(.semibold))
                Text("Your games will appear here.")
                    .foregroundStyle(.secondary)
                BuildInfoView(identity: identity)
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// What this install is and where it keeps its things.
struct BuildInfoView: View {
    let identity: AppIdentity

    var body: some View {
        GroupBox("This install") {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                row("Name", identity.displayName)
                row("Identifier", identity.bundleIdentifier)
                row("Version", Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                row("Data folder", identity.dataFolder.path(percentEncoded: false))
                GridRow {
                    Text("Default saves folder").foregroundStyle(.secondary)
                    Text(identity.defaultSavesFolder.path(percentEncoded: false)).font(.body.monospaced())
                    // Finder hides ~/Library, so this is how a player reaches their saves.
                    Button("Show in Finder") { revealSavesFolder() }
                        .controlSize(.small)
                }
                row("Updates", identity.updaterEnabled ? "On (not built yet)" : "Off on the DEV install")
            }
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Opens a Finder window with the saves folder selected, creating the folder first if it was
    /// removed since launch.
    private func revealSavesFolder() {
        let folder = identity.defaultSavesFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).font(.body.monospaced())
        }
    }
}
