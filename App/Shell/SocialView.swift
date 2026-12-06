import SwiftUI

/// The social space: the shared web views in a web view, with a native status line under them.
struct SocialView: View {
    let identity: AppIdentity
    @State private var bridge: SocialBridge

    init(identity: AppIdentity) {
        self.identity = identity
        _bridge = State(initialValue: SocialBridge(identity: identity))
    }

    var body: some View {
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
