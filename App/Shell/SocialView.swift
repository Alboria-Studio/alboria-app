import SwiftUI

/// The social space: the shared web views in a web view, with a native status line under them. It
/// needs an account: signed out, it asks the player to sign in instead.
struct SocialView: View {
    let identity: AppIdentity
    let session: SessionStore
    /// Opens the Account place, where the player signs in.
    let openAccount: () -> Void
    @State private var bridge: SocialBridge

    init(identity: AppIdentity, session: SessionStore, openAccount: @escaping () -> Void) {
        self.identity = identity
        self.session = session
        self.openAccount = openAccount
        _bridge = State(initialValue: SocialBridge(identity: identity, session: session))
    }

    var body: some View {
        if session.state == .signedOut {
            ContentUnavailableView {
                Label("Sign in to see your friends", systemImage: "person.2")
            } description: {
                Text("Friends, profiles and invitations need an Alboria account.")
            } actions: {
                Button("Sign in", action: openAccount)
                    .keyboardShortcut(.defaultAction)
            }
        } else {
            socialSpace
        }
    }

    private var socialSpace: some View {
        VStack(spacing: 0) {
            SocialWebView(identity: identity, bridge: bridge)
            Divider()
            HStack(spacing: 12) {
                Label(bridge.pageReady ? "Page ready" : "Loading…",
                      systemImage: bridge.pageReady ? "checkmark.circle.fill" : "hourglass")
                Text("Messages from the page: \(bridge.receivedCount)")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Ping the page") {
                    bridge.send(BridgeMessage(type: "ping", payload: .object(["from": .string("native")])))
                }
                .disabled(!bridge.pageReady)
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }
}
