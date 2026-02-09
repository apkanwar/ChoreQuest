import Foundation

struct FamilyInvite: Identifiable, Codable, Equatable {
    let id: String
    let familyId: String
    let code: String
    let role: UserRole
    var createdAt: Date?
    var maxUses: Int?
    var usedCount: Int

    init(
        id: String,
        familyId: String,
        code: String,
        role: UserRole,
        createdAt: Date? = nil,
        maxUses: Int? = nil,
        usedCount: Int = 0
    ) {
        self.id = id
        self.familyId = familyId
        self.code = code
        self.role = role
        self.createdAt = createdAt
        self.maxUses = maxUses
        self.usedCount = usedCount
    }
}
