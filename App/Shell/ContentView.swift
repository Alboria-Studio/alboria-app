import SwiftUI

/// The main window: a native sidebar and the selected place beside it.
struct ContentView: View {
    let identity: AppIdentity
    let handover: AzuraHandover
    @Environment(SessionStore.self) private var session
    @State private var selection: AppSection? = .library

    var body: some View {
        NavigationSplitView {
            List(AppSection.allCases, selection: $selection) { section in
                Label(section.title, systemImage: section.systemImage)
                    .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 210)
        } detail: {
            switch selection ?? .library {
            case .library:
                LibraryView(identity: identity)
            case .social:
                // A new view (and so a new web view and bridge) each time Social is opened; leaving
                // it tears both down.
                SocialView(identity: identity, session: session) { selection = .account }
            case .account:
                AccountView(identity: identity)
            }
        }
        .navigationTitle(identity.windowTitle)
        .navigationSubtitle((selection ?? .library).title)
        .sheet(isPresented: handoverWaits) {
            if case .waiting(let prompt) = handover.phase {
                HandoverView(handover: handover, prompt: prompt)
            }
        }
        .toolbar {
            if identity.isDev {
                ToolbarItem(placement: .primaryAction) {
                    DevBadge()
                }
            }
        }
    }
}

extension ContentView {
    /// Whether Azura's hand-over waits for the player. The sheet closes itself once it is answered.
    private var handoverWaits: Binding<Bool> {
        Binding(get: {
            if case .waiting = handover.phase { return true }
            return false
        }, set: { shown in
            if !shown { handover.dismiss() }
        })
    }
}

/// The DEV mark in the toolbar of the DEV install.
struct DevBadge: View {
    var body: some View {
        Text("DEV")
            .font(.caption.weight(.heavy))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.orange))
            .help("Development install: separate data and saves folders, no updates")
            .accessibilityLabel("Development install")
    }
}
