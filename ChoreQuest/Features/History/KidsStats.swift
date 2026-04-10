import SwiftUI

struct KidsStats: View {
    @EnvironmentObject private var session: AppSessionViewModel
    @EnvironmentObject private var familyVM: FamilyViewModel
    @EnvironmentObject private var rewardsVM: RewardsViewModel
    @Environment(\.openURL) private var openURL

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
                        .foregroundStyle(Color(red: 1, green: 0.7529411765, blue: 0)) //#FFC000
                    }
                    .accessibilityLabel("Stars \(currentKidStars)")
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

    private var currentKidStars: Int {
        guard let kidId = session.profile?.id else { return 0 }
        return familyVM.kids.first(where: { $0.id == kidId })?.stars ?? 0
    }

    private var sortedLeaderboardItems: [LeaderboardItem] {
        let items: [LeaderboardItem] = familyVM.kids.map { kid in
            return LeaderboardItem(name: kid.name, current: kid.stars, lifetime: kid.lifetimeStars, color: kid.color)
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
                                        Label("\(item.current)", systemImage: "star.fill").foregroundStyle(.black)
                                        Text("•").foregroundStyle(.secondary)
                                        Text("Lifetime: \(item.lifetime)").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }
                            .appRowBackground(color: item.color.opacity(0.18))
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
            let kidId = session.profile?.id ?? ""
            let rewards = history.filter {
                $0.type == .rewardRedeemed &&
                $0.kidId == kidId &&
                $0.result != .rejected
            }
            VStack(alignment: .leading, spacing: AppSpacing.section) {
                if rewards.isEmpty {
                    ContentUnavailableView("No Rewards Redeemed Yet", systemImage: "gift")
                        .frame(maxWidth: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: AppSpacing.section) {
                            ForEach(rewards) { entry in
                                rewardHistoryRow(for: entry)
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

    @ViewBuilder
    private func rewardHistoryRow(for entry: HistoryEntry) -> some View {
        let giftCardItem = matchingGiftCard(for: entry)
        HStack(alignment: .top, spacing: 12) {
            rewardArtwork(for: entry, giftCardItem: giftCardItem)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    Text(entry.title)
                        .font(.headline)
                    Spacer()
                    rewardAmountBadge(for: entry.amount)
                }

                Label(entry.timestamp.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let giftCardItem {
                    Label(giftCardItem.formattedValue, systemImage: "dollarsign")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)

                    if let claimLink = giftCardItem.claimLink {
                        Button {
                            openURL(claimLink)
                        } label: {
                            Label("Claim", systemImage: "link")
                                .font(.caption)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .padding(8)
        .appRowBackground()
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

    @ViewBuilder
    private func rewardArtwork(for entry: HistoryEntry, giftCardItem: GiftCardVaultItem?) -> some View {
        if let url = rewardImageURL(for: entry, giftCardItem: giftCardItem) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    fallbackRewardArtwork(for: entry)
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else {
            fallbackRewardArtwork(for: entry)
        }
    }

    private func fallbackRewardArtwork(for entry: HistoryEntry) -> some View {
        Circle()
            .fill(Color.accentColor.opacity(0.18))
            .frame(width: 48, height: 48)
            .overlay(
                Text(resolvedRewardIcon(for: entry))
                    .font(.title3)
            )
    }

    private func matchingGiftCard(for entry: HistoryEntry) -> GiftCardVaultItem? {
        if let submissionId = entry.submissionId,
           let match = session.giftCardVaultItems.first(where: { $0.submissionId == submissionId }) {
            return match
        }
        if let rewardId = entry.rewardId,
           let match = session.giftCardVaultItems.first(where: { $0.rewardId == rewardId }) {
            return match
        }
        return session.giftCardVaultItems.first(where: { $0.rewardName == entry.title })
    }

    private func rewardImageURL(for entry: HistoryEntry, giftCardItem: GiftCardVaultItem?) -> URL? {
        if let imageURL = giftCardItem?.brandImageURL,
           let url = URL(string: imageURL) {
            return url
        }
        if let rewardId = entry.rewardId,
           let reward = rewardsVM.rewards.first(where: { $0.id == rewardId }),
           let imageURL = reward.giftCardBrandImageURL,
           let url = URL(string: imageURL) {
            return url
        }
        if let reward = rewardsVM.rewards.first(where: { $0.name == entry.title }),
           let imageURL = reward.giftCardBrandImageURL,
           let url = URL(string: imageURL) {
            return url
        }
        return nil
    }

    private func resolvedRewardIcon(for entry: HistoryEntry) -> String {
        if let icon = sanitizedIcon(entry.icon) {
            return icon
        }
        if let rewardId = entry.rewardId,
           let reward = rewardsVM.rewards.first(where: { $0.id == rewardId }),
           let icon = sanitizedIcon(reward.icon) {
            return icon
        }
        if let reward = rewardsVM.rewards.first(where: { $0.name == entry.title }),
           let icon = sanitizedIcon(reward.icon) {
            return icon
        }
        return "🎁"
    }

    private func sanitizedIcon(_ icon: String?) -> String? {
        guard let icon = icon?.trimmingCharacters(in: .whitespacesAndNewlines), !icon.isEmpty else {
            return nil
        }
        return icon
    }

    @ViewBuilder
    private func rewardAmountBadge(for amount: Int) -> some View {
        let isPositive = amount >= 0
        Label(isPositive ? "+\(amount)" : "\(amount)", systemImage: "star.circle")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill((isPositive ? Color.green : Color.red).opacity(0.25)))
    }

}

#if DEBUG
#Preview("Kids Stats") {
    let familyVM = FamilyViewModel(kids: [
        Kid(name: "Alex", stars: 20),
        Kid(name: "Bella", stars: 15),
        Kid(name: "Charlie", stars: 10)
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
        .environmentObject(rewardsVM)
}
#endif
