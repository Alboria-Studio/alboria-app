import Foundation

/// The values the shell hands to the social bundle through `window.alboriaHost` (see
/// alboria-host.js and alboria-web packages/social-app/src/host.ts).
struct HostConfiguration: Encodable, Equatable {
    struct Capabilities: Encodable, Equatable {
        var join: Bool
        var invite: Bool
    }

    struct Route: Encodable, Equatable {
        var screen: String
    }

    var apiBase: String
    var lang: String
    var theme: String
    var assetBase: String
    var capabilities: Capabilities
    var route: Route

    /// The configuration for a social view opened on `screen`.
    static func standard(screen: String, locale: Locale = .current, dark: Bool, api: APIConfig = .current) -> HostConfiguration {
        HostConfiguration(
            apiBase: api.baseString,
            lang: locale.language.languageCode?.identifier ?? "en",
            theme: dark ? "night" : "day",
            assetBase: "https://alboria.org/assets",
            // The app turns on joining and inviting (decided 2026-12-05).
            capabilities: Capabilities(join: true, invite: true),
            route: Route(screen: screen)
        )
    }

    /// The script injected at document start: the host shim, then its installation with these
    /// values. The values are JSON, so they are passed as a literal and never evaluated as code.
    func userScriptSource(shim: String) throws -> String {
        let data = try JSONEncoder().encode(self)
        let json = String(decoding: data, as: UTF8.self)
        return shim + "\ninstallAlboriaHost(\(json));\n"
    }

    /// The host shim bundled with the app.
    static func bundledShim() -> String {
        guard let url = Bundle.main.url(forResource: "alboria-host", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            preconditionFailure("alboria-host.js is missing from the app bundle")
        }
        return source
    }
}
