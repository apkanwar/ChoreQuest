import Foundation

@MainActor
func sessionCreateInviteProxy(familyId: String, role: UserRole) async throws -> FamilyInvite {
    let service = FirestoreServiceFactory.make()
    return try await service.createInvite(familyId: familyId, role: role, maxUses: 1)
}
