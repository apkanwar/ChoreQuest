import SwiftUI

struct ParentSubmissionsReviewView: View {
    @EnvironmentObject private var session: AppSessionViewModel
    @EnvironmentObject private var familyVM: FamilyViewModel
    @EnvironmentObject private var rewardsVM: RewardsViewModel

    @State private var submissions: [Submission] = []
    @State private var isLoading = false
    @State private var submissionPendingGiftCardApproval: Submission?
    
    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MMM dd, yyyy, h:mm a"
        return df
    }()
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(submissions) { sub in
                    Section {
                        HStack(alignment: .top, spacing: 12) {
                            if let urlString = sub.photoURL, let url = URL(string: urlString) {
                                CachedAsyncImage(url: url) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    ProgressView()
                                }
                                .frame(width: 80, height: 80)
                                .clipped()
                                .cornerRadius(10)
                            } else {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color(.secondarySystemBackground))
                                    if sub.type == .chore {
                                        Image(systemName: "photo")
                                            .foregroundStyle(.secondary)
                                    } else if let url = rewardImageURL(for: sub) {
                                        AsyncImage(url: url) { phase in
                                            switch phase {
                                            case .success(let image):
                                                image
                                                    .resizable()
                                                    .scaledToFill()
                                            default:
                                                Text(resolvedRewardIcon(for: sub))
                                                    .font(.title2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    } else {
                                        Text(resolvedRewardIcon(for: sub))
                                            .font(.title2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 80, height: 80)
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(sub.displayTitle).font(.headline)
                                    Spacer()
                                    Text(sub.status.displayName)
                                        .font(.caption)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .foregroundStyle(statusColor(for: sub.status))
                                        .background(statusColor(for: sub.status).opacity(0.2))
                                        .clipShape(Capsule())
                                }
                                Text("\(kidName(for: sub.kidUid)) • \(Self.dateFormatter.string(from: sub.createdAt))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                submissionTypeLabel(for: sub)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                if let delta = sub.pointsDeltaOnApproval {
                                    Text(delta >= 0 ? "+\(delta) stars on approval" : "\(delta) stars on approval")
                                        .font(.caption)
                                        .foregroundStyle(delta >= 0 ? Color.green : Color.red)
                                }
                                if let breakdown = sub.choreRewardBreakdownText {
                                    Text(breakdown)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }

                                if let reviewer = reviewerName(for: sub.reviewerUid), let reviewedAt = sub.reviewedAt {
                                    Text("Reviewed by \(reviewer) • \(Self.dateFormatter.string(from: reviewedAt))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if let note = sub.decisionNote, !note.isEmpty {
                                    Text("Note: \(note)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if sub.status == .pending {
                                    HStack {
                                        Button(role: .destructive) { reject(sub) } label: {
                                            Label("Reject", systemImage: "xmark.circle")
                                        }
                                        .buttonStyle(.bordered)

                                        Spacer()

                                        Button { approve(sub) } label: {
                                            Label("Approve", systemImage: "checkmark.circle")
                                        }
                                        .buttonStyle(.borderedProminent)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if isLoading { ProgressView("Loading...") }
                else if submissions.isEmpty { ContentUnavailableView("No submissions", systemImage: "photo") }
            }
            .navigationTitle("Submissions")
            .task { await reload() }
            .refreshable { await reload() }
            .sheet(item: $submissionPendingGiftCardApproval) { submission in
                if submission.giftCardConfig?.isProviderBacked == true {
                    GiftCardApprovalSheet(submission: submission) {
                        let success = await session.approveSubmission(submission)
                        if success {
                            await reload()
                        }
                        return success
                    }
                } else {
                    GiftCardFulfillmentSheet(submission: submission) { fulfillment in
                        let success = await session.approveSubmission(submission, giftCardFulfillment: fulfillment)
                        if success {
                            await reload()
                        }
                        return success
                    }
                }
            }
            .alert("Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "Unknown error")
            }
        }
    }
}

private extension ParentSubmissionsReviewView {
    func kidName(for kidId: String) -> String {
        familyVM.kids.first(where: { $0.id == kidId })?.name ?? "Kid"
    }

    func reviewerName(for reviewerUid: String?) -> String? {
        guard let reviewerUid else { return nil }
        return familyVM.parents.first(where: { $0.id == reviewerUid })?.name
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

    func sanitizedIcon(_ icon: String?) -> String? {
        guard let icon = icon?.trimmingCharacters(in: .whitespacesAndNewlines), !icon.isEmpty else {
            return nil
        }
        return icon
    }

    @ViewBuilder
    func submissionTypeLabel(for sub: Submission) -> some View {
        if sub.type == .chore {
            Label(sub.type.displayName, systemImage: "checkmark.seal")
        } else {
            Text(sub.type.displayName)
        }
    }

    func reload() async {
        await MainActor.run { isLoading = true }
        let list = await session.fetchSubmissions()
        await MainActor.run {
            self.submissions = list
            self.isLoading = false
        }
    }

    func approve(_ sub: Submission) {
        if sub.isGiftCardReward {
            submissionPendingGiftCardApproval = sub
            return
        }
        Task {
            let success = await session.approveSubmission(sub)
            if success {
                await reload()
            }
        }
    }

    func reject(_ sub: Submission) {
        Task {
            await session.rejectSubmission(sub)
            await reload()
        }
    }

    private func statusColor(for status: SubmissionStatus) -> Color {
        switch status {
        case .pending: return .yellow
        case .approved: return .green
        case .rejected: return .red
        }
    }
}

#if DEBUG
#Preview("Parent Submissions Review") {
    let session = AppSessionViewModel.previewParentSession()
    return ParentSubmissionsReviewView()
        .environmentObject(session)
        .environmentObject(FamilyViewModel())
        .environmentObject(RewardsViewModel())
}
#endif
