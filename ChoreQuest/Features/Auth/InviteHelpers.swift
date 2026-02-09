import Foundation

@MainActor
func sessionCreateInviteProxy(familyId: String, role: UserRole) async throws -> FamilyInvite {
    let service = FirestoreServiceFactory.make()
    return try await service.createInvite(familyId: familyId, role: role, maxUses: 1)
}

@MainActor
func sessionFetchLatestInviteProxy(familyId: String, role: UserRole) async throws -> FamilyInvite? {
    let service = FirestoreServiceFactory.make()
    return try await service.fetchLatestInvite(familyId: familyId, role: role)
}
