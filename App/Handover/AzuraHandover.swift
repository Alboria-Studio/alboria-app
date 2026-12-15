import Foundation
import Observation
import SwiftUI
import OSLog

/// Step 1 of Azura's hand-over, the App's side (alboria-notes `alboria-app/azura-handover.md`,
/// section 5): Azura's launcher installed the App and left it an export; the App takes over the
/// launcher's settings, signs in on its own, keeps the export and answers in `result.json`.
///
/// How an export reaches it:
/// - `--import-from-azura <path>`, the argument the launcher starts the App with (`handleArguments`);
/// - the paired launcher's `handover/handover.json`, looked for at start and at every activation
///   (`lookForExport`), because `open --args` does not reach an App that is already running.
/// An export the App has already answered (`HandoverRecord`, by the SHA-256 of its bytes) is not
/// taken again; a new one (the launcher writes a fresh export each time it offers the step) is.
///
/// What it does with one:
/// 1. checks it (`AzuraExportReader`); a refused one is answered `failed`/`export_invalid`;
/// 2. takes the settings over (`HandoverSettingsMerge`), never over the player's own;
/// 3. signs in through the App's sign-in (`HandoverSignIn`): the App shows a code, the player
///    approves it in the launcher, signed in to their account:
///    - already signed in to that account: done at once;
///    - signed in to another one: the App keeps it, says so, and lets the player switch first;
///    - local mode: the launcher has no account to approve with, so the player may use the App's own
///      sign-in (sign in or create an account) or go on without an account;
/// 4. on `done`, keeps a copy of the export in `<App data>/handover/azura-export.json`;
/// 5. writes `result.json` atomically whenever it finishes, also long after the launcher stopped
///    waiting. Quitting before that answers `cancelled` (or `failed`/`sign_in_failed` when the last
///    sign-in attempt failed).
@MainActor
@Observable
final class AzuraHandover {
    /// Where the hand-over stands, for the sheet that shows it.
    enum Phase: Equatable {
        /// No export under way.
        case idle
        /// An export was accepted and waits for the player (`Prompt`).
        case waiting(Prompt)
        /// The last export was answered with this status.
        case finished(HandoverResult.Status)
    }

    /// What the player is asked while an export waits.
    struct Prompt: Equatable {
        /// The launcher's account (`Gamertag#97`); nil in local mode.
        var launcherAccount: String?
        /// The account the App is signed in to, when it is not the launcher's.
        var appAccount: HandoverAccount?
        /// The launcher was in local mode, so the player may go on without an account.
        var localMode: Bool
        /// Where linking this install by the launcher's approval stands.
        var link: LinkStep = .notStarted

        /// Whether an attempt is under way (asking for a code, a code waits for the launcher, or the
        /// App's own sign-in form is open).
        var isLinking: Bool {
            switch link {
            case .asking, .code, .appSignIn: true
            case .notStarted, .refused, .expired, .failed: false
            }
        }
    }

    /// One attempt to link this install by the launcher's approval, as the player sees it.
    enum LinkStep: Equatable {
        /// No code asked for yet.
        case notStarted
        /// Waiting for the server's code.
        case asking
        /// The code to type in Azura's launcher, until `expiresAt`.
        case code(String, expiresAt: Date)
        /// The player refused this Mac in the launcher; a new code may be asked for.
        case refused
        /// The code ran out; a new one may be asked for.
        case expired
        /// The attempt failed, with the message for the player; a new code may be asked for.
        case failed(String)
        /// Local mode: the App's own sign-in form is open (`HandoverSignIn.appSignInView`).
        case appSignIn
    }

    /// The argument the launcher passes the export with.
    static let argument = "--import-from-azura"

    private(set) var phase: Phase = .idle

    @ObservationIgnored let launcher: AzuraLauncherFolder
    @ObservationIgnored private let appHandoverFolder: URL
    @ObservationIgnored private let appVersion: String
    @ObservationIgnored private let settingsTarget: HandoverSettingsTarget
    @ObservationIgnored private let merge: HandoverSettingsMerge
    @ObservationIgnored private let signIn: HandoverSignIn
    @ObservationIgnored private let log: Logger

    /// The export being handled: its bytes' digest, what it says and the settings kept.
    @ObservationIgnored private var active: (digest: String, export: AzuraExport, data: Data, skipped: [String])?
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    /// The message of the active export's last attempt when it failed (not when it was refused or
    /// expired), for the answer when the player quits.
    @ObservationIgnored private var lastSignInFailure: String?

    init(launcher: AzuraLauncherFolder, appDataFolder: URL, appVersion: String, settingsTarget: HandoverSettingsTarget,
         merge: HandoverSettingsMerge = HandoverSettingsMerge(), signIn: HandoverSignIn, logSubsystem: String) {
        self.launcher = launcher
        self.appHandoverFolder = appDataFolder.appendingPathComponent("handover", isDirectory: true)
        self.appVersion = appVersion
        self.settingsTarget = settingsTarget
        self.merge = merge
        self.signIn = signIn
        self.log = Logger(subsystem: logSubsystem, category: "handover")
    }

    /// The hand-over of the running App: its paired launcher, its data folder and its preferences.
    static func forApp(identity: AppIdentity, signIn: HandoverSignIn) -> AzuraHandover {
        AzuraHandover(launcher: .current, appDataFolder: identity.dataFolder,
                      appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0",
                      settingsTarget: DefaultsSettingsTarget(defaults: .standard, domainName: identity.bundleIdentifier),
                      signIn: signIn, logSubsystem: identity.bundleIdentifier)
    }

    /// The copy of the export kept for the library and for step 2.
    var keptExportFile: URL { appHandoverFolder.appendingPathComponent("azura-export.json") }
    /// What the App last answered (`HandoverRecord`).
    var recordFile: URL { appHandoverFolder.appendingPathComponent("answered.json") }

    // MARK: Finding an export

    /// Takes the export named by `--import-from-azura <path>`, if the arguments have one.
    func handleArguments(_ arguments: [String]) {
        guard let index = arguments.firstIndex(of: Self.argument) else { return }
        guard arguments.indices.contains(index + 1) else {
            log.error("\(Self.argument, privacy: .public) has no path")
            return
        }
        log.info("Started by Azura's launcher with an export")
        process(URL(fileURLWithPath: arguments[index + 1]))
    }

    /// Takes the paired launcher's export when one is there and has not been answered yet.
    func lookForExport() {
        guard FileManager.default.fileExists(atPath: launcher.exportFile.path) else { return }
        process(launcher.exportFile)
    }

    /// Checks an export and starts handling it. The same export twice (the argument, then the
    /// activation that follows) is handled once.
    func process(_ url: URL) {
        // Only a path inside the paired launcher's folder is ever read, and only there is an answer
        // written, even for a refused export.
        guard url.isInside(launcher.dataFolder) else {
            log.error("Ignored an export outside \(self.launcher.dataFolder.path, privacy: .public): \(url.path, privacy: .public)")
            return
        }
        let bytes = try? Data(contentsOf: url.resolvedFileURL)
        let digest = AzuraExportReader.Accepted.digest(of: bytes ?? Data(url.path.utf8))
        if active?.digest == digest { return }
        if HandoverRecord.read(from: recordFile)?.exportSHA256 == digest {
            log.debug("The export was answered already")
            return
        }

        let accepted: AzuraExportReader.Accepted
        do {
            accepted = try AzuraExportReader(launcher: launcher).read(url)
        } catch {
            log.error("Refused the export: \(error.message, privacy: .public)")
            leaveActive()
            answer(.failed(.exportInvalid, error.message, appVersion: appVersion), digest: digest)
            return
        }
        if active != nil { log.info("A newer export replaces the one under way") }
        leaveActive()

        let export = accepted.export
        if !accepted.unknownSettingsKeys.isEmpty {
            log.info("Settings the App does not know, ignored: \(accepted.unknownSettingsKeys.joined(separator: ", "), privacy: .public)")
        }
        let settings = merge.apply(export.settings, to: settingsTarget)
        log.info("Settings taken over: \(settings.applied.joined(separator: ", "), privacy: .public); kept the player's: \(settings.skipped.joined(separator: ", "), privacy: .public)")
        for line in settings.ignored { log.info("Setting not taken over: \(line, privacy: .public)") }
        active = (digest, export, accepted.data, settings.skipped)

        let expected = export.account?.alboriaAccountId
        let current = signIn.signedInAccount
        if let current, expected == nil || current.id == expected {
            log.info("Already signed in to \(current.displayName, privacy: .public)")
            finishDone(signedIn: true)
            return
        }
        phase = .waiting(Prompt(launcherAccount: export.account?.displayName ?? expected.map { "#\($0)" },
                                appAccount: current, localMode: export.isLocalMode))
        // Signed out with a launcher account to sign in to: the sign-in starts by itself. With another
        // account signed in, or in local mode, the player chooses first.
        if current == nil, expected != nil { startSignIn() }
    }

    // MARK: The player's choices

    /// Asks for a code and follows one attempt to link this install by the launcher's approval
    /// (`HandoverSignIn.linkByLauncher()`). Also the "new code" after a refused, expired or failed
    /// attempt, and the switch from another account the App is signed in to. An attempt under way is
    /// dropped first.
    func startSignIn() {
        // A launcher in local mode has no account to approve with: there it is `startAppSignIn()`.
        guard case .waiting(var prompt) = phase, !prompt.localMode, let active else { return }
        signInTask?.cancel()
        prompt.link = .asking
        phase = .waiting(prompt)
        let digest = active.digest
        let expected = active.export.account?.alboriaAccountId
        let events = signIn.linkByLauncher()
        signInTask = Task { [weak self] in
            var ended = false
            // Cancelling this task ends the stream, which tells the sign-in to stop polling.
            for await event in events {
                guard let self, !Task.isCancelled, self.active?.digest == digest else { return }
                ended = event.isEnding
                self.follow(event, expected: expected)
                if ended { break }
            }
            guard !ended, let self, !Task.isCancelled, self.active?.digest == digest else { return }
            self.follow(.failed(HandoverSignInError(message: "The sign-in stopped without an answer.")), expected: expected)
        }
    }

    /// Shows what the attempt reports, and finishes `done` once it is linked.
    private func follow(_ event: HandoverLinkEvent, expected: Int?) {
        guard case .waiting(var prompt) = phase else { return }
        switch event {
        case .code(let code, let expiresAt):
            log.info("Showing a code for the launcher to approve")
            prompt.link = .code(code, expiresAt: expiresAt)
        case .refused:
            log.info("The player refused this Mac in the launcher")
            lastSignInFailure = nil
            prompt.link = .refused
        case .expired:
            log.info("The code expired before it was approved")
            lastSignInFailure = nil
            prompt.link = .expired
        case .failed(let error):
            log.error("Sign-in failed: \(error.message, privacy: .public)")
            lastSignInFailure = error.message
            prompt.link = .failed(error.message)
        case .linked(let account):
            if let expected, account.id != expected {
                log.info("Signed in to \(account.displayName, privacy: .public), not the launcher's account; the App keeps it")
            } else {
                log.info("Signed in to \(account.displayName, privacy: .public)")
            }
            finishDone(signedIn: true)
            return
        }
        phase = .waiting(prompt)
    }

    /// Local mode: opens the App's own sign-in (an emailed code, to sign in or create an account),
    /// since the launcher has no account to approve with. Without one in this build, says so; the
    /// player can still go on without an account.
    func startAppSignIn() {
        guard case .waiting(var prompt) = phase, prompt.localMode else { return }
        signInTask?.cancel()
        signInTask = nil
        if signIn.offersAppSignIn {
            log.info("Opening the App's own sign-in")
            prompt.link = .appSignIn
        } else {
            log.error("Sign-in failed: \(UnavailableHandoverSignIn.message, privacy: .public)")
            lastSignInFailure = UnavailableHandoverSignIn.message
            prompt.link = .failed(UnavailableHandoverSignIn.message)
        }
        phase = .waiting(prompt)
    }

    /// The App's own sign-in form for the sheet, which reports back to `appSignInFinished(with:)`.
    func appSignInView() -> AnyView {
        signIn.appSignInView { [weak self] account in self?.appSignInFinished(with: account) }
    }

    /// The App's own sign-in ended: `done` with its account, or back to the choices without one.
    func appSignInFinished(with account: HandoverAccount?) {
        guard case .waiting(var prompt) = phase, prompt.link == .appSignIn else { return }
        guard let account else {
            log.info("The player left the App's sign-in without an account")
            prompt.link = .notStarted
            phase = .waiting(prompt)
            return
        }
        log.info("Signed in to \(account.displayName, privacy: .public) with the App's own sign-in")
        finishDone(signedIn: true)
    }

    /// Finishes with the account the App is signed in to, which is not the launcher's.
    func continueWithAppAccount() {
        guard case .waiting(let prompt) = phase, prompt.appAccount != nil else { return }
        log.info("The player keeps the App's account")
        finishDone(signedIn: true)
    }

    /// Finishes without an account: only for a launcher in local mode.
    func continueWithoutAccount() {
        guard case .waiting(let prompt) = phase, prompt.localMode else { return }
        log.info("The player goes on without an account")
        finishDone(signedIn: false)
    }

    /// The player gave up before signing in, without quitting.
    func cancel() {
        guard case .waiting = phase else { return }
        log.info("The player cancelled the hand-over")
        finishUnsigned()
    }

    /// The App is quitting: an export still waiting is answered now.
    func applicationWillTerminate() {
        guard case .waiting = phase else { return }
        log.info("The App quits before the hand-over finished")
        finishUnsigned()
    }

    /// Closes the sheet once the answer is written.
    func dismiss() {
        if case .finished = phase { phase = .idle }
    }

    // MARK: Answering

    /// `cancelled`, or `failed`/`sign_in_failed` when the last sign-in attempt failed. A refused or
    /// expired code is the player's choice or patience, not a failure: it answers `cancelled`.
    private func finishUnsigned() {
        guard let active else { return }
        let result: HandoverResult = if let lastSignInFailure {
            .failed(.signInFailed, lastSignInFailure, appVersion: appVersion, skippedSettings: active.skipped)
        } else {
            .cancelled(appVersion: appVersion, skippedSettings: active.skipped)
        }
        leaveActive()
        answer(result, digest: active.digest)
    }

    /// `done`: the export is kept for the library and step 2, then the launcher is told.
    private func finishDone(signedIn: Bool) {
        guard let active else { return }
        leaveActive()
        do {
            try FileManager.default.createDirectory(at: appHandoverFolder, withIntermediateDirectories: true)
            try AtomicFile.write(active.data, to: keptExportFile)
        } catch {
            // Without the copy the App could not play Azura's game later: the step is not done.
            log.error("Could not keep the export: \(String(describing: error), privacy: .public)")
            answer(.failed(.saveFailed, "The App could not keep the export: \(error)", appVersion: appVersion,
                           skippedSettings: active.skipped), digest: active.digest)
            return
        }
        answer(.done(appVersion: appVersion, signedIn: signedIn, skippedSettings: active.skipped), digest: active.digest)
    }

    /// Forgets the export under way and stops its sign-in.
    private func leaveActive() {
        signInTask?.cancel()
        signInTask = nil
        active = nil
        lastSignInFailure = nil
    }

    /// Writes `result.json` in the launcher's folder and records the answer, so the same export is not
    /// taken again.
    private func answer(_ result: HandoverResult, digest: String) {
        do {
            try AtomicFile.write(try result.encoded(), to: launcher.resultFile)
            log.info("Answered the launcher: \(result.status.rawValue, privacy: .public)\(result.error.map { " (\($0.code.rawValue))" } ?? "", privacy: .public)")
        } catch {
            log.error("Could not write \(self.launcher.resultFile.path, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        do {
            try FileManager.default.createDirectory(at: appHandoverFolder, withIntermediateDirectories: true)
            try HandoverRecord(exportSHA256: digest, status: result.status).write(to: recordFile)
        } catch {
            log.error("Could not record the answer: \(String(describing: error), privacy: .public)")
        }
        phase = .finished(result.status)
    }
}

/// What the App last answered, kept in its own data folder, so an export it answered is not taken
/// again at the next activation.
struct HandoverRecord: Codable, Equatable, Sendable {
    /// SHA-256 of the answered export's bytes, hex.
    var exportSHA256: String
    var status: HandoverResult.Status

    private enum CodingKeys: String, CodingKey {
        case exportSHA256 = "export_sha256", status
    }

    static func read(from url: URL) -> HandoverRecord? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(HandoverRecord.self, from: data)
    }

    func write(to url: URL) throws {
        try AtomicFile.write(try JSONEncoder().encode(self), to: url)
    }
}
