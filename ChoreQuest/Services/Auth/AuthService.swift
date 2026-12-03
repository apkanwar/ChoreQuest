import Foundation
#if canImport(UIKit)
import UIKit
#endif

enum AuthError: LocalizedError {
    case notConfigured
    case cancelled
    case invalidCredentials
    case emailAlreadyInUse
    case weakPassword
    case recentLoginRequired
    case unknown

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Firebase Auth is not configured. Install FirebaseAuth via Swift Package Manager and configure the app."
        case .cancelled:
            return "The sign-in request was cancelled."
        case .invalidCredentials:
            return "The email or password you entered is incorrect."
        case .emailAlreadyInUse:
            return "An account already exists with this email address."
        case .weakPassword:
            return "Choose a stronger password with at least six characters."
        case .recentLoginRequired:
            return "For your security, please sign out, sign back in, and then try deleting your account again."
        case .unknown:
            return "An unknown error occurred during authentication."
        }
    }
}

protocol AuthService {
    var currentUser: AuthenticatedUser? { get }
    func signInWithApple() async throws -> AuthenticatedUser
    func signInWithGoogle(presentingController: UIViewController?) async throws -> AuthenticatedUser
    func signInWithEmail(_ email: String, password: String) async throws -> AuthenticatedUser
    func signUpWithEmail(_ email: String, password: String) async throws -> AuthenticatedUser
    func signOut() throws
    /// Confirms the user's identity right before account deletion so that the
    /// final `deleteCurrentUser()` cannot fail with "requires recent login" after
    /// app data has already been removed. Must be called before deleting any data.
    func reauthenticateForAccountDeletion(presentingController: UIViewController?) async throws
    func deleteCurrentUser() async throws
}

extension AuthService {
    func reauthenticateForAccountDeletion(presentingController: UIViewController?) async throws {}
}

struct AuthServiceFactory {
    static func make() -> AuthService {
        #if canImport(FirebaseAuth)
        return FirebaseAuthService()
        #else
        return MockAuthService()
        #endif
    }
}

#if canImport(FirebaseAuth)
import FirebaseAuth
import FirebaseCore
import AuthenticationServices
import CryptoKit
import Security
#if canImport(GoogleSignIn)
import GoogleSignIn
#endif

final class FirebaseAuthService: NSObject, AuthService {
    private var currentNonce: String?
    /// Fresh Sign in with Apple authorization code captured during re-authentication,
    /// used to revoke the user's Apple tokens when the account is deleted
    /// (App Store Review Guideline 5.1.1(v)).
    private var pendingAppleAuthorizationCode: String?

    var currentUser: AuthenticatedUser? {
        guard let user = Auth.auth().currentUser else { return nil }
        return AuthenticatedUser(id: user.uid, displayName: user.displayName, email: user.email)
    }

    func signInWithApple() async throws -> AuthenticatedUser {
        let apple = try await requestAppleCredential(scopes: [.fullName, .email])
        return try await authenticate {
            try await Auth.auth().signIn(with: apple.credential)
        }
    }

    func signInWithGoogle(presentingController: UIViewController?) async throws -> AuthenticatedUser {
#if canImport(GoogleSignIn)
        guard let presentingController else { throw AuthError.notConfigured }
        guard let clientID = FirebaseApp.app()?.options.clientID else {
            throw AuthError.notConfigured
        }

        let configuration = GIDConfiguration(clientID: clientID)
        GIDSignIn.sharedInstance.configuration = configuration

        let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presentingController)
        guard let idToken = result.user.idToken?.tokenString else { throw AuthError.unknown }
        let credential = GoogleAuthProvider.credential(withIDToken: idToken, accessToken: result.user.accessToken.tokenString)

        return try await authenticate {
            try await Auth.auth().signIn(with: credential)
        }
#else
        throw AuthError.notConfigured
#endif
    }

    func signInWithEmail(_ email: String, password: String) async throws -> AuthenticatedUser {
        return try await authenticate {
            try await Auth.auth().signIn(withEmail: email, password: password)
        }
    }

    func signUpWithEmail(_ email: String, password: String) async throws -> AuthenticatedUser {
        return try await authenticate {
            try await Auth.auth().createUser(withEmail: email, password: password)
        }
    }

    func signOut() throws {
        try Auth.auth().signOut()
    }

    func reauthenticateForAccountDeletion(presentingController: UIViewController?) async throws {
        guard let user = Auth.auth().currentUser else { return }
        let providerIds = Set(user.providerData.map(\.providerID))
        do {
            if providerIds.contains("apple.com") {
                let apple = try await requestAppleCredential(scopes: [])
                _ = try await user.reauthenticate(with: apple.credential)
                pendingAppleAuthorizationCode = apple.authorizationCode
            } else if providerIds.contains("google.com") {
#if canImport(GoogleSignIn)
                guard let presentingController,
                      let clientID = FirebaseApp.app()?.options.clientID else {
                    throw AuthError.notConfigured
                }
                GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
                let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presentingController)
                guard let idToken = result.user.idToken?.tokenString else { throw AuthError.unknown }
                let credential = GoogleAuthProvider.credential(withIDToken: idToken, accessToken: result.user.accessToken.tokenString)
                _ = try await user.reauthenticate(with: credential)
#else
                throw AuthError.notConfigured
#endif
            } else {
                // Email/password (no in-app password prompt): only proceed if the
                // sign-in is recent enough for Firebase to allow deletion.
                let lastSignIn = user.metadata.lastSignInDate ?? .distantPast
                if Date().timeIntervalSince(lastSignIn) > 4 * 60 {
                    throw AuthError.recentLoginRequired
                }
            }
        } catch {
            throw mapAuthError(error)
        }
    }

    func deleteCurrentUser() async throws {
        guard let user = Auth.auth().currentUser else { return }
        if let authorizationCode = pendingAppleAuthorizationCode {
            pendingAppleAuthorizationCode = nil
            do {
                try await Auth.auth().revokeToken(withAuthorizationCode: authorizationCode)
            } catch {
                // Revocation failure must not leave a half-deleted account; log and continue.
                NSLog("Sign in with Apple token revocation failed: %@", String(describing: error))
            }
        }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                user.delete { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: ())
                    }
                }
            }
        } catch {
            throw mapAuthError(error)
        }
    }
}

private extension FirebaseAuthService {
    struct AppleCredentialResult {
        let credential: OAuthCredential
        let authorizationCode: String?
    }

    func requestAppleCredential(scopes: [ASAuthorization.Scope]) async throws -> AppleCredentialResult {
        let nonce = randomNonceString()
        currentNonce = nonce

        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = scopes
        request.nonce = sha256(nonce)

        let controller = ASAuthorizationController(authorizationRequests: [request])
        let delegate = AppleSignInDelegate()
        controller.delegate = delegate
        controller.presentationContextProvider = delegate

        try await delegate.perform(controller)

        guard
            let appleCredential = delegate.credential,
            let identityToken = appleCredential.identityToken,
            let tokenString = String(data: identityToken, encoding: .utf8),
            let nonce = currentNonce
        else {
            throw AuthError.unknown
        }

        let credential = OAuthProvider.appleCredential(
            withIDToken: tokenString,
            rawNonce: nonce,
            fullName: appleCredential.fullName
        )
        let authorizationCode = appleCredential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        return AppleCredentialResult(credential: credential, authorizationCode: authorizationCode)
    }

    func authenticate(_ operation: @escaping () async throws -> AuthDataResult) async throws -> AuthenticatedUser {
        do {
            let result = try await operation()
            return makeUser(from: result)
        } catch {
            throw mapAuthError(error)
        }
    }

    func makeUser(from result: AuthDataResult) -> AuthenticatedUser {
        AuthenticatedUser(
            id: result.user.uid,
            displayName: result.user.displayName,
            email: result.user.email
        )
    }

    func randomNonceString(length: Int = 32) -> String {
        precondition(length > 0)
        let charset: [Character] = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var result = ""
        var remainingLength = length

        while remainingLength > 0 {
            var randoms = [UInt8](repeating: 0, count: 16)
            let errorCode = SecRandomCopyBytes(kSecRandomDefault, randoms.count, &randoms)
            if errorCode != errSecSuccess {
                fatalError("Unable to generate nonce. SecRandomCopyBytes failed with OSStatus \(errorCode)")
            }

            randoms.forEach { random in
                if remainingLength == 0 { return }
                if random < charset.count {
                    result.append(charset[Int(random)])
                    remainingLength -= 1
                }
            }
        }
        return result
    }

    func sha256(_ input: String) -> String {
        let inputData = Data(input.utf8)
        let hashedData = SHA256.hash(data: inputData)
        return hashedData.compactMap { String(format: "%02x", $0) }.joined()
    }

    func mapAuthError(_ error: Error) -> Error {
        if isCancelledAuthError(error) {
            return AuthError.cancelled
        }

        let nsError = error as NSError
        guard nsError.domain == AuthErrorDomain, let code = AuthErrorCode(rawValue: nsError.code) else {
            return error
        }

        switch code {
        case .emailAlreadyInUse:
            return AuthError.emailAlreadyInUse
        case .weakPassword:
            return AuthError.weakPassword
        case .wrongPassword, .invalidEmail, .userNotFound, .invalidCredential:
            return AuthError.invalidCredentials
        case .requiresRecentLogin:
            return AuthError.recentLoginRequired
        default:
            return error
        }
    }

    func isCancelledAuthError(_ error: Error) -> Bool {
        if let authError = error as? AuthError, authError == .cancelled {
            return true
        }

        #if canImport(AuthenticationServices)
        if let authorizationError = error as? ASAuthorizationError,
           authorizationError.code == .canceled {
            return true
        }
        #endif

        #if canImport(GoogleSignIn)
        let nsError = error as NSError
        if nsError.domain == kGIDSignInErrorDomain,
           nsError.code == GIDSignInError.canceled.rawValue {
            return true
        }
        #endif

        return false
    }
}

private final class AppleSignInDelegate: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<Void, Error>?
    fileprivate var credential: ASAuthorizationAppleIDCredential?

    func perform(_ controller: ASAuthorizationController) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.continuation = continuation
            controller.performRequests()
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        credential = authorization.credential as? ASAuthorizationAppleIDCredential
        continuation?.resume(returning: ())
        continuation = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        if let authorizationError = error as? ASAuthorizationError,
           authorizationError.code == .canceled {
            continuation?.resume(throwing: AuthError.cancelled)
        } else {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        #if canImport(UIKit)
        // Prefer the current key window if available.
        let windowScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }

        if let keyWindow = windowScenes
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow }) {
            return keyWindow
        }

        // If no key window is available, return any existing window from any connected scene.
        if let anyWindow = windowScenes
            .flatMap({ $0.windows })
            .first {
            return anyWindow
        }

        // Fallback: create a window anchored to a foreground-active scene.
        if let activeScene = windowScenes.first(where: { $0.activationState == .foregroundActive }) {
            return UIWindow(windowScene: activeScene)
        }

        // Fallback: create a window for any available scene.
        if let anyScene = windowScenes.first {
            return UIWindow(windowScene: anyScene)
        }

        // Ultimate fallback: If no scenes are available, fail fast on iOS 26+ where unattached windows are not supported.
        // On earlier iOS versions, fall back to an unattached window to satisfy the anchor requirement.
        if #available(iOS 26, *) {
            preconditionFailure("No UIWindowScene available to provide a presentation anchor for ASAuthorizationController.")
        } else {
            return UIWindow(frame: .zero)
        }

        #else
        return ASPresentationAnchor()
        #endif
    }
}

#else

final class FirebaseAuthService: AuthService {
    var currentUser: AuthenticatedUser? { nil }

    func signInWithApple() async throws -> AuthenticatedUser {
        throw AuthError.notConfigured
    }

    func signInWithGoogle(presentingController: UIViewController?) async throws -> AuthenticatedUser {
        throw AuthError.notConfigured
    }

    func signInWithEmail(_ email: String, password: String) async throws -> AuthenticatedUser {
        throw AuthError.notConfigured
    }

    func signUpWithEmail(_ email: String, password: String) async throws -> AuthenticatedUser {
        throw AuthError.notConfigured
    }

    func signOut() throws {
        throw AuthError.notConfigured
    }

    func deleteCurrentUser() async throws {
        throw AuthError.notConfigured
    }
}

#endif

// Debug builds only (previews and unit tests).
#if DEBUG
final class MockAuthService: AuthService {
    private(set) var currentUser: AuthenticatedUser?
    private var storedEmailUsers: [String: (password: String, user: AuthenticatedUser)] = [:]

    func signInWithApple() async throws -> AuthenticatedUser {
        let user = AuthenticatedUser(id: UUID().uuidString, displayName: "Apple Tester", email: "test@example.com")
        currentUser = user
        return user
    }

    func signInWithGoogle(presentingController: UIViewController?) async throws -> AuthenticatedUser {
        let user = AuthenticatedUser(id: UUID().uuidString, displayName: "Google Tester", email: "tester@example.com")
        currentUser = user
        return user
    }

    func signInWithEmail(_ email: String, password: String) async throws -> AuthenticatedUser {
        let key = email.lowercased()
        guard let entry = storedEmailUsers[key], entry.password == password else {
            throw AuthError.invalidCredentials
        }
        currentUser = entry.user
        return entry.user
    }

    func signUpWithEmail(_ email: String, password: String) async throws -> AuthenticatedUser {
        let key = email.lowercased()
        guard storedEmailUsers[key] == nil else {
            throw AuthError.emailAlreadyInUse
        }
        guard password.count >= 6 else {
            throw AuthError.weakPassword
        }

        let user = AuthenticatedUser(id: UUID().uuidString, displayName: nil, email: email)
        storedEmailUsers[key] = (password, user)
        currentUser = user
        return user
    }

    func signOut() throws {
        currentUser = nil
    }

    func deleteCurrentUser() async throws {
        if let email = currentUser?.email {
            storedEmailUsers.removeValue(forKey: email.lowercased())
        }
        currentUser = nil
    }
}
#endif
