import Foundation

enum SubmissionStatus: String, Codable, CaseIterable, Identifiable {
    case pending
    case approved
    case rejected

    var id: String { rawValue }
    var displayName: String { rawValue.capitalized }
}

enum SubmissionKind: String, Codable, CaseIterable, Identifiable {
    case chore
    case reward

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .chore: return "Chore"
        case .reward: return "Reward"
        }
    }
}

struct Submission: Identifiable, Hashable, Codable {
    let id: UUID
    let type: SubmissionKind
    let kidUid: String
    let createdAt: Date

    var choreId: UUID?
    var choreName: String?
    var assignmentDueDate: Date?
    var rewardId: UUID?
    var rewardName: String?
    var rewardKind: RewardKind?
    var giftCardConfig: GiftCardConfig?

    /// Base stars configured on the chore, before any early-completion bonus is applied.
    var baseRewardStars: Int?
    /// Early-completion bonus stars configured from appConfig/bonusValues.
    var bonusStars: Int?
    /// Positive stars awarded when a chore submission is approved.
    var rewardStars: Int?
    /// Positive stars that will be deducted when a reward redemption is approved.
    var rewardCost: Int?

    /// Storage path for any uploaded proof photo. Optional because reward submissions do not include media.
    var storagePath: String?
    /// Cached download URL string for convenience when rendering. This is cleared once the asset is deleted.
    var photoURL: String?

    var status: SubmissionStatus
    var reviewedAt: Date?
    var reviewerUid: String?
    var decisionNote: String?

    init(
        id: UUID = UUID(),
        type: SubmissionKind,
        kidUid: String,
        createdAt: Date = Date(),
        choreId: UUID? = nil,
        choreName: String? = nil,
        assignmentDueDate: Date? = nil,
        rewardId: UUID? = nil,
        rewardName: String? = nil,
        rewardKind: RewardKind? = nil,
        giftCardConfig: GiftCardConfig? = nil,
        baseRewardStars: Int? = nil,
        bonusStars: Int? = nil,
        rewardStars: Int? = nil,
        rewardCost: Int? = nil,
        storagePath: String? = nil,
        photoURL: String? = nil,
        status: SubmissionStatus = .pending,
        reviewedAt: Date? = nil,
        reviewerUid: String? = nil,
        decisionNote: String? = nil
    ) {
        self.id = id
        self.type = type
        self.kidUid = kidUid
        self.createdAt = createdAt
        self.choreId = choreId
        self.choreName = choreName
        self.assignmentDueDate = assignmentDueDate
        self.rewardId = rewardId
        self.rewardName = rewardName
        self.rewardKind = rewardKind
        self.giftCardConfig = giftCardConfig
        self.baseRewardStars = baseRewardStars
        self.bonusStars = bonusStars
        self.rewardStars = rewardStars
        self.rewardCost = rewardCost
        self.storagePath = storagePath
        self.photoURL = photoURL
        self.status = status
        self.reviewedAt = reviewedAt
        self.reviewerUid = reviewerUid
        self.decisionNote = decisionNote
    }
}

nonisolated struct ChoreSubmissionCycle: Hashable, Sendable {
    let choreId: UUID
    let dueDate: Date
}

extension Submission {
    var choreSubmissionCycle: ChoreSubmissionCycle? {
        guard type == .chore,
              let choreId,
              let assignmentDueDate else {
            return nil
        }

        return ChoreSubmissionCycle(
            choreId: choreId,
            dueDate: assignmentDueDate
        )
    }

    var isGiftCardReward: Bool {
        type == .reward && rewardKind == .giftCard && giftCardConfig != nil
    }

    var displayTitle: String {
        switch type {
        case .chore: return choreName ?? "Chore"
        case .reward: return rewardName ?? "Reward"
        }
    }

    var hasPhoto: Bool {
        return !(photoURL?.isEmpty ?? true) || (storagePath?.isEmpty == false)
    }

    /// Signed value representing the net star change if the submission is approved.
    var pointsDeltaOnApproval: Int? {
        if let rewardStars { return rewardStars }
        if let rewardCost { return -rewardCost }
        return nil
    }

    var choreRewardBreakdownText: String? {
        guard type == .chore else { return nil }
        if let baseRewardStars {
            return "\(baseRewardStars) base + \(bonusStars ?? 0) early bonus"
        }
        if let bonusStars, bonusStars > 0 {
            return "Includes +\(bonusStars) early bonus"
        }
        return nil
    }

    var statusBadgeColorName: String {
        switch status {
        case .pending: return "yellow"
        case .approved: return "green"
        case .rejected: return "red"
        }
    }
}

#if DEBUG
extension Submission {
    static let previewChore = Submission(
        type: .chore,
        kidUid: "kid-123",
        choreId: UUID(),
        choreName: "Make Bed",
        baseRewardStars: 10,
        bonusStars: 0,
        rewardStars: 10,
        storagePath: "families/demo/submissions/demo/chore.jpg",
        photoURL: "https://example.com/photo.jpg"
    )

    static let previewReward = Submission(
        type: .reward,
        kidUid: "kid-123",
        rewardId: UUID(),
        rewardName: "Movie Night",
        rewardKind: .standard,
        rewardCost: 40
    )
}
#endif
