import SwiftUI

/// The welcome screen. With a backend, email and password are the main way in, with a round
/// Google button underneath.
struct OnboardingView: View {
    @Environment(TripStore.self) private var store
    @State private var creating = false
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""
    @State private var working = false
    @State private var problem: String?
    /// Set after creating an account that has to be confirmed by email first.
    @State private var confirmationSentTo: String?
    @State private var showingCredits = false
    /// The name prompt for trying the app without an account.
    @State private var askingGuestName = false
    @State private var guestName = ""
    @FocusState private var focus: Field?

    private enum Field { case name, email, password }

    /// Supabase's default minimum.
    private static let minimumPassword = 6

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSubmit: Bool {
        guard !working else { return false }
        guard store.hasBackend else { return !trimmedName.isEmpty }
        guard trimmedEmail.contains("@"), !password.isEmpty else { return false }
        return !creating || (password.count >= Self.minimumPassword && !trimmedName.isEmpty)
    }

    var body: some View {
        GeometryReader { screen in
            // Short phones (iPhone SE, mini) get a smaller logo and fewer postcards, so the form
            // still fits; on any phone the screen scrolls when the keyboard is up.
            let compact = screen.size.height < 760
            ScrollView {
                VStack(spacing: 0) {
                    header(compact: compact)
                    // Postcards fill whatever room is left above the form card. The shortest
                    // phones (iPhone SE) don't have room for them.
                    if screen.size.height >= 700 {
                        PlaceCarousel()
                            .frame(minHeight: 130, maxHeight: 380)
                            .padding(.top, 12)
                            .padding(.bottom, -36)
                    } else {
                        Spacer(minLength: 20)
                    }
                    card(compact: compact)
                }
                .frame(minHeight: screen.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        // Ink behind the logo; white at the bottom, so the card runs on under the home indicator.
        .background {
            VStack(spacing: 0) {
                Theme.ink
                Theme.thermal.frame(height: 120)
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showingCredits) { PhotoCreditsView() }
        .alert("What should friends call you?", isPresented: $askingGuestName) {
            TextField("First and last name", text: $guestName)
                .textContentType(.name)
                .textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) {}
            Button("Continue") { startAsGuest() }
        } message: {
            Text("Without an account, you can't get back into your trips after signing out.")
        }
        .onChange(of: creating) { problem = nil }
        .onChange(of: email) { problem = nil }
        .onChange(of: password) { problem = nil }
    }

    private func header(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Wordmark(size: compact ? 64 : 88, color: Theme.thermal)
            Text("Everyone's trip photos in one album, on one map.")
                .font(compact ? .headline : .title3)
                .foregroundStyle(Theme.thermal.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            // The postcards' licenses ask for their photographers to be named.
            Button("Photo credits") { showingCredits = true }
                .font(.caption2.weight(.medium))
                .foregroundStyle(Theme.thermal.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 28)
        .padding(.top, compact ? 24 : 56)
    }

    /// The form, on a white card rising from the bottom edge.
    private func card(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            if store.hasBackend {
                emailForm
            } else {
                nameOnlyForm
            }
        }
        .foregroundStyle(Theme.ink)
        .tint(Theme.ink)
        .frame(maxWidth: 520)
        .padding(.horizontal, 28)
        .padding(.top, compact ? 24 : 30)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 32, topTrailingRadius: 32, style: .continuous)
                .fill(Theme.thermal)
                .ignoresSafeArea(edges: .bottom)
        }
    }

    // MARK: With a backend: email first

    @ViewBuilder
    private var emailForm: some View {
        Text(creating ? "Create your account" : "Sign in")
            .font(Theme.title(30))
            .tracking(-0.8)

        VStack(spacing: 4) {
            if creating {
                UnderlinedField(title: "Your name", text: $name)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                    .focused($focus, equals: .name)
                    .submitLabel(.next)
                    .onSubmit { focus = .email }
            }
            UnderlinedField(title: "Email", text: $email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .email)
                .submitLabel(.next)
                .onSubmit { focus = .password }
            UnderlinedField(title: "Password", text: $password, secure: true)
                .textContentType(creating ? .newPassword : .password)
                .focused($focus, equals: .password)
                .submitLabel(.go)
                .onSubmit { submit() }
        }

        message

        Button(action: submit) {
            Group {
                if working {
                    ProgressView().tint(.white)
                } else {
                    Text(creating ? "Create account" : "Sign in")
                }
            }
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(Theme.ink, in: Capsule())
            .opacity(canSubmit || working ? 1 : 0.35)
        }
        .buttonStyle(PressScale())
        .disabled(!canSubmit)

        Button(creating ? "Already have an account? Sign in" : "New here? Create an account") {
            withAnimation(.snappy) { creating.toggle() }
        }
        .font(.subheadline.weight(.semibold))
        .frame(maxWidth: .infinity)

        orDivider

        RoundSignInButton(label: "Continue with Google") {
            Image("GoogleG").resizable().scaledToFit().frame(width: 24, height: 24)
        } action: {
            Task { await finishGoogle() }
        }
        .frame(maxWidth: .infinity)
        .disabled(working)

        Button("Try it without an account") {
            guestName = trimmedName
            askingGuestName = true
        }
        .font(.footnote.weight(.medium))
        .opacity(0.6)
        .frame(maxWidth: .infinity)
        .disabled(working)
    }

    @ViewBuilder
    private var message: some View {
        Group {
            if let problem {
                Text(problem).fontWeight(.semibold).foregroundStyle(Theme.tomato)
            } else if let confirmationSentTo {
                Text("We sent a link to \(confirmationSentTo). Open it to confirm your email, then sign in.")
            } else if creating {
                Text("At least \(Self.minimumPassword) characters. Your name is shown to friends on your trips.")
                    .opacity(0.6)
            }
        }
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var orDivider: some View {
        HStack(spacing: 12) {
            Rectangle().frame(height: 1).opacity(0.15)
            Text("or").font(.footnote).opacity(0.5)
            Rectangle().frame(height: 1).opacity(0.15)
        }
        .padding(.vertical, 2)
    }

    // MARK: Without a backend: just a name

    @ViewBuilder
    private var nameOnlyForm: some View {
        Text("Your name")
            .font(.subheadline.weight(.semibold))
        TextField("", text: $name, prompt: Text("First and last").foregroundStyle(Theme.ink.opacity(0.35)))
            .font(Theme.title(30))
            .tracking(-0.6)
            .textContentType(.name)
            .textInputAutocapitalization(.words)
            .submitLabel(.go)
            .onSubmit { submit() }
        Rectangle().frame(height: 1.5)
        Text(problem ?? "It's printed on every trip receipt you share.")
            .font(.footnote)
            .opacity(problem == nil ? 0.7 : 1)
        Button(action: submit) {
            Text("Start")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Theme.ink, in: Capsule())
                .opacity(canSubmit ? 1 : 0.35)
        }
        .disabled(!canSubmit)
        .padding(.top, 6)
    }

    // MARK: Actions

    private func submit() {
        guard canSubmit else { return }
        focus = nil
        Task {
            await runAsync(cancelled: { _ in false }) {
                if !store.hasBackend {
                    try await store.signIn(name: trimmedName)
                } else if creating {
                    let signedIn = try await store.signUp(email: trimmedEmail, password: password, name: trimmedName)
                    if !signedIn {
                        confirmationSentTo = trimmedEmail
                        creating = false
                        password = ""
                    }
                } else {
                    try await store.signIn(email: trimmedEmail, password: password)
                }
            }
        }
    }

    private func finishGoogle() async {
        await runAsync(cancelled: GoogleSignIn.wasCancelled) {
            try await store.signInWithGoogle(name: trimmedName.isEmpty ? nil : trimmedName)
        }
    }

    private func startAsGuest() {
        let chosen = guestName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chosen.isEmpty else { return }
        Task { await runAsync(cancelled: { _ in false }) { try await store.signIn(name: chosen) } }
    }

    /// Runs a sign-in, showing a spinner and any problem. Once signed in, this screen goes away.
    private func runAsync(cancelled: (Error) -> Bool, _ work: () async throws -> Void) async {
        guard !working else { return }
        working = true
        problem = nil
        defer { working = false }
        do {
            try await work()
        } catch {
            guard !cancelled(error) else { return }
            problem = error is URLError
                ? "Couldn't reach the server. Check your connection and try again."
                : error.localizedDescription
        }
    }
}

/// A text field with its label above and a rule below, in the welcome screen's style.
private struct UnderlinedField: View {
    let title: String
    @Binding var text: String
    var secure = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.semibold))
                .opacity(0.55)
            Group {
                if secure {
                    SecureField("", text: $text)
                } else {
                    TextField("", text: $text)
                }
            }
            .font(Theme.title(20, .medium))
            .frame(minHeight: 30)
            Rectangle().frame(height: 1.5)
        }
        .padding(.vertical, 4)
    }
}

/// A round outlined button holding a provider's logo.
private struct RoundSignInButton<Logo: View>: View {
    let label: String
    @ViewBuilder var logo: Logo
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            logo
                .foregroundStyle(Theme.ink)
                .frame(width: 56, height: 56)
                .background(Circle().fill(Theme.thermal))
                .overlay(Circle().strokeBorder(Theme.ink.opacity(0.18), lineWidth: 1.5))
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(label)
    }
}
