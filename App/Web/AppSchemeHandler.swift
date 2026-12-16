import Foundation
import UniformTypeIdentifiers
import WebKit

/// Serves the app's web content (the social views) at `alboria://app/<path>` from a folder inside
/// the app bundle.
///
/// A private scheme instead of `file://`: WebKit gives `file://` pages a null origin, which refuses
/// ES modules and makes a Content Security Policy meaningless. Every page served here gets the same
/// origin (`alboria://app`) and the policy in `contentSecurityPolicy`.
final class AppSchemeHandler: NSObject, WKURLSchemeHandler {
    /// The URL scheme registered on the web view.
    static let scheme = "alboria"
    /// The only host served. Anything else under the scheme is refused.
    static let host = "app"

    /// The policy sent with every page, for the API at `apiOrigin` (APIConfig.origin).
    /// - Scripts, styles and fonts come only from the app itself.
    /// - Images come from the app and from https://alboria.org (achievement icons, avatars, places).
    /// - Network requests go only to the Alboria API this install talks to.
    /// - Nothing can frame the page, and the page cannot be pointed at another base or form target.
    static func contentSecurityPolicy(apiOrigin: String) -> String {
        [
            "default-src 'none'",
            "script-src 'self'",
            "style-src 'self' 'unsafe-inline'",
            "img-src 'self' data: https://alboria.org",
            "font-src 'self'",
            "connect-src 'self' \(apiOrigin)",
            "base-uri 'none'",
            "form-action 'none'",
            "frame-ancestors 'none'",
        ].joined(separator: "; ")
    }

    /// The policy this handler sends.
    let contentSecurityPolicy: String
    private let root: URL

    /// - Parameters:
    ///   - root: the folder whose files are served; nothing outside it can be reached.
    ///   - apiOrigin: the only server the pages may send requests to.
    init(root: URL, apiOrigin: String = APIConfig.current.origin) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        self.contentSecurityPolicy = Self.contentSecurityPolicy(apiOrigin: apiOrigin)
    }

    /// The folder bundled with the app (WebContent in the repository).
    static func bundled() -> AppSchemeHandler {
        let folder = Bundle.main.resourceURL!.appendingPathComponent("WebContent", isDirectory: true)
        return AppSchemeHandler(root: folder)
    }

    /// The file a request URL maps to, or nil if the URL is not one this handler serves or would
    /// leave the root folder (`..`, encoded or not, and symbolic links pointing outside).
    func fileURL(for url: URL) -> URL? {
        guard url.scheme?.lowercased() == Self.scheme, url.host?.lowercased() == Self.host else { return nil }
        // URL.path is already percent-decoded, so "%2e%2e" arrives here as "..".
        var path = url.path
        if path.isEmpty || path.hasSuffix("/") { path += "index.html" }
        let candidate = root.appendingPathComponent(String(path.drop(while: { $0 == "/" })))
            .standardizedFileURL.resolvingSymlinksInPath()
        let rootComponents = root.pathComponents
        guard candidate.pathComponents.count > rootComponents.count,
              Array(candidate.pathComponents.prefix(rootComponents.count)) == rootComponents else { return nil }
        return candidate
    }

    /// The MIME type sent for a file, from its extension.
    static func mimeType(for file: URL) -> String {
        UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// The response for a request: status, headers and body.
    func response(for url: URL) -> (HTTPURLResponse, Data) {
        guard let file = fileURL(for: url),
              let data = try? Data(contentsOf: file) else {
            return (httpResponse(url: url, status: 404, mimeType: "text/plain"), Data("Not found".utf8))
        }
        return (httpResponse(url: url, status: 200, mimeType: Self.mimeType(for: file)), data)
    }

    private func httpResponse(url: URL, status: Int, mimeType: String) -> HTTPURLResponse {
        let textual = mimeType.hasPrefix("text/") || mimeType.contains("javascript") || mimeType.contains("json")
        let headers = [
            "Content-Type": textual ? "\(mimeType); charset=utf-8" : mimeType,
            "Content-Security-Policy": contentSecurityPolicy,
            // The content ships inside the app: there is nothing to revalidate.
            "Cache-Control": "no-cache",
            "X-Content-Type-Options": "nosniff",
        ]
        return HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    }

    // MARK: WKURLSchemeHandler

    /// Files are small and local, so they are read on the calling (main) thread. Moving reads off it
    /// would need tracking stopped tasks; worth it only if served files grow large.
    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let (response, body) = response(for: url)
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(body)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}
