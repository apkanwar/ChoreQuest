import SwiftUI

struct KidsStats: View {
    @EnvironmentObject private var session: AppSessionViewModel
    @EnvironmentObject private var familyVM: FamilyViewModel

    enum LeaderboardFilter: String, CaseIterable, Identifiable {
        case current
        case lifetime
        var id: String { rawValue }
        var title: String { self == .current ? "Current" : "Lifetime" }
    }

    @State private var selectedPage: Int = 0
    @State private var leaderboardFilter: LeaderboardFilter = .current
    @State private var history: [HistoryEntry] = []
    @State private var isLoading = false
    @State private var isPresentingNotifications = false
    @State private var isPresentingSettings = false

    var body: some View {
        NavigationStack {
            AppScreen(headerTopOffset: 32, allowsScroll: false) {
                VStack(spacing: AppSpacing.section) {
                    Picker("Mode", selection: $selectedPage) {
                        Text("Leaderboard").tag(0)
                        Text("Rewards History").tag(1)
                    }
                    .pickerStyle(.segmented)

                    TabView(selection: $selectedPage) {
                        leaderboardSection.tag(0)
                        rewardsHistorySection.tag(1)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
            }
            .task { await loadHistoryIfNeeded() }
            .refreshable {
                await session.refreshFamilyFromServer()
                await loadHistoryIfNeeded(force: true)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        // TODO: Show stars wallet
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "star.circle.fill")
                                .imageScale(.large)
                            Text("\(currentKidStars)")
                                .monospacedDigit()
                        }
                        .foregroundStyle(Color.yellow)
                    }
                    .accessibilityLabel("Stars \(currentKidStars)")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { isPresentingNotifications = true } label: {
                        Image(systemName: "bell")
                            .imageScale(.large)
                    }
                    .accessibilityLabel("Notifications")

                    Button { isPresentingSettings = true } label: {
                        Image(systemName: "gearshape")
                            .imageScale(.large)
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .sheet(isPresented: $isPresentingNotifications) {
                NotificationsView()
            }
            .sheet(isPresented: $isPresentingSettings) {
                SettingsView()
            }
        }
    }

    private var currentKidStars: Int {
        guard let displayName = session.profile?.displayName else { return 0 }
        return familyVM.kids.first(where: { $0.name == displayName })?.coins ?? 0
    }

    private var sortedLeaderboardItems: [LeaderboardItem] {
        let items: [LeaderboardItem] = familyVM.kids.map { kid in
            let lifetime = lifetimeStars(for: kid.name)
            return LeaderboardItem(name: kid.name, current: kid.coins, lifetime: lifetime, color: .accentColor)
        }
        switch leaderboardFilter {
        case .current:
            return items.sorted { $0.current > $1.current }
        case .lifetime:
            return items.sorted { $0.lifetime > $1.lifetime }
        }
    }

    @ViewBuilder
    private var leaderboardSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.section) {
            HStack {
                Spacer()
                Picker("Filter", selection: $leaderboardFilter) {
                    ForEach(LeaderboardFilter.allCases) { f in
                        Text(f.title).tag(f)
                    }
                }
                .pickerStyle(.menu)
            }
            if sortedLeaderboardItems.isEmpty {
                ContentUnavailableView("No Kids Yet", systemImage: "trophy")
                    .frame(maxWidth: .infinity)
                    .appCardStyle()
            } else {
                ScrollView {
                    LazyVStack(spacing: AppSpacing.section) {
                        ForEach(sortedLeaderboardItems) { item in
                            HStack(spacing: 12) {
                                Circle()
                                    .fill(item.color.opacity(0.3))
                                    .frame(width: 36, height: 36)
                                    .overlay(Text(String(item.name.prefix(1))).bold())
                                VStack(alignment: .leading) {
                                    Text(item.name).font(.headline)
                                    HStack(spacing: 8) {
                                        Label("\(item.current)", systemImage: "star.fill").foregroundStyle(.yellow)
                                        Text("•").foregroundStyle(.secondary)
                                        Text("Lifetime: \(item.lifetime)").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }
                            .appRowBackground()
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .appCardStyle()
            }
        }
    }

    @ViewBuilder
    private var rewardsHistorySection: some View {
        if session.profile?.role == .kid {
            let kidName = session.profile?.displayName ?? ""
            let rewards = history.filter { $0.type == .rewardRedeemed && $0.kidName == kidName }
            VStack(alignment: .leading, spacing: AppSpacing.section) {
                if rewards.isEmpty {
                    ContentUnavailableView("No Rewards Redeemed Yet", systemImage: "gift")
                        .frame(maxWidth: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: AppSpacing.section) {
                            ForEach(rewards) { entry in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("🎁")
                                        Text(entry.title).font(.headline)
                                        Spacer()
                                        Text("-\(abs(entry.amount))")
                                            .font(.footnote)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(Capsule().fill(Color.red.opacity(0.25)))
                                    }
                                    Label(entry.timestamp.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(8)
                                .appRowBackground()
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }
            .appCardStyle()
        } else {
            VStack {
                Text("Rewards history is only available for kid profiles.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .appCardStyle()
        }
    }

    private func loadHistoryIfNeeded(force: Bool = false) async {
        if isLoading && !force { return }
        await MainActor.run { isLoading = true }
        let entries = await session.fetchHistory()
        await MainActor.run {
            self.history = entries
            self.isLoading = false
        }
    }

    private func lifetimeStars(for kidName: String) -> Int {
        // Lifetime should sum only positive earnings (e.g., choreCompleted, penaltyReversed if positive) and ignore redemptions or negative entries.
        history.filter { $0.kidName == kidName && $0.amount > 0 }.map { $0.amount }.reduce(0, +)
    }
}

#if DEBUG
#Preview("Kids Stats") {
    let familyVM = FamilyViewModel(kids: [
        Kid(name: "Alex", coins: 20),
        Kid(name: "Bella", coins: 15),
        Kid(name: "Charlie", coins: 10)
    ])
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
    return KidsStats()
        .environmentObject(session)
        .environmentObject(familyVM)
}
#endif
