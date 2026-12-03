import SwiftUI

struct AppRootView: View {
    @EnvironmentObject private var session: AppSessionViewModel

    var body: some View {
        Group {
            switch session.state {
            case .loading:
                AppSplashView()
            case .unauthenticated:
                AuthenticationView()
            case let .profileSetup(user):
                ProfileSetupView(user: user)
            case let .choosingRole(profile):
                FamilySetupView(profile: profile)
            case .parent:
                ParentTabView()
            case .kid:
                KidMainView()
            case let .loadFailed(message):
                SessionLoadFailedView(message: message)
            }
        }
        .id(rootViewIdentity)
        .animation(.easeInOut, value: session.state)
        .overlay {
            if session.isProcessing {
                ZStack {
                    Color.black.opacity(0.2)
                        .ignoresSafeArea()
                    ProgressView("Processing...")
                        .progressViewStyle(.circular)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(.thinMaterial)
                        )
                }
            }
        }
        .overlay {
            // Shown as an overlay rather than a sheet so it can't collide with other
            // presentations (onboarding, settings). See NotificationPrimerView.
            if session.shouldShowNotificationPrimer {
                ZStack {
                    Color.black.opacity(0.3)
                        .ignoresSafeArea()
                    NotificationPrimerView(
                        role: session.profile?.role,
                        onTurnOn: session.acceptNotificationPrimer,
                        onNotNow: session.declineNotificationPrimer
                    )
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut, value: session.shouldShowNotificationPrimer)
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { session.shouldPresentGlobalErrorAlert }, set: { _ in session.errorMessage = nil })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(session.errorMessage ?? "Unknown error")
        }
    }

    private var rootViewIdentity: String {
        switch session.state {
        case .loading:
            return "loading"
        case .unauthenticated:
            return "unauthenticated"
        case .profileSetup:
            return "profileSetup"
        case .choosingRole:
            return "choosingRole"
        case .parent:
            return "parent"
        case .kid:
            return "kid"
        case .loadFailed:
            return "loadFailed"
        }
    }
}

/// Shown when the signed-in user's family could not be loaded (for example, offline).
/// Nothing on the server is changed; the user can retry or sign out.
struct SessionLoadFailedView: View {
    @EnvironmentObject private var session: AppSessionViewModel
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't Load Your Family", systemImage: "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again") { session.retryLoadSession() }
                .buttonStyle(.borderedProminent)
            Button("Sign Out", role: .destructive) { session.signOut() }
        }
    }
}

#if DEBUG
#Preview("App Root - Unauthenticated") {
    let familyVM = FamilyViewModel()
    let choresVM = ChoresViewModel()
    let rewardsVM = RewardsViewModel()
    let session = AppSessionViewModel(
        authService: MockAuthService(),
        firestoreService: MockFirestoreService.shared,
        storageService: MockStorageService(),
        familyViewModel: familyVM,
        choresViewModel: choresVM,
        rewardsViewModel: rewardsVM
    )
    return AuthenticationView()
        .environmentObject(session)
        .environmentObject(familyVM)
        .environmentObject(choresVM)
        .environmentObject(rewardsVM)
}
#endif
