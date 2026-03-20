import Foundation

enum FamilyState: String, Codable, Equatable {
    case active
    case archived
}

struct Family: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    var ownerId: String
    var inviteCode: String
    var members: [String]
    var state: FamilyState
    var createdAt: Date?

    init(
        id: String,
        name: String,
        ownerId: String,
        inviteCode: String,
        members: [String] = [],
        state: FamilyState = .active,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.ownerId = ownerId
        self.inviteCode = inviteCode
        self.members = members
        self.state = state
        self.createdAt = createdAt
    }
}
