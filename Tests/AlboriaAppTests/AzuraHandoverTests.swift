import SwiftUI
import XCTest
@testable import AlboriaApp

/// A sign-in the tests drive: who is signed in, and what each attempt reports (one script per
/// attempt, the last one repeating). A gated attempt reports its code at once and waits for
/// `release()` before the rest.
@MainActor
private final class FakeSignIn: HandoverSignIn {
    static let carolina = HandoverAccount(id: 1234, displayName: "Carolina#97")
    static let expiry = Date(timeIntervalSince1970: 2_000_000_000)

    var signedInAccount: HandoverAccount?
    var attempts: [[HandoverLinkEvent]] = [[.code("ABCD-EFGH", expiresAt: expiry), .linked(carolina)]]
    var gated = false
    /// How many attempts were started.
    private(set) var calls = 0
    /// How many attempts the hand-over stopped reading before their ending (its stream was cancelled).
    private(set) var stopped = 0
    private var waiting: [(AsyncStream<HandoverLinkEvent>.Continuation, [HandoverLinkEvent])] = []

    func linkByLauncher() -> AsyncStream<HandoverLinkEvent> {
        calls += 1
        let script = attempts.count > 1 ? attempts.removeFirst() : attempts[0]
        let (stream, continuation) = AsyncStream.makeStream(of: HandoverLinkEvent.self)
        let codes = script.prefix { !$0.isEnding }
        codes.forEach { continuation.yield($0) }
        let rest = Array(script.dropFirst(codes.count))
        if gated {
            waiting.append((continuation, rest))
        } else {
            deliver(rest, to: continuation)
        }
        return stream
    }

    var offersAppSignIn = true
    /// The `finished` of the App sign-in form the hand-over asked for last: the test plays the form.
    private(set) var appSignInFinished: (@MainActor (HandoverAccount?) -> Void)?

    func appSignInView(finished: @escaping @MainActor (HandoverAccount?) -> Void) -> AnyView {
        appSignInFinished = finished
        return AnyView(EmptyView())
    }

    func release() {
        gated = false
        let pending = waiting
        waiting = []
        pending.forEach { deliver($0.1, to: $0.0) }
    }

    private func deliver(_ events: [HandoverLinkEvent], to continuation: AsyncStream<HandoverLinkEvent>.Continuation) {
        for event in events {
            if case .terminated = continuation.yield(event) {
                stopped += 1
                return
            }
            if case .linked(let account) = event { signedInAccount = account }
        }
        continuation.finish()
    }
}

@MainActor
final class AzuraHandoverTests: XCTestCase {
    private var fixture: HandoverFixture!
    private var store: TestDefaults!
    private var signIn: FakeSignIn!
    private var handover: AzuraHandover!

    override func setUp() async throws {
        fixture = try HandoverFixture()
        store = TestDefaults()
        signIn = FakeSignIn()
        handover = makeHandover()
    }

    override func tearDown() async throws {
        fixture.remove()
        store.remove()
    }

    private func makeHandover() -> AzuraHandover {
        AzuraHandover(launcher: fixture.launcher, appDataFolder: fixture.appData, appVersion: "1.0.0",
                      settingsTarget: store.target, merge: HandoverSettingsMerge(availableLocalizations: ["en", "es"]),
                      signIn: signIn, logSubsystem: "org.alboria.app.dev.tests")
    }

    /// Lets the hand-over's sign-in task run until `condition` holds (2 s at most).
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    private var prompt: AzuraHandover.Prompt? {
        if case .waiting(let prompt) = handover.phase { return prompt }
        return nil
    }

    // MARK: Signing in

    func testSignsInAndAnswersDone() async throws {
        let url = try fixture.writeExport(fixture.exportJSON(settings: ["ui_language": "es", "tester": false]))
        handover.handleArguments(["/Applications/Alboria App (DEV).app/Contents/MacOS/x", "--import-from-azura", url.path])
        await waitUntil { handover.phase == .finished(.done) }

        XCTAssertEqual(signIn.calls, 1, "signed out, the sign-in starts by itself")
        let result = try XCTUnwrap(fixture.result())
        XCTAssertEqual(result.status, .done)
        XCTAssertTrue(result.signedIn)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.appVersion, "1.0.0")
        XCTAssertEqual(try Data(contentsOf: handover.keptExportFile), try Data(contentsOf: url), "the export is kept byte for byte")
        XCTAssertEqual(store.defaults.stringArray(forKey: HandoverSettingsMerge.languageKey), ["es"])
    }

    func testReportsTheSettingsItKept() async throws {
        store.defaults.set(["en"], forKey: HandoverSettingsMerge.languageKey)
        handover.process(try fixture.writeExport(fixture.exportJSON(settings: ["ui_language": "es"])))
        await waitUntil { handover.phase == .finished(.done) }
        XCTAssertEqual(fixture.result()?.skippedSettings, ["ui_language"])
    }

    func testAlreadySignedInToTheLaunchersAccountFinishesAtOnce() throws {
        signIn.signedInAccount = HandoverAccount(id: 1234, displayName: "Carolina#97")
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        XCTAssertEqual(handover.phase, .finished(.done))
        XCTAssertEqual(signIn.calls, 0)
        XCTAssertEqual(fixture.result()?.signedIn, true)
    }

    /// Another account signed in: the App keeps it, says so, and finishes when the player goes on.
    func testAnotherAccountIsKeptWhenThePlayerGoesOn() throws {
        signIn.signedInAccount = HandoverAccount(id: 77, displayName: "Other#3")
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        XCTAssertEqual(prompt?.appAccount?.displayName, "Other#3")
        XCTAssertEqual(prompt?.launcherAccount, "Carolina#97")
        XCTAssertEqual(signIn.calls, 0, "nothing starts before the player chooses")
        XCTAssertNil(fixture.result())

        handover.continueWithAppAccount()
        XCTAssertEqual(fixture.result()?.status, .done)
        XCTAssertEqual(fixture.result()?.signedIn, true)
    }

    func testThePlayerCanSwitchToTheLaunchersAccountFirst() async throws {
        signIn.signedInAccount = HandoverAccount(id: 77, displayName: "Other#3")
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        handover.startSignIn()
        await waitUntil { handover.phase == .finished(.done) }
        XCTAssertEqual(signIn.calls, 1)
        XCTAssertEqual(signIn.signedInAccount, FakeSignIn.carolina)
    }

    func testLocalModeCanFinishWithoutAnAccount() throws {
        handover.process(try fixture.writeExport(fixture.exportJSON(account: .none)))
        XCTAssertEqual(prompt?.localMode, true)
        XCTAssertNil(prompt?.launcherAccount)
        XCTAssertEqual(signIn.calls, 0, "in local mode the player chooses whether to sign in")

        handover.continueWithoutAccount()
        let result = try XCTUnwrap(fixture.result())
        XCTAssertEqual(result.status, .done)
        XCTAssertFalse(result.signedIn)
        XCTAssertTrue(FileManager.default.fileExists(atPath: handover.keptExportFile.path))
    }

    /// Local mode: the launcher has no account to approve with, so "Sign in" is the App's own sign-in.
    func testLocalModeSignsInWithTheAppsOwnSignIn() throws {
        handover.process(try fixture.writeExport(fixture.exportJSON(account: .none)))
        handover.startSignIn()
        XCTAssertEqual(prompt?.link, .notStarted, "no launcher code in local mode")
        XCTAssertEqual(signIn.calls, 0)

        handover.startAppSignIn()
        XCTAssertEqual(prompt?.link, .appSignIn)
        _ = handover.appSignInView()
        let finished = try XCTUnwrap(signIn.appSignInFinished)
        finished(HandoverAccount(id: 55, displayName: "New#1"))
        XCTAssertEqual(fixture.result()?.status, .done)
        XCTAssertEqual(fixture.result()?.signedIn, true)
        XCTAssertEqual(signIn.calls, 0)
    }

    func testLeavingTheAppsSignInGoesBackToTheChoices() throws {
        handover.process(try fixture.writeExport(fixture.exportJSON(account: .none)))
        handover.startAppSignIn()
        _ = handover.appSignInView()
        try XCTUnwrap(signIn.appSignInFinished)(nil)
        XCTAssertEqual(prompt?.link, .notStarted)
        XCTAssertNil(fixture.result())

        handover.continueWithoutAccount()
        XCTAssertEqual(fixture.result()?.status, .done)
        XCTAssertEqual(fixture.result()?.signedIn, false)
    }

    func testQuittingDuringTheAppsSignInAnswersCancelled() throws {
        handover.process(try fixture.writeExport(fixture.exportJSON(account: .none)))
        handover.startAppSignIn()
        _ = handover.appSignInView()
        let finished = try XCTUnwrap(signIn.appSignInFinished)
        handover.applicationWillTerminate()
        XCTAssertEqual(fixture.result()?.status, .cancelled)

        finished(HandoverAccount(id: 55, displayName: "New#1"))
        XCTAssertEqual(fixture.result()?.status, .cancelled, "a sign-in that ends after quitting changes nothing")
    }

    /// The App's own sign-in is only for local mode, where the launcher cannot approve.
    func testTheAppsSignInIsOnlyForLocalMode() async throws {
        signIn.gated = true
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        await waitUntil { prompt?.isLinking == true }
        handover.startAppSignIn()
        XCTAssertNotEqual(prompt?.link, .appSignIn)
        signIn.release()
        await waitUntil { handover.phase == .finished(.done) }
    }

    func testOnlyLocalModeMayGoOnWithoutAnAccount() async throws {
        signIn.gated = true
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        handover.continueWithoutAccount()
        XCTAssertNil(fixture.result())
        XCTAssertNotNil(prompt)
        signIn.release()
        await waitUntil { handover.phase == .finished(.done) }
    }

    // MARK: The code

    /// Signed out: the code shows at once and the step waits until the launcher approves it.
    func testShowsTheCodeUntilTheLauncherApprovesIt() async throws {
        signIn.gated = true
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        await waitUntil { prompt?.link == .code("ABCD-EFGH", expiresAt: FakeSignIn.expiry) }
        XCTAssertEqual(prompt?.isLinking, true)
        XCTAssertNil(fixture.result())

        signIn.release()
        await waitUntil { handover.phase == .finished(.done) }
        XCTAssertEqual(signIn.stopped, 0)
    }

    /// A refused code is the player's no: the step waits, a new code may be asked for, and quitting
    /// then is a cancel, not a failure.
    func testARefusedCodeWaitsAndQuittingAnswersCancelled() async throws {
        signIn.attempts = [[.code("ABCD-EFGH", expiresAt: FakeSignIn.expiry), .refused]]
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        await waitUntil { prompt?.link == .refused }
        XCTAssertNil(fixture.result())

        handover.applicationWillTerminate()
        XCTAssertEqual(fixture.result()?.status, .cancelled)
        XCTAssertNil(fixture.result()?.error)
    }

    func testAnExpiredCodeCanBeReplacedByANewOne() async throws {
        signIn.attempts = [[.code("ABCD-EFGH", expiresAt: FakeSignIn.expiry), .expired],
                           [.code("WXYZ-2345", expiresAt: FakeSignIn.expiry), .linked(FakeSignIn.carolina)]]
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        await waitUntil { prompt?.link == .expired }

        handover.startSignIn()
        await waitUntil { handover.phase == .finished(.done) }
        XCTAssertEqual(signIn.calls, 2)
    }

    /// A refused switch leaves the App's own account signed in, and the player can still keep it.
    func testARefusedSwitchKeepsTheAppsAccount() async throws {
        let other = HandoverAccount(id: 77, displayName: "Other#3")
        signIn.signedInAccount = other
        signIn.attempts = [[.code("ABCD-EFGH", expiresAt: FakeSignIn.expiry), .refused]]
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        handover.startSignIn()
        await waitUntil { prompt?.link == .refused }
        XCTAssertEqual(prompt?.appAccount, other)

        handover.continueWithAppAccount()
        XCTAssertEqual(fixture.result()?.status, .done)
        XCTAssertEqual(signIn.signedInAccount, other)
    }

    /// Asking for a new code drops the attempt under way, so its polling stops.
    func testANewCodeStopsTheAttemptUnderWay() async throws {
        signIn.gated = true
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        await waitUntil { prompt?.link == .code("ABCD-EFGH", expiresAt: FakeSignIn.expiry) }
        handover.startSignIn()
        await waitUntil { signIn.calls == 2 && prompt?.isLinking == true }
        try await Task.sleep(for: .milliseconds(20))

        signIn.release()
        await waitUntil { handover.phase == .finished(.done) }
        XCTAssertEqual(signIn.stopped, 1, "only the dropped attempt was stopped")
    }

    /// An attempt that ends without saying how is a failure the player can retry.
    func testAnAttemptWithoutAnEndingFails() async throws {
        signIn.attempts = [[.code("ABCD-EFGH", expiresAt: FakeSignIn.expiry)]]
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        await waitUntil { prompt?.link == .failed("The sign-in stopped without an answer.") }
        handover.applicationWillTerminate()
        XCTAssertEqual(fixture.result()?.error?.code, .signInFailed)
    }

    /// The build without a sign-in the launcher can approve: every attempt fails with a message, and
    /// a launcher in local mode can still finish without an account.
    func testTheUnavailableSignInFailsAndLocalModeStillFinishes() async throws {
        let unavailable = UnavailableHandoverSignIn()
        let handover = AzuraHandover(launcher: fixture.launcher, appDataFolder: fixture.appData, appVersion: "1.0.0",
                                     settingsTarget: store.target, merge: HandoverSettingsMerge(availableLocalizations: ["en"]),
                                     signIn: unavailable, logSubsystem: "org.alboria.app.dev.tests")
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        await waitUntil { handover.phase == .waiting(AzuraHandover.Prompt(launcherAccount: "Carolina#97", appAccount: nil, localMode: false,
                                                                        link: .failed(UnavailableHandoverSignIn.message))) }
        handover.applicationWillTerminate()
        XCTAssertEqual(fixture.result()?.error?.code, .signInFailed)
        XCTAssertEqual(fixture.result()?.error?.message, UnavailableHandoverSignIn.message)

        try fixture.writeExport(fixture.exportJSON(["written_at": "2026-12-14T09:00:00Z"], account: .none))
        handover.lookForExport()
        handover.startAppSignIn()
        XCTAssertEqual(handover.phase, .waiting(AzuraHandover.Prompt(launcherAccount: nil, appAccount: nil, localMode: true,
                                                                    link: .failed(UnavailableHandoverSignIn.message))),
                       "no App sign-in in this build either")
        handover.continueWithoutAccount()
        XCTAssertEqual(fixture.result()?.status, .done)
        XCTAssertEqual(fixture.result()?.signedIn, false)
    }

    func testTheCodeCountsDown() {
        let end = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(HandoverCodeView.waitingText(now: end.addingTimeInterval(-102), expiresAt: end), "Waiting for the launcher · 1:42 left")
        XCTAssertEqual(HandoverCodeView.waitingText(now: end.addingTimeInterval(-0.4), expiresAt: end), "Waiting for the launcher · 0:01 left")
        XCTAssertEqual(HandoverCodeView.waitingText(now: end.addingTimeInterval(5), expiresAt: end), "Waiting for the launcher · 0:00 left")
    }

    // MARK: Cancelled, failed and late answers

    func testQuittingBeforeSigningInAnswersCancelled() async throws {
        signIn.gated = true
        handover.process(try fixture.writeExport(fixture.exportJSON(settings: ["testing_builds": true, "tester": true])))
        await waitUntil { prompt?.link == .code("ABCD-EFGH", expiresAt: FakeSignIn.expiry) }
        handover.applicationWillTerminate()

        let result = try XCTUnwrap(fixture.result())
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertFalse(result.signedIn)
        XCTAssertNil(result.error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: handover.keptExportFile.path), "only a done step keeps the export")

        // The attempt is stopped, and what it would answer afterwards changes nothing.
        signIn.release()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(signIn.stopped, 1, "the hand-over stops reading, so the sign-in stops polling")
        XCTAssertEqual(fixture.result()?.status, .cancelled)
    }

    func testTheCancelButtonAnswersCancelled() throws {
        handover.process(try fixture.writeExport(fixture.exportJSON(account: .none)))
        handover.cancel()
        XCTAssertEqual(fixture.result()?.status, .cancelled)
        XCTAssertEqual(handover.phase, .finished(.cancelled))
    }

    func testQuittingAfterAFailedSignInAnswersSignInFailed() async throws {
        signIn.attempts = [[.code("ABCD-EFGH", expiresAt: FakeSignIn.expiry),
                            .failed(HandoverSignInError(message: "The server cannot be reached"))]]
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        await waitUntil { prompt?.link == .failed("The server cannot be reached") }
        XCTAssertNil(fixture.result(), "a failed attempt can be retried; the step waits")
        XCTAssertEqual(prompt?.isLinking, false)

        handover.applicationWillTerminate()
        let result = try XCTUnwrap(fixture.result())
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.error?.code, .signInFailed)
        XCTAssertEqual(result.error?.message, "The server cannot be reached")
    }

    func testARetryAfterAFailureCanStillFinish() async throws {
        signIn.attempts = [[.failed(HandoverSignInError(message: "offline"))],
                           [.code("WXYZ-2345", expiresAt: FakeSignIn.expiry), .linked(FakeSignIn.carolina)]]
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        await waitUntil { prompt?.link == .failed("offline") }
        handover.startSignIn()
        await waitUntil { handover.phase == .finished(.done) }
        XCTAssertNil(fixture.result()?.error)
    }

    /// The App answers whenever it finishes, also after the launcher stopped waiting (and even with
    /// no result file left from before).
    func testALateSignInStillAnswersDone() async throws {
        signIn.gated = true
        handover.process(try fixture.writeExport(fixture.exportJSON()))
        await waitUntil { prompt?.isLinking == true && signIn.calls == 1 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(fixture.result(), "nothing is written while the player has not signed in")

        signIn.release()
        await waitUntil { fixture.result()?.status == .done }
    }

    /// Without its copy of the export the App could not play Azura's game later: the step fails.
    func testAnExportTheAppCannotKeepAnswersSaveFailed() throws {
        // A file where the App's data folder should be: its handover folder cannot be made.
        try FileManager.default.createDirectory(at: fixture.appData.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: fixture.appData)
        signIn.signedInAccount = HandoverAccount(id: 1234, displayName: "Carolina#97")
        handover.process(try fixture.writeExport(fixture.exportJSON()))

        let result = try XCTUnwrap(fixture.result())
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.error?.code, .saveFailed)
        XCTAssertFalse(result.signedIn)
    }

    // MARK: Which exports are taken

    func testARefusedExportIsAnsweredExportInvalidOnce() throws {
        handover.process(try fixture.writeExport(fixture.exportJSON(["format": 2])))
        let result = try XCTUnwrap(fixture.result())
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.error?.code, .exportInvalid)
        XCTAssertEqual(signIn.calls, 0)

        try FileManager.default.removeItem(at: fixture.launcher.resultFile)
        handover.lookForExport()
        XCTAssertNil(fixture.result(), "the same export is not answered again at the next activation")
    }

    func testAnExportOutsideTheLauncherFolderGetsNoAnswer() throws {
        let outside = fixture.support.appendingPathComponent("elsewhere/handover.json")
        try fixture.writeExport(fixture.exportJSON(), to: outside)
        handover.handleArguments(["app", "--import-from-azura", outside.path])
        XCTAssertNil(fixture.result())
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.deletingLastPathComponent().appendingPathComponent("result.json").path))
        XCTAssertEqual(handover.phase, .idle)
    }

    /// `open --args` does not reach a running App: the export is found at the next activation.
    func testFindsTheExportWithoutTheArgument() async throws {
        handover.lookForExport()
        XCTAssertEqual(handover.phase, .idle, "no export, nothing to do")
        try fixture.writeExport(fixture.exportJSON())
        handover.lookForExport()
        await waitUntil { handover.phase == .finished(.done) }
    }

    /// The argument at launch and the activation that follows name the same export: handled once.
    func testTheSameExportIsHandledOnce() async throws {
        signIn.gated = true
        let url = try fixture.writeExport(fixture.exportJSON())
        handover.handleArguments(["app", "--import-from-azura", url.path])
        handover.lookForExport()
        await waitUntil { prompt?.link == .code("ABCD-EFGH", expiresAt: FakeSignIn.expiry) }
        XCTAssertEqual(signIn.calls, 1)
        signIn.release()
        await waitUntil { handover.phase == .finished(.done) }
        handover.lookForExport()
        XCTAssertEqual(signIn.calls, 1)

        // A new App (the next start) remembers the answer too.
        let restarted = makeHandover()
        restarted.lookForExport()
        XCTAssertEqual(restarted.phase, .idle)
    }

    /// After a cancelled step the launcher offers it again with a new export, which is taken.
    func testANewExportIsTakenAfterACancelledOne() async throws {
        handover.process(try fixture.writeExport(fixture.exportJSON(account: .none)))
        handover.cancel()
        XCTAssertEqual(fixture.result()?.status, .cancelled)

        try fixture.writeExport(fixture.exportJSON(["written_at": "2026-12-14T09:00:00Z"]))
        handover.lookForExport()
        await waitUntil { fixture.result()?.status == .done }
    }

    func testArgumentWithoutAPathIsIgnored() {
        handover.handleArguments(["app", "--import-from-azura"])
        handover.handleArguments(["app", "-NSDocumentRevisionsDebugMode", "YES"])
        XCTAssertEqual(handover.phase, .idle)
        XCTAssertNil(fixture.result())
    }
}
