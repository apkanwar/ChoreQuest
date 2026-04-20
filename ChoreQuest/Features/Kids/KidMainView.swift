import SwiftUI

struct KidMainView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var session: AppSessionViewModel

    var body: some View {
        TabView {
            NavigationStack {
                KidChoresView()
            }
            .tabItem {
                Label("Chores", systemImage: "checklist")
            }

            NavigationStack {
                KidRewardsScreen()
            }
            .tabItem {
                Label("Rewards", systemImage: "gift")
            }

            NavigationStack {
                KidsStats()
            }
            .tabItem {
                Label("Stats", systemImage: "trophy")
            }
        }
        .onChange(of: scenePhase) { oldPhase, newPhase in
            guard newPhase == .active else { return }
            Task {
                await session.refreshKidLoginStreakIfNeeded()
                await session.refreshFamilyFromServer(preserveCurrentStateOnFailure: true)
            }
        }
    }
}

#if DEBUG
#Preview("Kid Main View") {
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
    return KidMainView()
        .environmentObject(session)
        .environmentObject(familyVM)
        .environmentObject(choresVM)
        .environmentObject(rewardsVM)
}
#endif
