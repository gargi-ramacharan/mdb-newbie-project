import AuthenticationServices
import CryptoKit
import UIKit

/// Sign in with Google, through Supabase's OAuth flow rather than Google's own SDK, so the app
/// still needs no package. A web sheet takes the person to Google; Supabase redirects back to
/// `relive://auth-callback?code=…`, and the code is traded for a session (PKCE, so the code is
/// useless to anything that didn't start the sign-in). The app never sees a Google password.
enum GoogleSignIn {
    /// Must be listed under **Authentication > URL Configuration > Redirect URLs** in Supabase.
    static let redirect = URL(string: "relive://auth-callback")!

    struct PKCE: Sendable {
        var verifier: String
        var challenge: String
    }

    enum Failure: LocalizedError {
        case identityExists
        case noCode
        case provider(String)

        var errorDescription: String? {
            switch self {
            case .identityExists: "That Google account already belongs to another Re:live account."
            case .noCode: "Google didn't send a sign-in code. Try again."
            case .provider(let message): message
            }
        }
    }

    static func makePKCE() -> PKCE {
        let verifier = AppleSignIn.makeNonce()
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return PKCE(verifier: verifier, challenge: challenge)
    }

    /// Pulls the code (or the error) out of the redirect. Supabase may put either in the query
    /// or the fragment.
    static func code(from url: URL) throws -> String {
        var items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let fragment = url.fragment {
            items += URLComponents(string: "?\(fragment)")?.queryItems ?? []
        }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        if value("error_code") == "identity_already_exists" { throw Failure.identityExists }
        if let message = value("error_description") ?? value("error") {
            if message.localizedCaseInsensitiveContains("already linked") { throw Failure.identityExists }
            throw Failure.provider(message.replacingOccurrences(of: "+", with: " "))
        }
        guard let code = value("code"), !code.isEmpty else { throw Failure.noCode }
        return code
    }

    /// True when someone closed the Google sheet, which isn't worth an error message.
    static func wasCancelled(_ error: Error) -> Bool {
        (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
    }

    /// Shows the sign-in page and returns the URL Supabase redirects back to.
    @MainActor
    static func authenticate(_ url: URL) async throws -> URL {
        try await Runner().run(url)
    }

    @MainActor
    private final class Runner: NSObject, ASWebAuthenticationPresentationContextProviding {
        private var keepAlive: Runner?

        func run(_ url: URL) async throws -> URL {
            try await withCheckedThrowingContinuation { continuation in
                keepAlive = self
                let session = ASWebAuthenticationSession(
                    url: url, callbackURLScheme: GoogleSignIn.redirect.scheme
                ) { [self] callback, error in
                    MainActor.assumeIsolated {
                        if let callback {
                            continuation.resume(returning: callback)
                        } else {
                            continuation.resume(throwing: error ?? Failure.noCode)
                        }
                        keepAlive = nil
                    }
                }
                session.presentationContextProvider = self
                if !session.start() {
                    continuation.resume(throwing: Failure.provider("Couldn't open the Google sign-in page."))
                    keepAlive = nil
                }
            }
        }

        nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            MainActor.assumeIsolated {
                UIApplication.shared.connectedScenes
                    .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                    .first ?? ASPresentationAnchor()
            }
        }
    }
}
