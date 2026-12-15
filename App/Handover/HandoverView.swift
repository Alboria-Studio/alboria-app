import AppKit
import SwiftUI

/// The sheet shown while Azura's hand-over waits for the player: whose account the launcher had, the
/// code to approve in the launcher (or, in local mode, the App's own sign-in), and the choices that
/// finish the step (`AzuraHandover.Prompt`).
struct HandoverView: View {
    let handover: AzuraHandover
    let prompt: AzuraHandover.Prompt

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Finishing the move from Azura")
                .font(.title2.weight(.semibold))
            Text("Your settings from Azura's launcher are in the Alboria App now. Sign in to finish.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            accountText

            switch prompt.link {
            case .notStarted:
                EmptyView()
            case .asking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Getting a code…").foregroundStyle(.secondary)
                }
            case .code(let code, let expiresAt):
                HandoverCodeView(code: code, expiresAt: expiresAt)
            case .refused:
                problem("This Mac was refused in Azura's launcher. Get a new code to try again.", systemImage: "hand.raised")
            case .expired:
                problem("The code expired before it was approved. Get a new code to try again.", systemImage: "clock.badge.exclamationmark")
            case .failed(let message):
                problem(message, systemImage: "exclamationmark.triangle.fill")
            case .appSignIn:
                handover.appSignInView()
            }

            buttons
        }
        .padding(24)
        .frame(width: 460)
        .interactiveDismissDisabled()
    }

    /// Which account the App and the launcher have.
    @ViewBuilder private var accountText: some View {
        if let appAccount = prompt.appAccount {
            Text("This App is signed in as \(appAccount.displayName). It keeps that account unless you switch.")
                .fixedSize(horizontal: false, vertical: true)
            if let launcherAccount = prompt.launcherAccount {
                Text("Azura's launcher was signed in as \(launcherAccount). Switching signs \(appAccount.displayName) out of this Mac.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if let launcherAccount = prompt.launcherAccount {
            Text("Sign in as \(launcherAccount) by approving this Mac in Azura's launcher.")
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Azura's launcher had no Alboria account. You can sign in or create one here now, or go on without an account and sign in later.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var buttons: some View {
        HStack {
            Button("Cancel", role: .cancel) { handover.cancel() }
            Spacer()
            if prompt.localMode, prompt.appAccount == nil {
                Button("Continue without an account") { handover.continueWithoutAccount() }
            }
            if let appAccount = prompt.appAccount {
                if !prompt.isLinking {
                    Button(prompt.link == .notStarted ? "Switch account" : "Get a new code") { handover.startSignIn() }
                }
                Button("Continue as \(appAccount.displayName)") { handover.continueWithAppAccount() }
                    .keyboardShortcut(.defaultAction)
            } else if prompt.localMode {
                if !prompt.isLinking {
                    Button("Sign in") { handover.startAppSignIn() }
                        .keyboardShortcut(.defaultAction)
                }
            } else if !prompt.isLinking {
                Button(prompt.link == .notStarted ? "Sign in" : "Get a new code") { handover.startSignIn() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func problem(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The code to approve in Azura's launcher, large enough to read across the desk, with what to do with
/// it and how long it lasts.
struct HandoverCodeView: View {
    let code: String
    let expiresAt: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("In Azura's launcher, type this code:")
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(code)
                    .font(.system(size: 34, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(Self.waitingText(now: context.date, expiresAt: expiresAt))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    /// "Waiting for the launcher · 1:42 left", counting down to the code's end.
    static func waitingText(now: Date, expiresAt: Date) -> String {
        let left = max(0, Int(expiresAt.timeIntervalSince(now).rounded(.up)))
        return "Waiting for the launcher · \(left / 60):\(String(format: "%02d", left % 60)) left"
    }
}
