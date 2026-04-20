import Foundation

struct ChoreAssignee: Identifiable, Hashable, Codable {
    var userId: String
    var dueDate: Date

    var id: String { userId }
}

struct ChoreBonusRule: Hashable, Codable {
    let minimumDaysEarly: Int
    let bonusStars: Int

    init(minimumDaysEarly: Int, bonusStars: Int) {
        self.minimumDaysEarly = max(0, minimumDaysEarly)
        self.bonusStars = max(0, bonusStars)
    }
}

struct ChoreBonusValues: Hashable, Codable {
    let eligibleFrequencies: [Chore.Frequency]
    let items: [ChoreBonusRule]

    init(
        eligibleFrequencies: [Chore.Frequency],
        items: [ChoreBonusRule]
    ) {
        let normalizedEligibleFrequencies = Array(
            Set(eligibleFrequencies.filter { $0 == .weekly || $0 == .monthly })
        )
        .sorted { $0.displayName < $1.displayName }
        let normalizedItems = Array(
            Dictionary(
                items.map { ($0.minimumDaysEarly, $0) },
                uniquingKeysWith: { lhs, rhs in
                    lhs.bonusStars >= rhs.bonusStars ? lhs : rhs
                }
            )
            .values
        )
        .sorted { lhs, rhs in
            if lhs.minimumDaysEarly == rhs.minimumDaysEarly {
                return lhs.bonusStars > rhs.bonusStars
            }
            return lhs.minimumDaysEarly > rhs.minimumDaysEarly
        }

        self.eligibleFrequencies = normalizedEligibleFrequencies
        self.items = normalizedItems
    }

    static let empty = ChoreBonusValues(
        eligibleFrequencies: [],
        items: []
    )

    static let `default` = ChoreBonusValues(
        eligibleFrequencies: [.weekly, .monthly],
        items: [
            ChoreBonusRule(minimumDaysEarly: 6, bonusStars: 3),
            ChoreBonusRule(minimumDaysEarly: 3, bonusStars: 2),
            ChoreBonusRule(minimumDaysEarly: 1, bonusStars: 1),
            ChoreBonusRule(minimumDaysEarly: 0, bonusStars: 0),
        ]
    )

    var maxBonusStars: Int {
        items.map(\.bonusStars).max() ?? 0
    }

    func isEligible(_ frequency: Chore.Frequency) -> Bool {
        eligibleFrequencies.contains(frequency)
    }

    func daysEarly(
        dueDate: Date,
        submissionDate: Date = Date(),
        calendar: Calendar = .current
    ) -> Int {
        let dueDay = calendar.startOfDay(for: dueDate)
        let submissionDay = calendar.startOfDay(for: submissionDate)
        return calendar.dateComponents([.day], from: submissionDay, to: dueDay).day ?? 0
    }

    func bonusStars(
        for frequency: Chore.Frequency,
        dueDate: Date,
        submissionDate: Date = Date(),
        calendar: Calendar = .current
    ) -> Int {
        guard isEligible(frequency) else { return 0 }
        let daysEarly = daysEarly(dueDate: dueDate, submissionDate: submissionDate, calendar: calendar)
        guard daysEarly >= 0 else { return 0 }
        return items.first(where: { daysEarly >= $0.minimumDaysEarly })?.bonusStars ?? 0
    }
}

enum ChoreSubmissionMessages {
    static let noLongerAssigned = "This chore is no longer assigned to you."
    static let overdueMoved = "This chore is overdue and has moved to its next date."
    static let duplicatePending = "You already submitted this chore for approval."
    static let refreshFailed = "Unable to refresh chores. Please try again."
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

extension Chore {
    func isSubmissionOpen(
        for dueDate: Date,
        on date: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        if paused { return false }

        let today = calendar.startOfDay(for: date)
        let dueDay = calendar.startOfDay(for: dueDate)
        switch frequency {
        case .once:
            return today <= dueDay
        case .daily:
            return calendar.isDate(dueDay, inSameDayAs: today)
        case .weekly:
            let choreWeekStart = Self.startOfWeekSunday(for: dueDay, calendar: calendar)
            let todayWeekStart = Self.startOfWeekSunday(for: today, calendar: calendar)
            return choreWeekStart == todayWeekStart && today <= dueDay
        case .monthly:
            let choreComps = calendar.dateComponents([.year, .month], from: dueDay)
            let todayComps = calendar.dateComponents([.year, .month], from: today)
            return choreComps.year == todayComps.year && choreComps.month == todayComps.month && today <= dueDay
        }
    }

    static func startOfWeekSunday(for date: Date, calendar: Calendar = .current) -> Date {
        let weekday = calendar.component(.weekday, from: date) // 1 = Sunday
        let daysSinceSunday = weekday - 1
        return calendar.date(byAdding: .day, value: -daysSinceSunday, to: calendar.startOfDay(for: date))
            ?? calendar.startOfDay(for: date)
    }
}

#if DEBUG
// MARK: - Preview Helpers
extension Chore {
    static let preview = Chore(
        name: "Make Bed",
        assignees: [ChoreAssignee(userId: "kid-1", dueDate: .now.addingTimeInterval(86400))],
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
            assignees: [ChoreAssignee(userId: "kid-2", dueDate: .now.addingTimeInterval(172800))],
            dueDate: .now.addingTimeInterval(172800),
            rewardStars: 8,
            punishmentStars: 5,
            frequency: .weekly,
            paused: false,
            icon: "🗑️"
        ),
        Chore(
            name: "Do Homework",
            assignees: [ChoreAssignee(userId: "kid-3", dueDate: .now.addingTimeInterval(259200))],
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
