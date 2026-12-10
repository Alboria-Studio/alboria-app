import SwiftUI

/// The Account place: the sign-in form while nobody is signed in, and otherwise who is signed in,
/// how the connection stands and the way to sign out.
struct AccountView: View {
    let identity: AppIdentity

    @Environment(SessionStore.self) private var session
    @State private var confirmingSignOut = false
    @State private var signingOut = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Account")
                    .font(.largeTitle.weight(.semibold))
                if session.state == .signedOut {
                    SignInView(isDev: identity.isDev)
                } else {
                    summary
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var summary: some View {
        GroupBox("Alboria account") {
            VStack(alignment: .leading, spacing: 12) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("Player").foregroundStyle(.secondary)
                        Text(session.account?.displayName ?? "…").font(.body.weight(.semibold))
                    }
                    GridRow {
                        Text("Status").foregroundStyle(.secondary)
                        status
                    }
                    if identity.isDev {
                        GridRow {
                            Text("Server").foregroundStyle(.secondary)
                            Text(session.api.baseURL.absoluteString).font(.body.monospaced())
                        }
                    }
                }
                .textSelection(.enabled)

                if let problem = session.problem {
                    Text(problem)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if session.state == .signedIn && !session.emailVerified {
                    Label("Your email is not verified yet.", systemImage: "envelope.badge")
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    if session.state == .offline || session.state == .refused {
                        Button("Try again") { session.retryNow() }
                    }
                    Button("Sign out…") { confirmingSignOut = true }
                        .disabled(signingOut)
                    if signingOut { ProgressView().controlSize(.small) }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .confirmationDialog("Sign out of Alboria on this Mac?", isPresented: $confirmingSignOut) {
            Button("Sign out", role: .destructive) {
                signingOut = true
                Task {
                    await session.signOut()
                    signingOut = false
                }
            }
            Button("Stay signed in", role: .cancel) {}
        } message: {
            Text("This Mac leaves your account's devices. Your account, friends and progress stay; sign in again any time with your email.")
        }
    }

    @ViewBuilder
    private var status: some View {
        switch session.state {
        case .signedIn:
            Label("Signed in", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .signingIn:
            Label("Signing in…", systemImage: "hourglass")
        case .offline:
            Label("Offline, trying again", systemImage: "wifi.slash").foregroundStyle(.orange)
        case .refused:
            Label("Refused by Alboria", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
        case .signedOut:
            Label("Signed out", systemImage: "person.crop.circle.badge.xmark")
        }
    }
}
