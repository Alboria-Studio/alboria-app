import WebKit

/// Forwards script messages to a handler it does not retain.
///
/// `WKUserContentController` keeps a strong reference to every handler added to it. Adding the
/// bridge directly would make web view → configuration → content controller → bridge → web view a
/// cycle, and the web view would never be freed when a social view closes. This proxy breaks it.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
