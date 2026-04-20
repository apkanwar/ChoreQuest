import Foundation

struct UserProfile: Identifiable, Codable, Equatable {
    enum CodingKeys: String, CodingKey {
        case id
        case displayName
        case role
        case familyId
        case parentOnboarding
        case colorHex
        case stars = "stars"
        case lifetimeStars
        case loginStreak
        case lastActiveDay
        case createdAt
    }

    let id: String
    var displayName: String
    var role: UserRole?
    var familyId: String?
    var parentOnboarding: ParentOnboardingState?
    var colorHex: String?
    var stars: Int?
    var lifetimeStars: Int?
    var loginStreak: Int?
    var lastActiveDay: Date?
    var createdAt: Date?

    init(
        id: String,
        displayName: String,
        role: UserRole? = nil,
        familyId: String? = nil,
        parentOnboarding: ParentOnboardingState? = nil,
        colorHex: String? = nil,
        stars: Int? = nil,
        lifetimeStars: Int? = nil,
        loginStreak: Int? = nil,
        lastActiveDay: Date? = nil,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.role = role
        self.familyId = familyId
        self.parentOnboarding = parentOnboarding
        self.colorHex = colorHex
        self.stars = stars
        self.lifetimeStars = lifetimeStars
        self.loginStreak = loginStreak
        self.lastActiveDay = lastActiveDay
        self.createdAt = createdAt
    }
}
