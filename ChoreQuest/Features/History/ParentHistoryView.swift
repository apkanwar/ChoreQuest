import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

#if canImport(AppKit)
import AppKit
#endif

#if canImport(UIKit)
private let secondaryBG: Color = Color(UIColor.secondarySystemBackground)
private let systemBG: Color = Color(UIColor.systemBackground)
#elseif canImport(AppKit)
private let secondaryBG: Color = Color(NSColor.windowBackgroundColor)
private let systemBG: Color = Color(NSColor.windowBackgroundColor)
#else
private let secondaryBG: Color = Color.secondary.opacity(0.15)
private let systemBG: Color = Color.clear
#endif

struct ParentHistoryView: View {
    @EnvironmentObject private var session: AppSessionViewModel
    @EnvironmentObject private var familyVM: FamilyViewModel
    @EnvironmentObject private var choresVM: ChoresViewModel
    @EnvironmentObject private var rewardsVM: RewardsViewModel

    @State private var entries: [HistoryEntry] = []
    @State private var selectedType: HistoryType? = nil
    @State private var selectedKidId: String = "all"
    @State private var isLoading = false
    @State private var selectedPage: Int = 0

    @State private var submissions: [Submission] = []

    @State private var selectedPhotoURL: URL?
    @State private var isShowingPhoto = false
    @State private var entryPendingReversal: HistoryEntry?
    @State private var showReversalAlert = false
    @State private var showToast = false
    @State private var toastMessage = ""
    @State private var isPresentingSettings = false
    @State private var submissionPendingGiftCardApproval: Submission?

    private let isPreview: Bool
    private let allKidsOption = "all"

    init(
        previewEntries: [HistoryEntry] = [],
        previewSubmissions: [Submission] = [],
        selectedPage: Int = 0,
        enablePreviewMode: Bool = false
    ) {
        self.isPreview = enablePreviewMode
        _entries = State(initialValue: previewEntries)
        _submissions = State(initialValue: previewSubmissions)
        _selectedPage = State(initialValue: selectedPage)
    }

    var body: some View {
        NavigationStack {
            AppScreen(headerTopOffset: 32, allowsScroll: false) {
                VStack(spacing: AppSpacing.section) {
                    modePicker
                    TabView(selection: $selectedPage) {
                        submissionsSection.tag(0)
                        historySection.tag(1)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
            }
            .overlay {
                if isLoading {
                    ProgressView("Loading...")
                        .padding()
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .alert(
                "Error",
                isPresented: errorBinding
            ) {
                Button("OK", role: .cancel) { session.errorMessage = nil }
            } message: {
                Text(session.errorMessage ?? "Unknown error")
            }
            .sheet(isPresented: $isShowingPhoto) {
                NavigationStack {
                    VStack {
                        if let url = selectedPhotoURL {
                            AsyncImage(url: url) { image in
                                image.resizable().scaledToFit()
                            } placeholder: {
                                ProgressView()
                            }
                            .padding()
                        }
                    }
                    .navigationTitle("Submission Photo")
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) {
                            Button("Close") { isShowingPhoto = false }
                        }
                    }
                }
            }
            .sheet(isPresented: $isPresentingSettings) {
                SettingsView()
            }
            .sheet(item: $submissionPendingGiftCardApproval) { submission in
                if submission.giftCardConfig?.isProviderBacked == true {
                    GiftCardApprovalSheet(submission: submission) {
                        let success = await session.approveSubmission(submission)
                        if success {
                            await reloadAll()
                        }
                        return success
                    }
                } else {
                    GiftCardFulfillmentSheet(submission: submission) { fulfillment in
                        let success = await session.approveSubmission(submission, giftCardFulfillment: fulfillment)
                        if success {
                            await reloadAll()
                        }
                        return success
                    }
                }
            }
            .alert("Reverse entry?", isPresented: $showReversalAlert) {
                Button("No", role: .cancel) { entryPendingReversal = nil }
                Button("Yes") {
                    guard let entry = entryPendingReversal else { return }
                    let delta = -entry.amount
                    Task {
                        let success = await session.reverseHistoryEntry(entry)
                        if success {
                            await reloadAll()
                            await MainActor.run {
                                toastMessage = reversalToastMessage(for: kidName(for: entry.kidId), delta: delta)
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { showToast = true }
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                                withAnimation(.easeInOut(duration: 0.25)) { showToast = false }
                            }
                        }
                    }
                    entryPendingReversal = nil
                }
            } message: {
                Text("Are you sure you want to reverse this history entry?")
            }
            .task { if !isPreview { await reloadAll() } }
            .refreshable {
                #if canImport(UIKit)
                await MainActor.run {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                #endif
                if !isPreview { await reloadAll() }
                #if canImport(UIKit)
                await MainActor.run {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
                #endif
            }
            .onReceive(choresVM.$chores) { _ in
                refreshEntryIcons()
            }
            .onReceive(rewardsVM.$rewards) { _ in
                refreshEntryIcons()
            }
            .overlay(alignment: .top) {
                if showToast {
                    toastView
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .padding()
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { isPresentingSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
        }
    }
}

private extension ParentHistoryView {
    var modePicker: some View {
        Picker("Mode", selection: $selectedPage) {
            Text("Submissions").tag(0)
            Text("History").tag(1)
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    var submissionsSection: some View {
        if submissions.isEmpty {
            ContentUnavailableView("No submissions", systemImage: "photo")
                .frame(maxWidth: .infinity)
                .appCardStyle()
        } else {
            ScrollView {
                LazyVStack(spacing: AppSpacing.section) {
                    ForEach(submissions) { sub in
                        SubmissionRowView(
                            sub: sub,
                            kidName: kidName(for: sub.kidUid),
                            reviewerName: reviewerName(for: sub.reviewerUid),
                            rewardImageURL: rewardImageURL(for: sub),
                            rewardIcon: resolvedRewardIcon(for: sub),
                            onApprove: { approve(sub) },
                            onReject: { reject(sub) },
                            onTapPhoto: {
                                if let urlString = sub.photoURL, let url = URL(string: urlString) {
                                    selectedPhotoURL = url
                                    isShowingPhoto = true
                                }
                            }
                        )
                    }
                }
            }
            .scrollIndicators(.hidden)
            .appCardStyle()
        }
    }

    @ViewBuilder
    var historySection: some View {
        VStack(spacing: AppSpacing.section) {
            filters
            if filteredEntries.isEmpty {
                ContentUnavailableView(
                    "No history",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Try adjusting filters.")
                )
                .frame(maxWidth: .infinity)
                .appCardStyle()
            } else {
                ScrollView {
                    LazyVStack(spacing: AppSpacing.section) {
                        ForEach(filteredEntries) { entry in
                            HistoryEntryRowView(
                                entry: entry,
                                kidName: kidName(for: entry.kidId),
                                decidedByName: reviewerName(for: entry.decidedByUid),
                                entryImageURL: rewardImageURL(for: entry),
                                giftCardValueText: rewardGiftCardValue(for: entry),
                                onTapPhoto: {
                                    if let urlString = entry.photoURL, let url = URL(string: urlString) {
                                        selectedPhotoURL = url
                                        isShowingPhoto = true
                                    }
                                },
                                onReversePenalty: canReverse(entry) ? {
                                    entryPendingReversal = entry
                                    showReversalAlert = true
                                } : nil
                            )
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .appCardStyle()
            }
        }
    }

    var filters: some View {
        HStack(spacing: 12) {
            Picker("Type", selection: $selectedType) {
                Text("Type").tag(HistoryType?.none)
                Text("Chores").tag(Optional(HistoryType.choreCompleted))
                Text("Penalties").tag(Optional(HistoryType.choreMissed))
                Text("Rewards").tag(Optional(HistoryType.rewardRedeemed))
            }
            .pickerStyle(.menu)
            .layoutPriority(1)

            Spacer(minLength: 12)

            let sortedKidIds = Array(Set(familyVM.kids.map { $0.id }.filter { !$0.isEmpty } + entries.map { $0.kidId }.filter { !$0.isEmpty })).sorted()
            let kidOptions: [String] = [allKidsOption] + sortedKidIds
            Picker("Kid", selection: $selectedKidId) {
                ForEach(kidOptions, id: \.self) { kidId in
                    Text(kidId == allKidsOption ? "Child" : kidName(for: kidId)).tag(kidId)
                }
            }
            .pickerStyle(.menu)
        }
    }

    var filteredEntries: [HistoryEntry] {
        entries.filter { entry in
            let matchesType = selectedType.map { $0 == entry.type } ?? true
            let matchesKid = selectedKidId == allKidsOption || entry.kidId == selectedKidId
            return matchesType && matchesKid
        }
    }

    func applyIconResolution(to rawEntries: [HistoryEntry]) -> [HistoryEntry] {
        rawEntries.map { entry in
            var mutable = entry
            mutable.icon = resolvedIcon(for: entry)
            return mutable
        }
    }

    func refreshEntryIcons() {
        entries = applyIconResolution(to: entries)
    }

    func resolvedIcon(for entry: HistoryEntry) -> String? {
        if let icon = sanitizedIcon(entry.icon) {
            return icon
        }

        switch entry.type {
        case .choreCompleted, .choreMissed:
            if let choreId = entry.choreId,
               let match = choresVM.chores.first(where: { $0.id == choreId }) {
                return sanitizedIcon(match.icon)
            }
            if let match = choresVM.chores.first(where: { $0.name == entry.title }) {
                return sanitizedIcon(match.icon)
            }
        case .rewardRedeemed:
            if let rewardId = entry.rewardId,
               let match = rewardsVM.rewards.first(where: { $0.id == rewardId }) {
                return sanitizedIcon(match.icon)
            }
            if let match = rewardsVM.rewards.first(where: { $0.name == entry.title }) {
                return sanitizedIcon(match.icon)
            }
        case .penaltyReversed:
            return nil
        }
        return nil
    }

    func rewardImageURL(for entry: HistoryEntry) -> URL? {
        if let item = matchingGiftCard(for: entry),
           let imageURL = item.brandImageURL,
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

    func rewardGiftCardValue(for entry: HistoryEntry) -> String? {
        if let item = matchingGiftCard(for: entry) {
            return item.formattedValue
        }
        if let rewardId = entry.rewardId,
           let reward = rewardsVM.rewards.first(where: { $0.id == rewardId }) {
            return reward.formattedGiftCardValue
        }
        if let reward = rewardsVM.rewards.first(where: { $0.name == entry.title }) {
            return reward.formattedGiftCardValue
        }
        return nil
    }

    func matchingGiftCard(for entry: HistoryEntry) -> GiftCardVaultItem? {
        if let submissionId = entry.submissionId,
           let item = session.giftCardVaultItems.first(where: { $0.submissionId == submissionId }) {
            return item
        }
        if let rewardId = entry.rewardId,
           let item = session.giftCardVaultItems.first(where: { $0.rewardId == rewardId }) {
            return item
        }
        return session.giftCardVaultItems.first(where: { $0.rewardName == entry.title })
    }

    func sanitizedIcon(_ icon: String?) -> String? {
        guard let icon = icon?.trimmingCharacters(in: .whitespacesAndNewlines), !icon.isEmpty else {
            return nil
        }
        return icon
    }

    func rewardIcon(for submission: Submission) -> String? {
        if let rewardId = submission.rewardId,
           let reward = rewardsVM.rewards.first(where: { $0.id == rewardId }) {
            return sanitizedIcon(reward.icon)
        }
        if let rewardName = submission.rewardName,
           let reward = rewardsVM.rewards.first(where: { $0.name == rewardName }) {
            return sanitizedIcon(reward.icon)
        }
        return nil
    }

    func resolvedRewardIcon(for submission: Submission) -> String {
        return rewardIcon(for: submission) ?? "🎁"
    }

    func rewardImageURL(for submission: Submission) -> URL? {
        if let imageURL = submission.giftCardConfig?.brandImageURL,
           let url = URL(string: imageURL) {
            return url
        }
        if let rewardId = submission.rewardId,
           let reward = rewardsVM.rewards.first(where: { $0.id == rewardId }),
           let imageURL = reward.giftCardBrandImageURL,
           let url = URL(string: imageURL) {
            return url
        }
        if let rewardName = submission.rewardName,
           let reward = rewardsVM.rewards.first(where: { $0.name == rewardName }),
           let imageURL = reward.giftCardBrandImageURL,
           let url = URL(string: imageURL) {
            return url
        }
        return nil
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { session.errorMessage != nil },
            set: { if !$0 { session.errorMessage = nil } }
        )
    }

    func canReverse(_ entry: HistoryEntry) -> Bool {
        guard session.profile?.role == .parent else { return false }
        guard !entry.isReversed else { return false }
        if entry.type == .rewardRedeemed, rewardImageURL(for: entry) != nil {
            return false
        }
        switch entry.type {
        case .choreCompleted, .rewardRedeemed:
            if let result = entry.result {
                return result != .pending
            }
            return true
        case .choreMissed:
            return true
        case .penaltyReversed:
            return false
        }
    }

    func reversalToastMessage(for kidName: String, delta: Int) -> String {
        if delta > 0 {
            return "Gave back \(delta) stars to \(kidName)"
        } else if delta < 0 {
            return "Removed \(abs(delta)) stars from \(kidName)"
        } else {
            return "Reversed entry for \(kidName)"
        }
    }

    func reloadAll() async {
        await MainActor.run { isLoading = true }
        async let historyTask = session.fetchHistory()
        async let submissionsTask = fetchSubmissions()
        let (history, subs) = await (historyTask, submissionsTask)
        await MainActor.run {
            entries = applyIconResolution(to: history)
            submissions = subs
            isLoading = false
        }
    }

    func fetchSubmissions() async -> [Submission] {
        await session.fetchSubmissions()
    }

    func approve(_ sub: Submission) {
        if sub.isGiftCardReward {
            submissionPendingGiftCardApproval = sub
            return
        }
        Task {
            let success = await session.approveSubmission(sub)
            if success {
                await reloadAll()
            }
        }
    }

    func reject(_ sub: Submission) {
        Task {
            await session.rejectSubmission(sub)
            await reloadAll()
        }
    }

    var toastView: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(toastMessage)
                .font(.headline)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.thinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(radius: 4)
    }

    func kidName(for kidId: String) -> String {
        familyVM.kids.first(where: { $0.id == kidId })?.name ?? "Kid"
    }

    func reviewerName(for reviewerUid: String?) -> String? {
        guard let reviewerUid else { return nil }
        return familyVM.parents.first(where: { $0.id == reviewerUid })?.name
    }
}

private struct SubmissionRowView: View {
    let sub: Submission
    let kidName: String
    let reviewerName: String?
    let rewardImageURL: URL?
    let rewardIcon: String
    let onApprove: () -> Void
    let onReject: () -> Void
    let onTapPhoto: () -> Void
    
    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MMM dd, yyyy, h:mm a"
        return df
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                submissionMedia
                
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(sub.displayTitle)
                            .font(.headline)
                        Spacer()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Label(kidName, systemImage: "person")
                        Label(Self.dateFormatter.string(from: sub.createdAt), systemImage: "calendar")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    
                    HStack(spacing: 8) {
                        submissionTypeLabel
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(secondaryBG, in: Capsule())
                        if let delta = sub.pointsDeltaOnApproval {
                            Label(delta >= 0 ? "+\(delta)" : "\(delta)", systemImage: "star.circle")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Capsule().fill((delta >= 0 ? Color.green : Color.red).opacity(0.25)))
                        }
                    }
                    if let breakdown = sub.choreRewardBreakdownText {
                        Text(breakdown)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let reviewer = reviewerName, let reviewedAt = sub.reviewedAt {
                        Text("Reviewed by \(reviewer) • \(Self.dateFormatter.string(from: reviewedAt))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let note = sub.decisionNote, !note.isEmpty {
                        Text("Note: \(note)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if sub.status == .pending {
                HStack {
                    Button(role: .destructive, action: onReject) {
                        Label("Reject", systemImage: "xmark.circle")
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button(action: onApprove) {
                        Label("Approve", systemImage: "checkmark.circle")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(8)
        .appRowBackground(color: systemBG)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(statusColor, lineWidth: 1.5)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard sub.hasPhoto else { return }
            onTapPhoto()
        }
    }

    @ViewBuilder
    private var submissionMedia: some View {
        if let urlString = sub.photoURL, let url = URL(string: urlString) {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ProgressView()
            }
            .frame(width: 64, height: 64)
            .clipped()
            .cornerRadius(8)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(secondaryBG)
                if sub.type == .chore {
                    Image(systemName: "photo")
                        .foregroundStyle(Color.secondary)
                } else if let rewardImageURL {
                    AsyncImage(url: rewardImageURL) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFill()
                        default:
                            Text(rewardIcon)
                                .font(.title2)
                                .foregroundStyle(Color.secondary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Text(rewardIcon)
                        .font(.title2)
                        .foregroundStyle(Color.secondary)
                }
            }
            .frame(width: 64, height: 64)
        }
    }

    @ViewBuilder
    private var submissionTypeLabel: some View {
        if sub.type == .chore {
            Label(sub.type.displayName, systemImage: "checkmark.seal")
        } else {
            Text(sub.type.displayName)
        }
    }

    private var statusColor: Color {
        switch sub.status {
        case .pending: return .yellow
        case .approved: return .green
        case .rejected: return .red
        }
    }
}

private struct HistoryEntryRowView: View {
    let entry: HistoryEntry
    let kidName: String
    let decidedByName: String?
    let entryImageURL: URL?
    let giftCardValueText: String?
    let onTapPhoto: () -> Void
    var onReversePenalty: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                artwork
                Text(entry.title)
                    .font(.headline)
                Spacer()
                amountBadge
            }
            VStack( alignment: .leading, spacing: 4) {
                Label(kidName, systemImage: "person")
                Label(formattedDate(entry.timestamp), systemImage: "calendar")
                if let giftCardValueText {
                    Label(giftCardValueText, systemImage: "dollarsign").padding(.leading, 4)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            if let result = entry.result {
                Text(resultText(result))
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(resultColor(result).opacity(0.18))
                    .foregroundStyle(resultColor(result))
                    .clipShape(Capsule())
            }
            if entry.isReversed {
                Text("Reversed")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.blue.opacity(0.18))
                    .foregroundStyle(Color.blue)
                    .clipShape(Capsule())
            }
            if let onReversePenalty, !entry.isReversed {
                HStack {
                    Button(action: onReversePenalty) {
                        Label("Give Back", systemImage: "arrow.uturn.left")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(8)
        .appRowBackground(color: systemBG)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1.5)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard entry.photoURL != nil else { return }
            onTapPhoto()
        }
    }

    private func resultColor(_ result: SubmissionStatus) -> Color {
        switch result {
        case .pending: return .yellow
        case .approved: return .green
        case .rejected: return .red
        }
    }
    
    private func resultText(_ result: SubmissionStatus) -> String {
        switch result {
        case .approved:
            return "Approved by \(decidedByName ?? "Parent")"
        case .rejected:
            return "Rejected by \(decidedByName ?? "Parent")"
        case .pending:
            return "Pending"
        }
    }

    private var entryIcon: String {
        if let icon = entry.icon?.trimmingCharacters(in: .whitespacesAndNewlines), !icon.isEmpty {
            return icon
        }
        switch entry.type {
        case .choreCompleted: return "✅"
        case .choreMissed: return "⚠️"
        case .rewardRedeemed: return "🎁"
        case .penaltyReversed: return "↩️"
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let entryImageURL {
            AsyncImage(url: entryImageURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    fallbackArtwork
                }
            }
            .frame(width: 32, height: 32)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            fallbackArtwork
        }
    }

    private var fallbackArtwork: some View {
        Circle()
            .fill(Color.accentColor.opacity(0.18))
            .frame(width: 32, height: 32)
            .overlay(
                Text(entryIcon)
                    .font(.body)
            )
    }

    private var amountBadge: some View {
        let isPositive = entry.amount >= 0
        return Label(isPositive ? "+\(entry.amount)" : "\(entry.amount)", systemImage: "star.circle")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill((isPositive ? Color.green : Color.red).opacity(0.25)))
    }
    
    private var borderColor: Color {
        if let result = entry.result {
            return resultColor(result)
        } else {
            return entry.amount >= 0 ? .green : .red
        }
    }

    private func formattedDate(_ date: Date) -> String {
        return HistoryEntryRowView.dateFormatter.string(from: date)
    }

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MMM dd, yyyy, h:mm a"
        return df
    }()
}
