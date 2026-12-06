import AppKit
import Observation
import OSLog
import WebKit

/// The native end of the bridge for one social web view: it answers what the page asks and sends
/// it messages. It lives exactly as long as the web view it serves.
@MainActor
@Observable
final class SocialBridge: NSObject, WKScriptMessageHandler {
    /// The name pages post to: `window.webkit.messageHandlers.alboria`.
    static let handlerName = "alboria"

    /// True once the page said it is ready to receive messages.
    private(set) var pageReady = false
    /// Messages received from the page since it opened, for the status line.
    private(set) var receivedCount = 0

    /// Not retained: the web view owns this bridge's lifetime, not the other way round.
    @ObservationIgnored weak var webView: WKWebView?
    @ObservationIgnored private let identity: AppIdentity
    @ObservationIgnored private let log: Logger

    init(identity: AppIdentity) {
        self.identity = identity
        self.log = Logger(subsystem: identity.bundleIdentifier, category: "bridge")
    }

    // MARK: Native to web

    /// Sends a message to the page through `window.alboriaReceive`.
    func send(_ message: BridgeMessage) {
        guard let webView else { return }
        do {
            webView.evaluateJavaScript(try message.deliveryScript())
        } catch {
            log.error("Could not encode a message of type \(message.type, privacy: .public): \(error)")
        }
    }

    // MARK: Web to native

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        // Only the main frame of a page served by the app may talk to the shell.
        guard message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == AppSchemeHandler.scheme,
              message.frameInfo.securityOrigin.host == AppSchemeHandler.host else {
            log.error("Ignored a message from an origin the app does not serve")
            return
        }
        guard let incoming = BridgeMessage(postedBody: message.body) else {
            log.error("Ignored a message that is not { type, id?, payload? }")
            return
        }
        receivedCount += 1
        handle(incoming)
    }

    /// What the shell does with each message type. Types not handled yet are logged; requests among
    /// them get an error, so the page never waits forever.
    func handle(_ message: BridgeMessage) {
        switch message.type {
        case "ready":
            pageReady = true
            log.info("Page ready")
        case "shellInfo":
            reply(to: message, with: .object([
                "name": .string(identity.displayName),
                "bundleIdentifier": .string(identity.bundleIdentifier),
                "dev": .bool(identity.isDev),
            ]))
        case "token":
            // Accounts and device tokens come with the sign-in work; until then nobody is signed in.
            fail(message, because: "Not signed in")
        case "openExternal":
            openExternal(message.payload?["url"]?.stringValue)
        case "navigate", "playSound", "gameAction":
            log.info("Not handled yet: \(message.type, privacy: .public)")
        default:
            log.error("Unknown message type \(message.type, privacy: .public)")
            if message.id != nil { fail(message, because: "Unknown message type") }
        }
    }

    private func reply(to request: BridgeMessage, with payload: JSONValue) {
        guard let id = request.id else { return }
        send(BridgeMessage(type: "reply", id: id, payload: payload))
    }

    private func fail(_ request: BridgeMessage, because reason: String) {
        guard let id = request.id else { return }
        send(BridgeMessage(type: "error", id: id, payload: .object(["message": .string(reason)])))
    }

    /// Opens a link in the default browser. Only https links leave the app.
    private func openExternal(_ link: String?) {
        guard let link, let url = URL(string: link), url.scheme?.lowercased() == "https" else {
            log.error("Refused to open a link that is not https")
            return
        }
        NSWorkspace.shared.open(url)
    }
}
