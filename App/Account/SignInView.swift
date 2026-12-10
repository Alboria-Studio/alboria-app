import SwiftUI

/// Linking this install to an Alboria account: the player gives their email (and a gamertag for a
/// new account), the server emails a 6-digit code, and the code links the App's device key to the
/// account. There is no password, as on the website, the launcher and the Sera hub.
struct SignInView: View {
    /// The DEV install fills in the code a development server gives in its answer.
    let isDev: Bool

    @Environment(SessionStore.self) private var session

    private enum Step { case details, code }

    @State private var step: Step = .details
    @State private var purpose: APIClient.CodePurpose = .signIn
    @State private var email = ""
    @State private var gamertag = ""
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?
    /// False until the server's `resend_in` has passed since the last code.
    @State private var canResend = false
    @State private var resendTimer: Task<Void, Never>?

    /// The server's own limits: an email with an @ and a dot after it, a gamertag of 1 to 15
    /// printable characters, a code of 6 digits.
    private var emailLooksValid: Bool {
        let trimmed = email.trimmingCharacters(in: .whitespaces)
        guard let at = trimmed.firstIndex(of: "@") else { return false }
        return at > trimmed.startIndex && trimmed[at...].dropFirst().contains(".") && !trimmed.contains(" ")
    }
    private var gamertagLooksValid: Bool {
        let trimmed = gamertag.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed.count <= 15 && !trimmed.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
    private var codeLooksValid: Bool { code.count == 6 && code.allSatisfy(\.isASCII) && code.allSatisfy(\.isNumber) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sign in to Alboria")
                .font(.title2.weight(.semibold))
            Text("Your account has no password: Alboria emails you a code to sign in on a new device. Friends, profiles and online play need an account.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let notice = session.problem {
                Label(notice, systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }

            switch step {
            case .details: detailsForm
            case .code: codeForm
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 440, alignment: .leading)
        .disabled(busy)
        .onDisappear { resendTimer?.cancel() }
    }

    private var detailsForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Account", selection: $purpose) {
                Text("I have an account").tag(APIClient.CodePurpose.signIn)
                Text("Create an account").tag(APIClient.CodePurpose.create)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            TextField("Email", text: $email)
                .textContentType(.emailAddress)
                .onSubmit(sendCode)
            if purpose == .create {
                TextField("Gamertag", text: $gamertag)
                    .textContentType(.username)
                    .onSubmit(sendCode)
                Text("Up to 15 characters. Friends see it as Gamertag#number.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Send code", action: sendCode)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!emailLooksValid || (purpose == .create && !gamertagLooksValid))
                if busy { ProgressView().controlSize(.small) }
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private var codeForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Alboria sent a 6-digit code to \(email.trimmingCharacters(in: .whitespaces)). It lasts 10 minutes.")
                .fixedSize(horizontal: false, vertical: true)
            TextField("Code", text: $code)
                .textContentType(.oneTimeCode)
                .font(.title3.monospacedDigit())
                .frame(maxWidth: 160)
                .onSubmit(confirm)
            HStack {
                Button(purpose == .create ? "Create account" : "Sign in", action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!codeLooksValid)
                Button("Send a new code", action: sendCode)
                    .disabled(!canResend)
                Button("Use another email") {
                    session.cancelLink()
                    resendTimer?.cancel()
                    code = ""
                    error = nil
                    step = .details
                }
                if busy { ProgressView().controlSize(.small) }
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    // MARK: Actions

    private func sendCode() {
        guard !busy, emailLooksValid, purpose == .signIn || gamertagLooksValid else { return }
        busy = true
        error = nil
        let email = email.trimmingCharacters(in: .whitespaces)
        let gamertag = purpose == .create ? gamertag.trimmingCharacters(in: .whitespaces) : nil
        Task {
            defer { busy = false }
            do throws(APIError) {
                let answer = try await session.requestCode(purpose: purpose, email: email, gamertag: gamertag)
                if answer.codeNeeded == false {
                    // The server sends no codes for now: the account is made at once, unverified.
                    try await session.confirmCode(nil)
                    return
                }
                code = isDev ? (answer.devCode ?? "") : ""
                step = .code
                waitBeforeResend(seconds: answer.resendIn ?? 60)
            } catch {
                self.error = AccountText.message(for: error)
            }
        }
    }

    private func confirm() {
        guard !busy, codeLooksValid else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do throws(APIError) {
                try await session.confirmCode(code)
                resendTimer?.cancel()
            } catch {
                self.error = AccountText.message(for: error)
                // A code that ran out, or ran out of tries, needs a new one: offer it at once.
                if error.code == "code_expired" || error.attemptsLeft == 0 { canResend = true }
            }
        }
    }

    private func waitBeforeResend(seconds: Int) {
        canResend = false
        resendTimer?.cancel()
        resendTimer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { canResend = true }
        }
    }
}
