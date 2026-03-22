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
        .alert(isPresented: Binding(get: { session.shouldPresentGlobalErrorAlert }, set: { _ in session.errorMessage = nil })) {
            Alert(
                title: Text("Authentication Error"),
                message: Text(session.errorMessage ?? "Unknown error"),
                dismissButton: .default(Text("OK"))
            )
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
