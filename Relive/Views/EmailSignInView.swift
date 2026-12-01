import SwiftUI

/// Sign in, or create an account, with an email and password.
struct EmailSignInView: View {
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false
    @State private var email = ""
    @State private var password = ""
    @State private var name: String
    @State private var working = false
    @State private var problem: String?
    /// Set after creating an account that has to be confirmed by email first.
    @State private var confirmationSentTo: String?

    /// Supabase's default minimum.
    private static let minimumPassword = 6

    init(name: String) {
        _name = State(initialValue: name)
    }

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSubmit: Bool {
        guard trimmedEmail.contains("@"), !password.isEmpty else { return false }
        return !creating || (password.count >= Self.minimumPassword && !trimmedName.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("", selection: $creating) {
                        Text("Sign in").tag(false)
                        Text("Create account").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    if creating {
                        TextField("Your name", text: $name)
                            .textContentType(.name)
                            .textInputAutocapitalization(.words)
                    }
                    TextField("Email", text: $email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                        .textContentType(creating ? .newPassword : .password)
                        .submitLabel(.go)
                        .onSubmit { submit() }
                } footer: {
                    if let problem {
                        Text(problem).foregroundStyle(.red)
                    } else if let confirmationSentTo {
                        Text("We sent a link to \(confirmationSentTo). Open it to confirm your email, then sign in here.")
                    } else if creating {
                        Text("At least \(Self.minimumPassword) characters. Your name is shown to friends on your trips.")
                    } else {
                        Text("Use the email and password you signed up with.")
                    }
                }
            }
            .paperForm()
            .navigationTitle(creating ? "Create account" : "Sign in with email")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: creating) { problem = nil }
            .onChange(of: email) { problem = nil }
            .onChange(of: password) { problem = nil }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button(creating ? "Create" : "Sign in") { submit() }
                            .disabled(!canSubmit)
                    }
                }
            }
        }
    }

    private func submit() {
        guard canSubmit, !working else { return }
        working = true
        problem = nil
        Task {
            defer { working = false }
            do {
                if creating {
                    let signedIn = try await store.signUp(email: trimmedEmail, password: password, name: trimmedName)
                    if !signedIn {
                        confirmationSentTo = trimmedEmail
                        creating = false
                        password = ""
                    }
                } else {
                    try await store.signIn(email: trimmedEmail, password: password)
                }
                // Once signed in, the welcome screen (and this sheet with it) goes away.
            } catch {
                problem = error is URLError
                    ? "Couldn't reach the server. Check your connection and try again."
                    : error.localizedDescription
            }
        }
    }
}
