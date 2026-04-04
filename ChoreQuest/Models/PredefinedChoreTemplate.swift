import Foundation

struct PredefinedChoreTemplate: Hashable, Codable {
    let name: String
    let icon: String

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedIcon: String {
        icon.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func matches(name: String, icon: String) -> Bool {
        trimmedName.localizedCaseInsensitiveCompare(
            name.trimmingCharacters(in: .whitespacesAndNewlines)
        ) == .orderedSame && trimmedIcon == icon.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension PredefinedChoreTemplate {
    static let fallbackItems: [PredefinedChoreTemplate] = [
        PredefinedChoreTemplate(name: "Make Bed", icon: "🛏️"),
        PredefinedChoreTemplate(name: "Take Out Trash", icon: "🗑️"),
        PredefinedChoreTemplate(name: "Laundry", icon: "🧺"),
        PredefinedChoreTemplate(name: "Wash Dishes", icon: "🍽️")
    ]
}
