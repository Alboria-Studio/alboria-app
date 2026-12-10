import Foundation

/// Where the Alboria API is for this install, in one place: the API client, the events channel, the
/// social bundle's host object (HostConfiguration) and the social pages' Content Security Policy
/// (AppSchemeHandler) all read it from here.
///
/// - The published app always talks to `https://api.alboria.org`. Nothing can point it elsewhere.
/// - The DEV install talks to a local server (`npm run local` in alboria-server, on
///   `http://127.0.0.1:8080`) by default, so test accounts never reach the real database. The
///   `ALBORIA_API_URL` environment variable, or the `AlboriaAPIURL` user default (also settable as a
///   launch argument, `-AlboriaAPIURL https://api.alboria.org`), points it at another server. That
///   override is compiled into DEV builds only.
struct APIConfig: Equatable, Sendable {
    /// The production server.
    static let publishedBaseURL = URL(string: "https://api.alboria.org")!
    /// The local development server alboria-server's `npm run local` starts.
    static let localBaseURL = URL(string: "http://127.0.0.1:8080")!
    /// The environment variable that overrides the DEV install's server.
    static let environmentKey = "ALBORIA_API_URL"
    /// The user default (or launch argument) that overrides the DEV install's server.
    static let defaultsKey = "AlboriaAPIURL"

    /// The server's address, without a trailing slash: requests append paths such as `/v1/status`.
    let baseURL: URL

    /// `scheme://host[:port]`, the form a Content Security Policy source takes.
    var origin: String {
        let scheme = baseURL.scheme ?? "https"
        let host = baseURL.host() ?? ""
        return baseURL.port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
    }

    /// The base URL as the social bundle reads it (`alboriaHost.apiBase`).
    var baseString: String { baseURL.absoluteString }

    /// The server this install talks to.
    static let current = resolve(isDev: AppIdentity.current.isDev,
                                 environment: ProcessInfo.processInfo.environment,
                                 defaults: .standard)

    /// The server for an install: the published one, or for the DEV install its override or the
    /// local server.
    static func resolve(isDev: Bool, environment: [String: String], defaults: UserDefaults) -> APIConfig {
        #if ALBORIA_DEV
        if isDev {
            let override = url(from: environment[environmentKey]) ?? url(from: defaults.string(forKey: defaultsKey))
            return APIConfig(baseURL: override ?? localBaseURL)
        }
        #endif
        return APIConfig(baseURL: publishedBaseURL)
    }

    /// A server address from a setting: http or https with a host, and no path, query or fragment.
    /// A trailing slash is dropped. Anything else is nil, so a typo falls back to the default.
    static func url(from text: String?) -> URL? {
        guard var text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty,
              url.path().isEmpty, url.query() == nil, url.fragment() == nil else { return nil }
        return url
    }
}
