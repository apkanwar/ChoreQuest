import Foundation

// MARK: - Core Model
struct Chore: Identifiable, Hashable, Codable {
    let id: UUID
    var name: String
    // Stores kid user IDs.
    var assignedTo: [String]
    var dueDate: Date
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
        self.assignedTo = assignedTo
        self.dueDate = dueDate
        self.rewardStars = rewardStars
        self.punishmentStars = punishmentStars
        self.frequency = frequency
        self.paused = paused
        self.icon = icon
    }

    enum Frequency: String, CaseIterable, Identifiable, Codable {
        case daily = "Daily"
        case weekly = "Weekly"
        case monthly = "Monthly"
        case once = "Once"

        var id: String { rawValue }
        var displayName: String { rawValue }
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
