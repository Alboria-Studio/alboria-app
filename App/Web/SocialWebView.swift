import OSLog
import SwiftUI
import WebKit

/// A social view: the shared React views from alboria-web, served at `alboria://app/` and shown in a
/// WKWebView.
///
/// The web view exists only while this view is on screen. SwiftUI creates it in `makeNSView` and
/// `dismantleNSView` tears it down when the view goes away, so a closed social view costs nothing:
/// its WebContent process and memory are released.
struct SocialWebView: NSViewRepresentable {
    let identity: AppIdentity
    let bridge: SocialBridge
    /// The page to open, relative to `alboria://app/`.
    var page: String = "index.html"
    /// The screen the social bundle opens on (host route).
    var screen: String = "friends"

    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Navigator {
        Navigator(identity: identity)
    }

    func makeNSView(context: Context) -> WKWebView {
        let webView = Self.makeWebView(identity: identity, bridge: bridge, page: page, screen: screen,
                                       dark: colorScheme == .dark, navigator: context.coordinator)
        context.coordinator.log.info("Social web view created")
        return webView
    }

    /// Builds a web view wired to `bridge` and starts loading `page`. Separate from `makeNSView` so
    /// the tests can load the real pages through the same wiring.
    static func makeWebView(identity: AppIdentity, bridge: SocialBridge, page: String, screen: String,
                            dark: Bool, navigator: Navigator) -> ReleasingWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(AppSchemeHandler.bundled(), forURLScheme: AppSchemeHandler.scheme)
        // Not the default store: the app's pages keep no data in Safari's or between openings.
        configuration.websiteDataStore = .nonPersistent()

        let controller = configuration.userContentController
        controller.add(WeakScriptMessageHandler(bridge), name: SocialBridge.handlerName)
        let host = HostConfiguration.standard(screen: screen, dark: dark)
        do {
            let source = try host.userScriptSource(shim: HostConfiguration.bundledShim())
            controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        } catch {
            navigator.log.error("Could not build the host script: \(error)")
        }

        let webView = ReleasingWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = navigator
        #if ALBORIA_DEV
        // Safari's Web Inspector can attach to the DEV install only.
        webView.isInspectable = true
        webView.log = navigator.log
        #endif
        bridge.webView = webView
        webView.load(URLRequest(url: URL(string: "\(AppSchemeHandler.scheme)://\(AppSchemeHandler.host)/\(page)")!))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}

    static func dismantleNSView(_ webView: WKWebView, coordinator: Navigator) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.configuration.userContentController.removeAllUserScripts()
        coordinator.log.info("Social web view torn down")
    }

    /// Keeps the web view on the app's own pages: anything else opens in the browser (https only)
    /// or is refused.
    final class Navigator: NSObject, WKNavigationDelegate {
        let log: Logger

        init(identity: AppIdentity) {
            log = Logger(subsystem: identity.bundleIdentifier, category: "social")
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .cancel }
            if url.scheme == AppSchemeHandler.scheme && url.host == AppSchemeHandler.host {
                return .allow
            }
            if url.scheme == "https", navigationAction.navigationType == .linkActivated {
                NSWorkspace.shared.open(url)
            }
            return .cancel
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            log.error("The web content process ended; reloading")
            webView.reload()
        }
    }
}

/// A web view that reports when it is freed, so a DEV build can confirm that closing a social view
/// really releases it (nothing else holds it).
final class ReleasingWebView: WKWebView {
    var log: Logger?

    deinit {
        log?.info("Social web view released")
    }
}
