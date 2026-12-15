import Foundation
import SwiftUI

/// An Alboria account as the hand-over needs it: the id it compares and the name it shows.
struct HandoverAccount: Equatable, Sendable {
    /// The server's `account_id`.
    var id: Int
    /// `Gamertag#97`.
    var displayName: String
}

/// Why the App's sign-in did not end signed in.
struct HandoverSignInError: Error, Equatable, Sendable {
    /// For the player and the result's message.
    let message: String
}

/// What one attempt to link this install by the launcher's approval reports, in order: first the
/// code, then exactly one of the endings. After an ending the stream finishes; a new attempt (a new
/// code) is a new call to `HandoverSignIn.linkByLauncher()`.
enum HandoverLinkEvent: Equatable, Sendable {
    /// The code the player types in Azura's launcher, and when the server stops accepting it.
    case code(String, expiresAt: Date)
    /// Ending: the player refused this Mac in the launcher.
    case refused
    /// Ending: the code ran out (two minutes) or was used up before the player approved it.
    case expired
    /// Ending: approved and linked; the App is now signed in to this account.
    case linked(HandoverAccount)
    /// Ending: the server or the network failed, or the server refused the request (banned, rate
    /// limited, client too old). The message is for the player.
    case failed(HandoverSignInError)

    /// Whether this event ends the attempt.
    var isEnding: Bool {
        if case .code = self { return false }
        return true
    }
}

/// The App's own sign-in, as the hand-over uses it. The hand-over never signs in itself: it asks the
/// App's sign-in (the session store, which owns the device key and the session) to link a new device
/// key by the launcher's approval, and follows what it reports.
///
/// The flow behind `linkByLauncher()` (alboria-server's device link):
/// 1. a new device key asks `POST /v1/account/device-link` for a code;
/// 2. the player types the code in Azura's launcher, which is signed in to their account and opens its
///    code dialog by itself during the hand-over, and approves this Mac;
/// 3. the store polls `POST /v1/account/device-link/poll` until the code is approved, refused or
///    expired, and on approval sends the poll again with a fresh proof of the new key to be linked;
/// 4. the new key replaces the App's key and its session is taken.
///
/// Switching accounts: when the App is already signed in, the implementation unlinks the old key from
/// the old account (as signing out does) before it takes the new account, and only once the new key is
/// linked: a refused, expired or failed attempt leaves the old account signed in.
///
/// Stopping: when the hand-over stops reading the stream (it finished another way, or the player asked
/// for a new code), the implementation stops polling and drops the unlinked key.
///
/// A launcher in local mode has no account to approve with, so there the hand-over offers the App's
/// own sign-in instead (an emailed code, to sign in or create an account): `appSignInView(finished:)`,
/// shown inside the hand-over's sheet.
///
/// Until the App's sign-in can do this, it uses `UnavailableHandoverSignIn`.
@MainActor
protocol HandoverSignIn: AnyObject {
    /// The account this install is signed in to now, or nil.
    var signedInAccount: HandoverAccount? { get }

    /// Starts one attempt to link this install by the launcher's approval (see the type's notes).
    func linkByLauncher() -> AsyncStream<HandoverLinkEvent>

    /// Whether the App's own sign-in can run inside the hand-over.
    var offersAppSignIn: Bool { get }

    /// The App's own sign-in form, for a launcher in local mode. It calls `finished` once: with the
    /// account it signed in to (or created), or with nil when the player goes back without one. Errors
    /// along the way (a wrong code, the network) stay in the form, which lets the player try again.
    func appSignInView(finished: @escaping @MainActor (HandoverAccount?) -> Void) -> AnyView
}

/// The sign-in while the App has none the hand-over can use: nobody is signed in, every attempt to
/// link by the launcher fails at once with a message, and there is no App sign-in form. A launcher in
/// local mode can still finish without an account.
@MainActor
final class UnavailableHandoverSignIn: HandoverSignIn {
    static let message = "Signing in from the Alboria App is not available in this build yet."

    var signedInAccount: HandoverAccount? { nil }

    func linkByLauncher() -> AsyncStream<HandoverLinkEvent> {
        AsyncStream { continuation in
            continuation.yield(.failed(HandoverSignInError(message: Self.message)))
            continuation.finish()
        }
    }

    var offersAppSignIn: Bool { false }

    func appSignInView(finished: @escaping @MainActor (HandoverAccount?) -> Void) -> AnyView {
        AnyView(EmptyView())
    }
}
