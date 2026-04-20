import SwiftUI

enum KidProfileCardSize {
    case single
    case double
}

struct KidProfileCardModel: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    let stat: String
    let backgroundColor: Color
    let size: KidProfileCardSize
}

struct KidProfileStatsSnapshot {
    static let noGiftCardsText = "None"

    let loginStreak: Int
    let favoriteGiftCardName: String
    let completedChoresCount: Int

    init(
        loginStreak: Int = 0,
        favoriteGiftCardName: String = Self.noGiftCardsText,
        completedChoresCount: Int = 0
    ) {
        self.loginStreak = loginStreak
        self.favoriteGiftCardName = favoriteGiftCardName
        self.completedChoresCount = completedChoresCount
    }

    static func make(
        profile: UserProfile?,
        history: [HistoryEntry],
        giftCardVaultItems: [GiftCardVaultItem],
        kidId: String? = nil
    ) -> KidProfileStatsSnapshot {
        let resolvedKidId = kidId ?? profile?.id
        let filteredHistory = history.filter { entry in
            guard let resolvedKidId else { return false }
            return entry.kidId == resolvedKidId
        }
        let filteredGiftCards = giftCardVaultItems.filter { item in
            guard let resolvedKidId else { return false }
            return item.kidId == resolvedKidId
        }

        return KidProfileStatsSnapshot(
            loginStreak: max(0, profile?.loginStreak ?? 0),
            favoriteGiftCardName: favoriteGiftCardName(from: filteredGiftCards),
            completedChoresCount: filteredHistory.filter {
                $0.type == .choreCompleted && $0.result == .approved
            }.count
        )
    }

    var streakCard: KidProfileCardModel {
        KidProfileCardModel(
            id: "days-logged-on",
            title: "Daily Login Streak",
            systemImage: "bolt.fill",
            stat: "\(loginStreak)",
            backgroundColor: Color.orange,
            size: .double
        )
    }

    var favoriteGiftCardCard: KidProfileCardModel {
        KidProfileCardModel(
            id: "favorite-gift-card",
            title: "Favourite Gift Card",
            systemImage: "gift.fill",
            stat: favoriteGiftCardName,
            backgroundColor: Color.mint,
            size: .double
        )
    }

    var completedChoresCard: KidProfileCardModel {
        KidProfileCardModel(
            id: "completed-chores",
            title: "Completed Chores",
            systemImage: "star.fill",
            stat: "\(completedChoresCount)",
            backgroundColor: Color.yellow,
            size: .double
        )
    }

    var medalsCard: KidProfileCardModel {
        KidProfileCardModel(
            id: "medals",
            title: "Medals",
            systemImage: "medal.fill",
            stat: "Coming Soon",
            backgroundColor: Color.blue,
            size: .double
        )
    }

    private static func favoriteGiftCardName(from items: [GiftCardVaultItem]) -> String {
        guard !items.isEmpty else { return noGiftCardsText }

        let grouped = Dictionary(grouping: items) { item in
            favoriteGiftCardKey(for: item)
        }

        let winner = grouped.values.compactMap { groupedItems -> (count: Int, latest: Date, name: String)? in
            guard let latestItem = groupedItems.max(by: { $0.deliveredAt < $1.deliveredAt }) else {
                return nil
            }
            return (
                count: groupedItems.count,
                latest: latestItem.deliveredAt,
                name: favoriteGiftCardDisplayName(for: latestItem)
            )
        }
        .sorted {
            if $0.count == $1.count {
                return $0.latest > $1.latest
            }
            return $0.count > $1.count
        }
        .first

        return winner?.name ?? noGiftCardsText
    }

    private static func favoriteGiftCardKey(for item: GiftCardVaultItem) -> String {
        if let brandCode = item.brandCode?.trimmingCharacters(in: .whitespacesAndNewlines),
           !brandCode.isEmpty {
            return brandCode.uppercased()
        }
        let normalizedBrandName = item.brandName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return normalizedBrandName.isEmpty ? item.rewardName.lowercased() : normalizedBrandName
    }

    private static func favoriteGiftCardDisplayName(for item: GiftCardVaultItem) -> String {
        let trimmedBrandName = item.brandName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedBrandName.isEmpty ? item.rewardName : trimmedBrandName
    }
}

struct KidProfileToolbarButton: View {
    @EnvironmentObject private var session: AppSessionViewModel
    @EnvironmentObject private var familyVM: FamilyViewModel

    @State private var isPresentingProfile = false

    var body: some View {
        Button {
            isPresentingProfile = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "star.circle.fill")
                    .imageScale(.large)
                Text("\(currentKidStars)")
                    .monospacedDigit()
            }
            .foregroundStyle(Color(red: 1, green: 0.7529411765, blue: 0))
        }
        .accessibilityLabel("Stars \(currentKidStars)")
        .accessibilityIdentifier("kid-profile-toolbar-button")
        .sheet(isPresented: $isPresentingProfile) {
            KidProfileSheetView()
        }
    }

    private var currentKidStars: Int {
        guard let kidId = session.profile?.id else { return 0 }
        return familyVM.kids.first(where: { $0.id == kidId })?.stars ?? session.profile?.stars ?? 0
    }
}

struct KidProfileSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: AppSessionViewModel

    @State private var snapshot: KidProfileStatsSnapshot
    @State private var isLoading = false

    private let shouldLoadOnAppear: Bool

    init(
        snapshot: KidProfileStatsSnapshot = KidProfileStatsSnapshot(),
        shouldLoadOnAppear: Bool = true
    ) {
        _snapshot = State(initialValue: snapshot)
        self.shouldLoadOnAppear = shouldLoadOnAppear
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: AppSpacing.section, verticalSpacing: AppSpacing.section) {
                    GridRow {
                        profileCard(for: snapshot.streakCard)
                            .gridCellColumns(2)
                    }
                    GridRow {
                        profileCard(for: snapshot.favoriteGiftCardCard)
                            .gridCellColumns(2)
                    }
                    GridRow {
                        profileCard(for: snapshot.completedChoresCard)
                            .gridCellColumns(2)
                    }
                    GridRow {
                        profileCard(for: snapshot.medalsCard)
                            .gridCellColumns(2)
                    }
                }
                .frame(maxWidth: AppLayout.maxContentWidth)
                .padding(.horizontal, AppSpacing.screenPadding)
                .padding(.top, AppSpacing.section)
                .padding(.bottom, AppSpacing.bottomPadding)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("kid-profile-sheet")
            }
            .background(AppColors.background.ignoresSafeArea())
            .navigationTitle("Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: dismiss.callAsFunction) {
                        ToolbarDismissXmark()
                    }
                    .accessibilityLabel("Close")
                }
            }
            .task {
                guard shouldLoadOnAppear else { return }
                await loadProfile()
            }
            .refreshable {
                await loadProfile(forceRefresh: true)
            }
            .overlay {
                if isLoading {
                    ProgressView()
                        .controlSize(.large)
                        .padding(20)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
        }
    }

    private func loadProfile(forceRefresh: Bool = false) async {
        if isLoading && !forceRefresh { return }
        await MainActor.run {
            isLoading = true
        }

        await session.refreshKidLoginStreakIfNeeded()
        _ = await session.refreshFamilyFromServer(preserveCurrentStateOnFailure: true)
        let history = await session.fetchHistory()
        let refreshedSnapshot = KidProfileStatsSnapshot.make(
            profile: session.profile,
            history: history,
            giftCardVaultItems: session.giftCardVaultItems
        )

        await MainActor.run {
            snapshot = refreshedSnapshot
            isLoading = false
        }
    }

    @ViewBuilder
    private func profileCard(for model: KidProfileCardModel) -> some View {
        switch model.size {
        case .single:
            KidProfileSquareCard(model: model)
        case .double:
            KidProfileWideCard(model: model)
        }
    }
}

#if DEBUG
#Preview("Kid Profile Sheet") {
    KidProfileSheetView(
        snapshot: KidProfileStatsSnapshot(
            loginStreak: 12,
            favoriteGiftCardName: "Tim Hortons",
            completedChoresCount: 47
        ),
        shouldLoadOnAppear: false
    )
    .environmentObject(AppSessionViewModel.previewKidSession())
}
#endif
