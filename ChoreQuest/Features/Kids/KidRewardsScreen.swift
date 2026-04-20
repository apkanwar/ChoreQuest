import SwiftUI

struct KidRewardsScreen: View {
    @State private var isPresentingSettings = false

    var body: some View {
        AppScreen {
            KidRewardsView()
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                KidProfileToolbarButton()
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { isPresentingSettings = true } label: {
                    Image(systemName: "gearshape")
                        .imageScale(.large)
                }
                .accessibilityLabel("Settings")
            }
        }
        .sheet(isPresented: $isPresentingSettings) {
            SettingsView()
        }
    }
}

#if DEBUG
#Preview("Kid Rewards Screen") {
    NavigationStack {
        KidRewardsScreen()
            .environmentObject(AppSessionViewModel.previewKidSession())
            .environmentObject(RewardsViewModel(rewards: Reward.previewList))
            .environmentObject(FamilyViewModel(kids: [Kid(id: "kid-preview", name: "Kenny Kid", stars: 60)]))
    }
}
#endif
