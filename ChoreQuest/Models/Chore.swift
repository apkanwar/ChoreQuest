import Foundation

struct ChoreAssignee: Identifiable, Hashable, Codable {
    var userId: String
    var dueDate: Date

    var id: String { userId }
}

// MARK: - Core Model
struct Chore: Identifiable, Hashable, Codable {
    let id: UUID
    var name: String
    private(set) var assignees: [ChoreAssignee]
    private var templateDueDate: Date
    var rewardStars: Int
    var punishmentStars: Int
    var frequency: Frequency
    var paused: Bool
    var icon: String

    init(
        id: UUID = UUID(),
        name: String,
        assignedTo: [String],
        dueDate: Date,
        rewardStars: Int,
        punishmentStars: Int,
        frequency: Frequency,
        paused: Bool = false,
        icon: String = "🧹"
    ) {
        self.id = id
        self.name = name
        self.assignees = []
        self.templateDueDate = dueDate
        self.rewardStars = rewardStars
        self.punishmentStars = punishmentStars
        self.frequency = frequency
        self.paused = paused
        self.icon = icon
        self.setAssignedUserIds(assignedTo, dueDate: dueDate)
    }

    init(
        id: UUID = UUID(),
        name: String,
        assignees: [ChoreAssignee],
        dueDate: Date,
        rewardStars: Int,
        punishmentStars: Int,
        frequency: Frequency,
        paused: Bool = false,
        icon: String = "🧹"
    ) {
        self.id = id
        self.name = name
        self.assignees = []
        self.templateDueDate = dueDate
        self.rewardStars = rewardStars
        self.punishmentStars = punishmentStars
        self.frequency = frequency
        self.paused = paused
        self.icon = icon
        self.replaceAssignees(assignees, fallbackDueDate: dueDate)
    }

    enum Frequency: String, CaseIterable, Identifiable, Codable {
        case daily = "Daily"
        case weekly = "Weekly"
        case monthly = "Monthly"
        case once = "Once"

        var id: String { rawValue }
        var displayName: String { rawValue }
    }

    var assignedTo: [String] {
        get {
            assignees.map(\.userId)
        }
        set {
            setAssignedUserIds(newValue)
        }
        _modify {
            var ids = assignedTo
            defer { setAssignedUserIds(ids) }
            yield &ids
        }
    }

    var dueDate: Date {
        get {
            assignees.map(\.dueDate).min() ?? templateDueDate
        }
        set {
            resetAllDueDates(to: newValue)
        }
        _modify {
            var value = dueDate
            defer { resetAllDueDates(to: value) }
            yield &value
        }
    }

    func dueDate(for userId: String) -> Date? {
        assignees.first(where: { $0.userId == userId })?.dueDate
    }

    func isAssigned(to userId: String) -> Bool {
        assignees.contains(where: { $0.userId == userId })
    }

    mutating func setAssignedUserIds(_ userIds: [String], dueDate: Date? = nil) {
        let fallbackDueDate = dueDate ?? self.dueDate
        let dueDatesByUser = Dictionary(uniqueKeysWithValues: assignees.map { ($0.userId, $0.dueDate) })
        let updated = Self.normalizedUserIds(userIds).map { userId in
            ChoreAssignee(userId: userId, dueDate: dueDatesByUser[userId] ?? fallbackDueDate)
        }
        replaceAssignees(updated, fallbackDueDate: fallbackDueDate)
    }

    mutating func resetAllDueDates(to newDate: Date) {
        templateDueDate = newDate
        assignees = assignees.map { assignee in
            ChoreAssignee(userId: assignee.userId, dueDate: newDate)
        }
    }

    mutating func setDueDate(_ newDate: Date, for userId: String) {
        let fallbackDueDate = dueDate
        let updated = assignees.map { assignee in
            guard assignee.userId == userId else { return assignee }
            return ChoreAssignee(userId: assignee.userId, dueDate: newDate)
        }
        replaceAssignees(updated, fallbackDueDate: fallbackDueDate)
    }

    mutating func addAssignee(_ userId: String, dueDate: Date? = nil) {
        guard !userId.isEmpty else { return }
        if isAssigned(to: userId) {
            if let dueDate {
                setDueDate(dueDate, for: userId)
            }
            return
        }

        let fallbackDueDate = dueDate ?? self.dueDate
        var updated = assignees
        updated.append(ChoreAssignee(userId: userId, dueDate: fallbackDueDate))
        replaceAssignees(updated, fallbackDueDate: fallbackDueDate)
    }

    mutating func removeAssignee(_ userId: String) {
        guard !userId.isEmpty else { return }
        let fallbackDueDate = dueDate
        replaceAssignees(assignees.filter { $0.userId != userId }, fallbackDueDate: fallbackDueDate)
    }

    private mutating func replaceAssignees(_ assignees: [ChoreAssignee], fallbackDueDate: Date) {
        self.assignees = Self.normalizedAssignees(assignees)
        templateDueDate = self.assignees.map(\.dueDate).min() ?? fallbackDueDate
    }

    private static func normalizedUserIds(_ userIds: [String]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for userId in userIds {
            guard !userId.isEmpty, seen.insert(userId).inserted else { continue }
            ordered.append(userId)
        }
        return ordered
    }

    private static func normalizedAssignees(_ assignees: [ChoreAssignee]) -> [ChoreAssignee] {
        var seen = Set<String>()
        var ordered: [ChoreAssignee] = []
        for assignee in assignees {
            guard !assignee.userId.isEmpty, seen.insert(assignee.userId).inserted else { continue }
            ordered.append(assignee)
        }
        return ordered
    }
}

#if DEBUG
// MARK: - Preview Helpers
extension Chore {
    static let preview = Chore(
        name: "Make Bed",
        assignedTo: ["kid-1"],
        dueDate: .now.addingTimeInterval(86400),
        rewardStars: 10,
        punishmentStars: 5,
        frequency: .daily,
        paused: false,
        icon: "🛏️"
    )

    static let previewList: [Chore] = [
        .preview,
        Chore(
            name: "Take out Trash",
            assignedTo: ["kid-2"],
            dueDate: .now.addingTimeInterval(172800),
            rewardStars: 8,
            punishmentStars: 5,
            frequency: .weekly,
            paused: false,
            icon: "🗑️"
        ),
        Chore(
            name: "Do Homework",
            assignedTo: ["kid-3"],
            dueDate: .now.addingTimeInterval(259200),
            rewardStars: 12,
            punishmentStars: 6,
            frequency: .daily,
            paused: false,
            icon: "📚"
        )
    ]
}
#endif
