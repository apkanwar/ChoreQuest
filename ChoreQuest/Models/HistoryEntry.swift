import Foundation

enum HistoryType: String, Codable, CaseIterable, Identifiable {
    case choreCompleted
    case choreMissed
    case penaltyReversed
    case rewardRedeemed

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .choreCompleted: return "Chore Completed"
        case .choreMissed: return "Chore Missed"
        case .penaltyReversed: return "Penalty Reversed"
        case .rewardRedeemed: return "Reward Redeemed"
        }
    }
}

struct HistoryEntry: Identifiable, Hashable, Codable {
    let id: UUID
    let type: HistoryType
    let kidId: String
    let title: String
    var icon: String?
    let amount: Int // positive for stars added, negative for stars spent
    let timestamp: Date

    // Deep-linking to related content
    var submissionId: UUID?
    var choreId: UUID?
    var assignmentDueDate: Date?
    var rewardId: UUID?
    var photoURL: String?
    var result: SubmissionStatus?
    var decidedByUid: String?
    var note: String?
    let reversedAt: Date?
    let reversedByUid: String?

    init(
        id: UUID = UUID(),
        type: HistoryType,
        kidId: String,
        title: String,
        icon: String? = nil,
        amount: Int,
        timestamp: Date = Date(),
        submissionId: UUID? = nil,
        choreId: UUID? = nil,
        assignmentDueDate: Date? = nil,
        rewardId: UUID? = nil,
        photoURL: String? = nil,
        result: SubmissionStatus? = nil,
        decidedByUid: String? = nil,
        note: String? = nil,
        reversedAt: Date? = nil,
        reversedByUid: String? = nil
    ) {
        self.id = id
        self.type = type
        self.kidId = kidId
        self.title = title
        self.icon = icon
        self.amount = amount
        self.timestamp = timestamp
        self.submissionId = submissionId
        self.choreId = choreId
        self.assignmentDueDate = assignmentDueDate
        self.rewardId = rewardId
        self.photoURL = photoURL
        self.result = result
        self.decidedByUid = decidedByUid
        self.note = note
        self.reversedAt = reversedAt
        self.reversedByUid = reversedByUid
    }

    var isReversed: Bool { reversedAt != nil }
}

#if DEBUG
extension HistoryEntry {
    static let previewList: [HistoryEntry] = [
        HistoryEntry(type: .choreCompleted, kidId: "kid-123", title: "Make Bed", icon: "🛏️", amount: 10, submissionId: UUID(), choreId: UUID(), photoURL: "https://example.com/photo.jpg", result: .approved, decidedByUid: "parent-123"),
        HistoryEntry(type: .rewardRedeemed, kidId: "kid-123", title: "Movie Night", icon: "🎬", amount: 0, rewardId: UUID(), result: .rejected, decidedByUid: "parent-123", note: "Already watched a movie")
    ]
}
#endif
