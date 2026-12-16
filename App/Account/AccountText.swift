import Foundation

/// The account's texts that code builds (state notices and the server's errors), in one place and
/// written with `String(localized:)`, so a String Catalog can translate them alongside the views'
/// literal texts.
enum AccountText {
    static let unlinked = String(localized: "This Mac is no longer linked to your Alboria account. Sign in again.")
    static let notKept = String(localized: "You are signed in, but this Mac could not keep the sign-in. You will be asked to sign in again next time.")
    static let keychainUnreadable = String(localized: "Your sign-in could not be read from the Keychain. Sign in again.")

    static let linkSuperseded = String(localized: "This Mac's sign-in changed while the code waited. Get a new code to try again.")

    /// What to tell the player about a failed device link: as `message(for:)`, except that nothing
    /// retries a link by itself, so an unreachable server asks for a new code.
    static func linkMessage(for error: APIError) -> String {
        if error.kind == .unreachable {
            return String(localized: "Alboria can't be reached right now. Check your connection and get a new code.")
        }
        return message(for: error)
    }

    /// What to tell the player about a failed request, by the server's error code. Codes the App does
    /// not know show the server's own message.
    static func message(for error: APIError) -> String {
        switch error.kind {
        case .unreachable:
            return String(localized: "Alboria can't be reached right now. The App keeps trying.")
        case .badAnswer:
            return String(localized: "Alboria answered something the App doesn't understand. Try again later.")
        case .rateLimited:
            if let seconds = error.retryIn, seconds > 0 {
                let minutes = max(1, (seconds + 59) / 60)
                return String(localized: "Too many tries. Try again in \(minutes) min.")
            }
            return String(localized: "Too many tries. Wait a moment and try again.")
        case .sessionLost, .refused:
            break
        }
        switch error.code {
        case "bad_code":
            if let left = error.attemptsLeft {
                return String(localized: "That code isn't right. Tries left: \(left).")
            }
            return String(localized: "That code isn't right.")
        case "code_expired":
            return String(localized: "That code has expired. Ask for a new one.")
        case "no_account":
            return String(localized: "No account has that email. Check it, or create an account.")
        case "email_taken":
            return String(localized: "That email already has an account. Sign in with it.")
        case "gamertag_taken":
            return String(localized: "Too many players have that gamertag. Choose another one.")
        case "disposable_email":
            return String(localized: "Use an email you keep, not a throwaway one.")
        case "email_suppressed":
            return String(localized: "Emails to that address bounce. Use another one.")
        case "codes_unavailable":
            return String(localized: "Codes can't be sent right now. Try again later.")
        case "mail_failed":
            return String(localized: "The email could not be sent. Try again later.")
        case "client_too_old":
            return String(localized: "Update the Alboria App to use your account.")
        case "banned":
            return String(localized: "This account or Mac can't use Alboria: \(error.message)")
        case "not_signed_in":
            return String(localized: "You are not signed in.")
        default:
            return error.message
        }
    }
}
