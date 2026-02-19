import Foundation

protocol FirestoreService {
    func fetchUserProfile(uid: String) async throws -> UserProfile?
    func saveUserProfile(_ profile: UserProfile) async throws
    func addAPNSToken(_ token: String, forUserId userId: String) async throws
    func removeAPNSToken(_ token: String, forUserId userId: String) async throws
    func sendChoreAssignmentNotifications(familyId: String, choreId: UUID, addedKidIds: [String]) async throws
    func createFamily(named name: String, owner profile: UserProfile) async throws -> Family
    func createInvite(familyId: String, role: UserRole, maxUses: Int?) async throws -> FamilyInvite
    func joinFamily(withInviteCode code: String, user profile: UserProfile) async throws -> (family: Family, role: UserRole)
    func fetchFamilySnapshot(familyId: String) async throws -> FamilyDataSnapshot
    func fetchLatestInvite(familyId: String, role: UserRole) async throws -> FamilyInvite?
    func fetchUserRoleInFamily(familyId: String, userId: String) async throws -> UserRole?

    func updateFamilyName(familyId: String, name: String) async throws
    func updateParentColor(familyId: String, parentUid: String, colorHex: String) async throws

    func saveKids(_ kids: [Kid], familyId: String) async throws
    func saveChores(_ chores: [Chore], familyId: String) async throws
    func saveRewards(_ rewards: [Reward], familyId: String) async throws

    func leaveFamilyAndDeleteIfLastParent(user profile: UserProfile) async throws
    func deleteAccountData(user profile: UserProfile) async throws

    func createSubmission(_ submission: Submission, familyId: String) async throws
    func addHistoryEntry(_ entry: HistoryEntry, familyId: String) async throws
    func fetchHistory(familyId: String) async throws -> [HistoryEntry]
    func reverseHistoryEntry(
        familyId: String,
        entryId: UUID,
        kidId: String,
        delta: Int,
        reversedByUid: String?
    ) async throws
    func updateKidStars(kidId: String, delta: Int, familyId: String) async throws -> Int

    func fetchSubmissions(familyId: String) async throws -> [Submission]
    func updateSubmissionStatus(familyId: String, submissionId: UUID, status: SubmissionStatus, rejectionReason: String?) async throws

    func cancelPendingSubmission(familyId: String, submissionId: UUID, requesterUid: String) async throws
}

struct FirestoreServiceFactory {
    static func make() -> FirestoreService {
        #if canImport(FirebaseFirestore)
        return FirebaseFirestoreService()
        #else
        return MockFirestoreService.shared
        #endif
    }
}

#if canImport(FirebaseFirestore)
import FirebaseFirestore
#if canImport(FirebaseAuth)
import FirebaseAuth
#endif
#if canImport(FirebaseFunctions)
import FirebaseFunctions
#endif

final class FirebaseFirestoreService: FirestoreService {
    private enum Collection {
        static let users = "users"
        static let families = "families"
        static let chores = "chores"
        static let rewards = "rewards"
        static let invites = "invites"
        static let submissions = "submissions"
        static let history = "history"
    }

    private let db = Firestore.firestore()
#if canImport(FirebaseFunctions)
    private let functions = Functions.functions(region: "us-east1")
#endif

    private func currentUid(fallback: String) -> String {
#if canImport(FirebaseAuth)
        return Auth.auth().currentUser?.uid ?? fallback
#else
        return fallback
#endif
    }

    private func findInviteByScanningFamilies(code: String) async throws -> QueryDocumentSnapshot? {
        let familiesSnapshot = try await db.collection(Collection.families).getDocuments()
        for familyDoc in familiesSnapshot.documents {
            let inviteSnapshot = try await familyDoc.reference
                .collection(Collection.invites)
                .whereField("code", isEqualTo: code)
                .limit(to: 1)
                .getDocuments()
            if let inviteDoc = inviteSnapshot.documents.first {
                return inviteDoc
            }
        }
        return nil
    }

    func fetchUserProfile(uid: String) async throws -> UserProfile? {
        let snapshot = try await db.collection(Collection.users).document(uid).getDocument()
        guard let data = snapshot.data() else { return nil }
        return try decodeUserProfile(id: snapshot.documentID, data: data)
    }

    func saveUserProfile(_ profile: UserProfile) async throws {
        var data: [String: Any] = [
            "displayName": profile.displayName,
            "updatedAt": FieldValue.serverTimestamp()
        ]

        // Ensure server fields are cleared when the local profile has nil values
        if let role = profile.role {
            data["role"] = role.rawValue
        } else {
            data["role"] = FieldValue.delete()
        }

        if let familyId = profile.familyId {
            data["familyId"] = familyId
        } else {
            data["familyId"] = FieldValue.delete()
        }

        if let colorHex = profile.colorHex {
            data["colorHex"] = colorHex
        }

        if let stars = profile.stars {
            data["stars"] = stars
        }

        if profile.role == .parent {
            data["lifetimeStars"] = FieldValue.delete()
        } else if let lifetimeStars = profile.lifetimeStars {
            data["lifetimeStars"] = lifetimeStars
        }

        if profile.createdAt == nil {
            data["createdAt"] = FieldValue.serverTimestamp()
        }

        let userDocId = currentUid(fallback: profile.id)
        try await db.collection(Collection.users).document(userDocId).setData(data, merge: true)
    }

    func addAPNSToken(_ token: String, forUserId userId: String) async throws {
        let updates: [String: Any] = [
            "apnsTokens": FieldValue.arrayUnion([token]),
            "apnsToken": token,
            "updatedAt": FieldValue.serverTimestamp()
        ]
        try await db.collection(Collection.users).document(userId).setData(updates, merge: true)
    }

    func removeAPNSToken(_ token: String, forUserId userId: String) async throws {
        let updates: [String: Any] = [
            "apnsTokens": FieldValue.arrayRemove([token]),
            "apnsToken": FieldValue.delete(),
            "updatedAt": FieldValue.serverTimestamp()
        ]
        try await db.collection(Collection.users).document(userId).setData(updates, merge: true)
    }

    func sendChoreAssignmentNotifications(familyId: String, choreId: UUID, addedKidIds: [String]) async throws {
#if canImport(FirebaseFunctions)
        guard !addedKidIds.isEmpty else { return }
        let callable = functions.httpsCallable("sendChoreAssignmentNotifications")
        let payload: [String: Any] = [
            "familyId": familyId,
            "choreId": choreId.uuidString,
            "addedKidIds": addedKidIds
        ]
        _ = try await callable.call(payload)
#else
        // Firebase Functions not available in this build configuration.
        return
#endif
    }

    func createFamily(named name: String, owner profile: UserProfile) async throws -> Family {
        let ownerUid = currentUid(fallback: profile.id)
        let familyRef = db.collection(Collection.families).document()
        let familyData: [String: Any] = [
            "name": name,
            "ownerId": ownerUid,
            "members": [ownerUid],
            "createdAt": FieldValue.serverTimestamp()
        ]
        try await familyRef.setData(familyData)

        // Persist owner profile family linkage before updating family membership,
        // because family writes are authorized via users/{uid}.familyId.
        var ownerProfile = profile
        ownerProfile.familyId = familyRef.documentID
        ownerProfile.role = .parent
        if ownerProfile.colorHex == nil {
            ownerProfile.colorHex = randomParentColorHex()
        }
        try await saveUserProfile(ownerProfile)

        let family = Family(
            id: familyRef.documentID,
            name: name,
            ownerId: ownerUid,
            inviteCode: "",
            members: [ownerUid],
            createdAt: Date()
        )
        return family
    }

    func createInvite(familyId: String, role: UserRole, maxUses: Int?) async throws -> FamilyInvite {
        let familyRef = db.collection(Collection.families).document(familyId)
        let invitesRef = familyRef.collection(Collection.invites)
        // Enforce a maximum of 4 invites per family by deleting the oldest if needed
        let existingInvites = try await invitesRef.order(by: "createdAt", descending: false).getDocuments()
        if existingInvites.documents.count >= 4 {
            if let oldest = existingInvites.documents.first {
                try await oldest.reference.delete()
            }
        }
        let inviteRef = invitesRef.document()
        let code = generateInviteCode(length: 8)
        var data: [String: Any] = [
            "code": code,
            "role": role.rawValue,
            "createdAt": FieldValue.serverTimestamp(),
            "usedCount": 0
        ]
        if let maxUses { data["maxUses"] = maxUses }
        try await inviteRef.setData(data)
        return FamilyInvite(
            id: inviteRef.documentID,
            familyId: familyId,
            code: code,
            role: role,
            createdAt: Date(),
            maxUses: maxUses,
            usedCount: 0
        )
    }

    func joinFamily(withInviteCode code: String, user profile: UserProfile) async throws -> (family: Family, role: UserRole) {
        let normalizedCode = code.uppercased()

        // Try collectionGroup first, then fallback to per-family scanning.
        var inviteDoc: QueryDocumentSnapshot?
        var inviteReadError: Error?
        do {
            let inviteQuery = try await db.collectionGroup(Collection.invites)
                .whereField("code", isEqualTo: normalizedCode)
                .limit(to: 1)
                .getDocuments()
            inviteDoc = inviteQuery.documents.first
        } catch {
            inviteReadError = error
        }

        if inviteDoc == nil {
            do {
                inviteDoc = try await findInviteByScanningFamilies(code: normalizedCode)
            } catch {
                let primaryDescription = inviteReadError.map { ($0 as NSError).localizedDescription } ?? "none"
                let fallbackDescription = (error as NSError).localizedDescription
                throw NSError(
                    domain: "FirestoreService.JoinFamily",
                    code: (error as NSError).code,
                    userInfo: [NSLocalizedDescriptionKey: "Join failed while reading invite. primary=\(primaryDescription), fallback=\(fallbackDescription)"]
                )
            }
        }

        guard let inviteDoc else {
            if let inviteReadError {
                let nsError = inviteReadError as NSError
                throw NSError(
                    domain: "FirestoreService.JoinFamily",
                    code: nsError.code,
                    userInfo: [NSLocalizedDescriptionKey: "Join failed while reading invite: \(nsError.localizedDescription)"]
                )
            }
            throw NSError(domain: "FirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Invite code not found."])
        }
        let inviteData = inviteDoc.data()
        let roleRaw = inviteData["role"] as? String
        let role = roleRaw.flatMap(UserRole.init(rawValue:)) ?? .kid
        let usedCount = inviteData["usedCount"] as? Int ?? 0
        let maxUses = inviteData["maxUses"] as? Int
        if let maxUses, usedCount >= maxUses {
            throw NSError(domain: "FirestoreService", code: 403, userInfo: [NSLocalizedDescriptionKey: "Invite already used."])
        }
        guard let familyRef = inviteDoc.reference.parent.parent else {
            throw NSError(domain: "FirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Family not found for invite."])
        }
        let familySnap: DocumentSnapshot
        do {
            familySnap = try await familyRef.getDocument()
        } catch {
            throw NSError(
                domain: "FirestoreService.JoinFamily",
                code: (error as NSError).code,
                userInfo: [NSLocalizedDescriptionKey: "Join failed while reading family: \(error.localizedDescription)"]
            )
        }
        guard let familyData = familySnap.data() else {
            throw NSError(domain: "FirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Family not found."])
        }
        let family = try decodeFamily(id: familyRef.documentID, data: familyData)

        let memberUid = currentUid(fallback: profile.id)

        // 1) Update users/{uid} first so rules can authorize family writes.
        var joinedProfile = profile
        joinedProfile.familyId = familyRef.documentID
        joinedProfile.role = role
        if role == .kid {
            joinedProfile.stars = 0
            joinedProfile.lifetimeStars = 0
            if joinedProfile.colorHex == nil { joinedProfile.colorHex = Kid.defaultColorHex }
        }
        if role == .parent {
            joinedProfile.stars = nil
            joinedProfile.lifetimeStars = nil
            if joinedProfile.colorHex == nil { joinedProfile.colorHex = randomParentColorHex() }
        }
        do {
            try await saveUserProfile(joinedProfile)
        } catch {
            throw NSError(
                domain: "FirestoreService.JoinFamily",
                code: (error as NSError).code,
                userInfo: [NSLocalizedDescriptionKey: "Join failed while updating user profile: \(error.localizedDescription)"]
            )
        }

        // 2) Add to family members array and increment invite usage.
        let batch = db.batch()
        batch.setData([
            "members": FieldValue.arrayUnion([memberUid]),
            "updatedAt": FieldValue.serverTimestamp()
        ], forDocument: familyRef, merge: true)
        batch.updateData(["usedCount": FieldValue.increment(Int64(1))], forDocument: inviteDoc.reference)
        do {
            try await batch.commit()
        } catch {
            throw NSError(
                domain: "FirestoreService.JoinFamily",
                code: (error as NSError).code,
                userInfo: [NSLocalizedDescriptionKey: "Join failed while writing family membership: \(error.localizedDescription)"]
            )
        }

        return (family, role)
    }

    func fetchFamilySnapshot(familyId: String) async throws -> FamilyDataSnapshot {
        let familyDoc = try await db.collection(Collection.families).document(familyId).getDocument()
        guard let familyData = familyDoc.data() else {
            throw NSError(domain: "FirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Family not found."])
        }
        let family = try decodeFamily(id: familyDoc.documentID, data: familyData)

        async let membersTask = fetchFamilyProfiles(familyId: family.id)
        async let choresTask = fetchChores(familyId: family.id)
        async let rewardsTask = fetchRewards(familyId: family.id)

        let members = try await membersTask
        let kids = buildKids(from: members)
        let parents = buildParents(from: members)
        let chores = try await choresTask
        let rewards = try await rewardsTask

        return FamilyDataSnapshot(family: family, kids: kids, parents: parents, chores: chores, rewards: rewards)
    }

    func fetchLatestInvite(familyId: String, role: UserRole) async throws -> FamilyInvite? {
        let invitesRef = db.collection(Collection.families).document(familyId).collection(Collection.invites)
        // Query latest by createdAt desc and filter for role in client to avoid index issues
        let snap = try await invitesRef.order(by: "createdAt", descending: true).limit(to: 10).getDocuments()
        for doc in snap.documents {
            let data = doc.data()
            let roleRaw = data["role"] as? String
            guard roleRaw == role.rawValue else { continue }
            // Build FamilyInvite from snapshot
            let code = data["code"] as? String ?? ""
            let createdAt = (data["createdAt"] as? Timestamp)?.dateValue()
            let maxUses = data["maxUses"] as? Int
            let usedCount = data["usedCount"] as? Int ?? 0
            let invite = FamilyInvite(
                id: doc.documentID,
                familyId: familyId,
                code: code,
                role: role,
                createdAt: createdAt,
                maxUses: maxUses,
                usedCount: usedCount
            )
            return invite
        }
        return nil
    }

    func fetchUserRoleInFamily(familyId: String, userId: String) async throws -> UserRole? {
        let userDoc = try await db.collection(Collection.users).document(userId).getDocument()
        guard let data = userDoc.data() else { return nil }
        let storedFamilyId = data["familyId"] as? String
        var isMember = storedFamilyId == familyId
        var isOwner = false
        if let familyDoc = try? await db.collection(Collection.families).document(familyId).getDocument(),
           let familyData = familyDoc.data() {
            if let familyMembers = familyData["members"] as? [String],
               familyMembers.contains(userId) {
                isMember = true
            }
            if let ownerId = familyData["ownerId"] as? String, ownerId == userId {
                isOwner = true
            }
        }
        guard isMember else { return nil }
        if let roleRaw = data["role"] as? String, let role = UserRole(rawValue: roleRaw) {
            return role
        }
        return isOwner ? .parent : nil
    }

    func leaveFamilyAndDeleteIfLastParent(user profile: UserProfile) async throws {
        guard let familyId = profile.familyId else { return }
        let familyRef = db.collection(Collection.families).document(familyId)
        let members = try await fetchFamilyProfiles(familyId: familyId)
        let parentCount = members.filter { $0.role == .parent }.count

        // Determine the leaving user's role (prefer profile.role, fallback to user doc)
        var leavingRole: UserRole? = profile.role
        if leavingRole == nil {
            let userDoc = try await db.collection(Collection.users).document(profile.id).getDocument()
            if let data = userDoc.data(), let roleRaw = data["role"] as? String {
                leavingRole = UserRole(rawValue: roleRaw)
            }
        }

        // If a kid leaves, remove only their membership reference and clear their profile.
        if leavingRole == .kid {
            try await familyRef.setData([
                "members": FieldValue.arrayRemove([profile.id]),
                "updatedAt": FieldValue.serverTimestamp()
            ], merge: true)
            try await db.collection(Collection.users).document(profile.id).setData([
                "familyId": FieldValue.delete(),
                "role": FieldValue.delete(),
                "stars": 0,
                "updatedAt": FieldValue.serverTimestamp()
            ], merge: true)
            return
        }

        // If a parent leaves and they are the last parent, delete the entire family
        if leavingRole == .parent && parentCount <= 1 {
            try await deleteCollection(familyRef.collection(Collection.chores))
            try await deleteCollection(familyRef.collection(Collection.rewards))
            try await deleteCollection(familyRef.collection(Collection.invites))
            try await deleteCollection(familyRef.collection(Collection.submissions))
            try await deleteCollection(familyRef.collection(Collection.history))
            try await familyRef.delete()
            storedParentColorsRemoveFamily(familyId: familyId)
        } else {
            // Otherwise, remove only this member
            try await familyRef.setData([
                "members": FieldValue.arrayRemove([profile.id]),
                "updatedAt": FieldValue.serverTimestamp()
            ], merge: true)
            storedParentColorsRemoveMember(familyId: familyId, parentUid: profile.id)
        }

        try await db.collection(Collection.users).document(profile.id).setData([
            "familyId": FieldValue.delete(),
            "role": FieldValue.delete(),
            "stars": 0,
            "updatedAt": FieldValue.serverTimestamp()
        ], merge: true)
    }

    func deleteAccountData(user profile: UserProfile) async throws {
        guard let familyId = profile.familyId else {
            try await db.collection(Collection.users).document(profile.id).delete()
            return
        }

        let familyRef = db.collection(Collection.families).document(familyId)
        let members = try await fetchFamilyProfiles(familyId: familyId)
        let parentIds = members.filter { $0.role == .parent }.map(\.id)
        let isParentMember = parentIds.contains(profile.id) || profile.role == .parent
        let remainingParents = parentIds.filter { $0 != profile.id }
        let shouldDeleteFamily = isParentMember && remainingParents.isEmpty

        if shouldDeleteFamily {
            try await deleteCollection(familyRef.collection(Collection.chores))
            try await deleteCollection(familyRef.collection(Collection.rewards))
            try await deleteCollection(familyRef.collection(Collection.invites))
            try await deleteCollection(familyRef.collection(Collection.submissions))
            try await deleteCollection(familyRef.collection(Collection.history))
            try await familyRef.delete()
            try await db.collection(Collection.users).document(profile.id).delete()
            storedParentColorsRemoveFamily(familyId: familyId)
            return
        }

        try await familyRef.setData([
            "members": FieldValue.arrayRemove([profile.id]),
            "updatedAt": FieldValue.serverTimestamp()
        ], merge: true)
        storedParentColorsRemoveMember(familyId: familyId, parentUid: profile.id)

        if !remainingParents.isEmpty {
            let familySnap = try await familyRef.getDocument()
            if let ownerId = familySnap.data()?["ownerId"] as? String, ownerId == profile.id {
                try await familyRef.setData([
                    "ownerId": remainingParents[0],
                    "updatedAt": FieldValue.serverTimestamp()
                ], merge: true)
            }
        }

        if !profile.id.isEmpty {
            let choresSnap = try await familyRef.collection(Collection.chores).getDocuments()
            for doc in choresSnap.documents {
                let assigned = doc.data()["assignedTo"] as? [String] ?? []
                let filtered = assigned.filter { $0 != profile.id }
                if filtered.count != assigned.count {
                    try await doc.reference.setData([
                        "assignedTo": filtered,
                        "updatedAt": FieldValue.serverTimestamp()
                    ], merge: true)
                }
            }
        }

        let submissionsRef = familyRef.collection(Collection.submissions)
        let submissionsSnap = try await submissionsRef.whereField("kidUid", isEqualTo: profile.id).getDocuments()
        for doc in submissionsSnap.documents {
            try await doc.reference.delete()
        }

        let reviewerSnap = try await submissionsRef.whereField("reviewerUid", isEqualTo: profile.id).getDocuments()
        for doc in reviewerSnap.documents {
            try await doc.reference.setData([
                "reviewerUid": FieldValue.delete(),
                "updatedAt": FieldValue.serverTimestamp()
            ], merge: true)
        }

        let historyRef = familyRef.collection(Collection.history)
        let historyById = try await historyRef.whereField("kidId", isEqualTo: profile.id).getDocuments()
        for doc in historyById.documents {
            try await doc.reference.delete()
        }

        let decidedSnap = try await historyRef.whereField("decidedByUid", isEqualTo: profile.id).getDocuments()
        for doc in decidedSnap.documents {
            try await doc.reference.setData([
                "decidedByUid": FieldValue.delete()
            ], merge: true)
        }

        let reversedSnap = try await historyRef.whereField("reversedByUid", isEqualTo: profile.id).getDocuments()
        for doc in reversedSnap.documents {
            try await doc.reference.setData([
                "reversedByUid": FieldValue.delete()
            ], merge: true)
        }

        try await db.collection(Collection.users).document(profile.id).delete()
    }

    func updateFamilyName(familyId: String, name: String) async throws {
        try await db.collection(Collection.families).document(familyId).setData([
            "name": name,
            "updatedAt": FieldValue.serverTimestamp()
        ], merge: true)
    }

    func updateParentColor(familyId: String, parentUid: String, colorHex: String) async throws {
        let userRef = db.collection(Collection.users).document(parentUid)
        try await userRef.setData([
            "colorHex": colorHex,
            "updatedAt": FieldValue.serverTimestamp()
        ], merge: true)
    }

    func saveKids(_ kids: [Kid], familyId: String) async throws {
        let familyRef = db.collection(Collection.families).document(familyId)
        let usersRef = db.collection(Collection.users)
        let membersSnap = try await usersRef
            .whereField("familyId", isEqualTo: familyId)
            .getDocuments()
        let existingKids = membersSnap.documents.filter { doc in
            (doc.data()["role"] as? String) == UserRole.kid.rawValue
        }
        let existingIds = Set(existingKids.map { $0.documentID })
        let newIds = Set(kids.map { $0.id })
        let toRemove = existingIds.subtracting(newIds)

        let batch = db.batch()
        if !toRemove.isEmpty {
            batch.setData([
                "members": FieldValue.arrayRemove(Array(toRemove)),
                "updatedAt": FieldValue.serverTimestamp()
            ], forDocument: familyRef, merge: true)
            for kidId in toRemove {
                let ref = usersRef.document(kidId)
                batch.setData([
                    "stars": 0,
                    "updatedAt": FieldValue.serverTimestamp()
                ], forDocument: ref, merge: true)
            }
        }

        let unionIds = kids.map(\.id).filter { !$0.isEmpty && existingIds.contains($0) }
        if !unionIds.isEmpty {
            batch.setData([
                "members": FieldValue.arrayUnion(unionIds),
                "updatedAt": FieldValue.serverTimestamp()
            ], forDocument: familyRef, merge: true)
        }

        for kid in kids {
            guard !kid.id.isEmpty else { continue }
            guard existingIds.contains(kid.id) else { continue }
            let ref = usersRef.document(kid.id)
            var data: [String: Any] = [
                "displayName": kid.name,
                "colorHex": kid.colorHex,
                "updatedAt": FieldValue.serverTimestamp()
            ]
            // Never write stars or lifetimeStars via saveKids.
            data.removeValue(forKey: "stars")
            data.removeValue(forKey: "lifetimeStars")
            batch.setData(data, forDocument: ref, merge: true)
        }

        try await batch.commit()
    }

    func saveChores(_ chores: [Chore], familyId: String) async throws {
        let familyRef = db.collection(Collection.families).document(familyId)
        let choresRef = familyRef.collection(Collection.chores)
        let existingDocs = try await choresRef.getDocuments().documents
        let existingIds = Set(existingDocs.map { $0.documentID })
        let newIds = Set(chores.map { $0.id.uuidString })
        let toDelete = existingIds.subtracting(newIds)

        let batch = db.batch()
        for id in toDelete {
            batch.deleteDocument(choresRef.document(id))
        }
        for chore in chores {
            let ref = choresRef.document(chore.id.uuidString)
            let data: [String: Any] = [
                "name": chore.name,
                "assignedTo": chore.assignedTo,
                "dueDate": Timestamp(date: chore.dueDate),
                "rewardStars": chore.rewardStars,
                "punishmentStars": chore.punishmentStars,
                "frequency": chore.frequency.rawValue,
                "icon": chore.icon,
                "paused": chore.paused,
                "updatedAt": FieldValue.serverTimestamp()
            ]
            batch.setData(data, forDocument: ref, merge: true)
        }
        try await batch.commit()
    }

    func saveRewards(_ rewards: [Reward], familyId: String) async throws {
        let familyRef = db.collection(Collection.families).document(familyId)
        let rewardsRef = familyRef.collection(Collection.rewards)
        let existingDocs = try await rewardsRef.getDocuments().documents
        let existingIds = Set(existingDocs.map { $0.documentID })
        let newIds = Set(rewards.map { $0.id.uuidString })
        let toDelete = existingIds.subtracting(newIds)

        let batch = db.batch()
        for id in toDelete {
            batch.deleteDocument(rewardsRef.document(id))
        }
        for reward in rewards {
            let ref = rewardsRef.document(reward.id.uuidString)
            let data: [String: Any] = [
                "name": reward.name,
                "cost": reward.cost,
                "details": reward.details,
                "icon": reward.icon,
                "updatedAt": FieldValue.serverTimestamp()
            ]
            batch.setData(data, forDocument: ref, merge: true)
        }
        try await batch.commit()
    }

    func createSubmission(_ submission: Submission, familyId: String) async throws {
        let familyRef = db.collection(Collection.families).document(familyId)
        let ref = familyRef.collection(Collection.submissions).document(submission.id.uuidString)

        var data: [String: Any] = [
            "type": submission.type.rawValue,
            "kidUid": submission.kidUid,
            "createdAt": Timestamp(date: submission.createdAt),
            "status": submission.status.rawValue,
            "familyId": familyId
        ]

        if let choreId = submission.choreId {
            data["choreId"] = choreId.uuidString
        }
        if let choreName = submission.choreName {
            data["choreName"] = choreName
        }
        if let rewardId = submission.rewardId {
            data["rewardId"] = rewardId.uuidString
        }
        if let rewardName = submission.rewardName {
            data["rewardName"] = rewardName
        }
        if let rewardStars = submission.rewardStars {
            data["rewardStars"] = rewardStars
        }
        if let rewardCost = submission.rewardCost {
            data["rewardCost"] = rewardCost
        }
        if let storagePath = submission.storagePath {
            data["storagePath"] = storagePath
        }
        if let photoURL = submission.photoURL {
            data["photoURL"] = photoURL
        }
        if let reviewedAt = submission.reviewedAt {
            data["reviewedAt"] = Timestamp(date: reviewedAt)
        }
        if let reviewerUid = submission.reviewerUid {
            data["reviewerUid"] = reviewerUid
        }
        if let decisionNote = submission.decisionNote {
            data["decisionNote"] = decisionNote
        }

        try await ref.setData(data, merge: true)
    }

    func addHistoryEntry(_ entry: HistoryEntry, familyId: String) async throws {
        let familyRef = db.collection(Collection.families).document(familyId)
        let ref = familyRef.collection(Collection.history).document(entry.id.uuidString)
        var data: [String: Any] = [
            "type": entry.type.rawValue,
            "kidId": entry.kidId,
            "title": entry.title,
            "icon": entry.icon as Any,
//            "details": entry.details, // Removed as per instructions
            "amount": entry.amount,
            "timestamp": Timestamp(date: entry.timestamp),
            "submissionId": entry.submissionId?.uuidString as Any,
            "choreId": entry.choreId?.uuidString as Any,
            "rewardId": entry.rewardId?.uuidString as Any,
            "photoURL": entry.photoURL as Any,
            "result": entry.result?.rawValue as Any,
            "decidedByUid": entry.decidedByUid as Any,
            "note": entry.note as Any
        ]
        data = data.compactMapValues { $0 }
        try await ref.setData(data, merge: true)
    }

    func fetchHistory(familyId: String) async throws -> [HistoryEntry] {
        let familyRef = db.collection(Collection.families).document(familyId)
        let snap = try await familyRef.collection(Collection.history).order(by: "timestamp", descending: true).getDocuments()

        var entries: [HistoryEntry] = []
        for doc in snap.documents {
            let data = doc.data()
            guard let typeRaw = data["type"] as? String,
                  let type = HistoryType(rawValue: typeRaw) else { continue }
            guard let kidId = data["kidId"] as? String, !kidId.isEmpty else { continue }
            let title = data["title"] as? String ?? ""
            let amount = data["amount"] as? Int ?? 0
            let ts = (data["timestamp"] as? Timestamp)?.dateValue() ?? Date()
            let entryIdSource = (data["entryId"] as? String) ?? doc.documentID
            let entryUUID = UUID(uuidString: entryIdSource) ?? UUID()

            let entry = HistoryEntry(
                id: entryUUID,
                type: type,
                kidId: kidId,
                title: title,
                icon: data["icon"] as? String,
                amount: amount,
                timestamp: ts,
                submissionId: (data["submissionId"] as? String).flatMap(UUID.init(uuidString:)),
                choreId: (data["choreId"] as? String).flatMap(UUID.init(uuidString:)),
                rewardId: (data["rewardId"] as? String).flatMap(UUID.init(uuidString:)),
                photoURL: data["photoURL"] as? String,
                result: (data["result"] as? String).flatMap(SubmissionStatus.init(rawValue:)),
                decidedByUid: data["decidedByUid"] as? String,
                note: data["note"] as? String,
                reversedAt: (data["reversedAt"] as? Timestamp)?.dateValue(),
                reversedByUid: data["reversedByUid"] as? String
            )
            entries.append(entry)
        }
        return entries
    }

    func reverseHistoryEntry(
        familyId: String,
        entryId: UUID,
        kidId: String,
        delta: Int,
        reversedByUid: String?
    ) async throws {
        guard !kidId.isEmpty else {
            throw NSError(domain: "FirebaseFirestoreService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Kid id is required for reversal."])
        }
        let familyRef = db.collection(Collection.families).document(familyId)
        let historyRef = familyRef.collection(Collection.history).document(entryId.uuidString)
        let usersRef = db.collection(Collection.users)
        let kidRef = usersRef.document(kidId)

        let _ = try await db.runTransaction { txn, errorPointer -> Any? in
            do {
                let historySnap = try txn.getDocument(historyRef)
                guard historySnap.exists else {
                    throw NSError(
                        domain: "FirebaseFirestoreService",
                        code: 404,
                        userInfo: [NSLocalizedDescriptionKey: "History entry not found."]
                    )
                }

                if let existing = historySnap.data()?["reversedAt"], !(existing is NSNull) {
                    throw NSError(
                        domain: "FirebaseFirestoreService",
                        code: 409,
                        userInfo: [NSLocalizedDescriptionKey: "History entry already reversed."]
                    )
                }

                let kidSnap = try txn.getDocument(kidRef)
                guard kidSnap.exists else {
                    throw NSError(
                        domain: "FirebaseFirestoreService",
                        code: 404,
                        userInfo: [NSLocalizedDescriptionKey: "Kid entry not found for reversal."]
                    )
                }

                let currentStars = kidSnap.data()?["stars"] as? Int ?? 0
                let newStars = max(0, currentStars + delta)
                txn.updateData([
                    "stars": newStars,
                    "updatedAt": FieldValue.serverTimestamp()
                ], forDocument: kidRef)

                var updates: [String: Any] = [
                    "reversedAt": FieldValue.serverTimestamp(),
                    "kidId": kidRef.documentID
                ]
                if let reversedByUid {
                    updates["reversedByUid"] = reversedByUid
                }

                txn.setData(updates, forDocument: historyRef, merge: true)
            } catch {
                errorPointer?.pointee = error as NSError
            }
            return nil
        }
    }

    func fetchSubmissions(familyId: String) async throws -> [Submission] {
        let familyRef = db.collection(Collection.families).document(familyId)
        let snap = try await familyRef.collection(Collection.submissions)
            .order(by: "createdAt", descending: true)
            .getDocuments()
        return snap.documents.compactMap { doc in
            let data = doc.data()

            let typeRaw = data["type"] as? String ?? SubmissionKind.chore.rawValue
            guard let type = SubmissionKind(rawValue: typeRaw) else { return nil }

            let submissionId = UUID(uuidString: doc.documentID) ?? UUID()
            let kidUid = data["kidUid"] as? String ?? ""
            let createdAt = ((data["createdAt"] as? Timestamp) ?? (data["submittedAt"] as? Timestamp))?.dateValue() ?? Date()
            let statusRaw = data["status"] as? String ?? SubmissionStatus.pending.rawValue
            let status = SubmissionStatus(rawValue: statusRaw) ?? .pending
            let reviewedAt = (data["reviewedAt"] as? Timestamp)?.dateValue()
            let reviewerUid = data["reviewerUid"] as? String
            let decisionNote = data["decisionNote"] as? String

            return Submission(
                id: submissionId,
                type: type,
                kidUid: kidUid,
                createdAt: createdAt,
                choreId: (data["choreId"] as? String).flatMap(UUID.init(uuidString:)),
                choreName: data["choreName"] as? String,
                rewardId: (data["rewardId"] as? String).flatMap(UUID.init(uuidString:)),
                rewardName: data["rewardName"] as? String,
                rewardStars: data["rewardStars"] as? Int,
                rewardCost: data["rewardCost"] as? Int,
                storagePath: data["storagePath"] as? String,
                photoURL: data["photoURL"] as? String,
                status: status,
                reviewedAt: reviewedAt,
                reviewerUid: reviewerUid,
                decisionNote: decisionNote
            )
        }
    }

    func updateSubmissionStatus(familyId: String, submissionId: UUID, status: SubmissionStatus, rejectionReason: String?) async throws {
        guard status != .pending else { return }
#if canImport(FirebaseFunctions)
        let callable = functions.httpsCallable("approveOrRejectSubmission")
        var data: [String: Any] = [
            "familyId": familyId,
            "submissionId": submissionId.uuidString,
            "decision": status.rawValue
        ]
        if let rejectionReason { data["note"] = rejectionReason }
        _ = try await callable.call(data)
#else
        throw NSError(domain: "FirebaseFirestoreService", code: -1, userInfo: [NSLocalizedDescriptionKey: "FirebaseFunctions is not available. Add FirebaseFunctions to the project to review submissions."])
#endif
    }

    func updateKidStars(kidId: String, delta: Int, familyId: String) async throws -> Int {
        let usersRef = db.collection(Collection.users)
        let targetRef = usersRef.document(kidId)

        let applied = try await db.runTransaction { txn, errorPointer -> Any? in
            do {
                let snap = try txn.getDocument(targetRef)
                guard var data = snap.data() else { return 0 }
                guard (data["familyId"] as? String) == familyId,
                      (data["role"] as? String) == UserRole.kid.rawValue else {
                    return 0
                }
                let current = data["stars"] as? Int ?? 0
                let newValue = max(0, current + delta)
                data["stars"] = newValue
                data["updatedAt"] = FieldValue.serverTimestamp()
                txn.setData(data, forDocument: targetRef, merge: true)
                return newValue - current
            } catch {
                errorPointer?.pointee = error as NSError
                return nil
            }
        } as? Int ?? 0

        return applied
    }

    func cancelPendingSubmission(familyId: String, submissionId: UUID, requesterUid: String) async throws {
        let familyRef = db.collection(Collection.families).document(familyId)
        let ref = familyRef.collection(Collection.submissions).document(submissionId.uuidString)
        let snap = try await ref.getDocument()
        guard let data = snap.data() else { throw NSError(domain: "FirebaseFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Submission not found"]) }
        let status = data["status"] as? String ?? SubmissionStatus.pending.rawValue
        let kidUid = data["kidUid"] as? String ?? ""
        guard status == SubmissionStatus.pending.rawValue else {
            throw NSError(domain: "FirebaseFirestoreService", code: 409, userInfo: [NSLocalizedDescriptionKey: "Only pending submissions can be cancelled."])
        }
        guard kidUid == requesterUid else {
            throw NSError(domain: "FirebaseFirestoreService", code: 403, userInfo: [NSLocalizedDescriptionKey: "Not authorized to cancel this submission."])
        }
        try await ref.delete()
    }

    // MARK: - Private Helpers

    private func deleteCollection(_ collection: CollectionReference, batchSize: Int = 50) async throws {
        let docs = try await collection.limit(to: batchSize).getDocuments().documents
        if docs.isEmpty { return }
        let batch = db.batch()
        for doc in docs {
            batch.deleteDocument(doc.reference)
        }
        try await batch.commit()
        if docs.count >= batchSize {
            // Continue deleting if more documents remain
            try await deleteCollection(collection, batchSize: batchSize)
        }
    }

    private func decodeUserProfile(id: String, data: [String: Any]) throws -> UserProfile {
        let displayName = data["displayName"] as? String ?? ""
        let roleRaw = data["role"] as? String
        let familyId = data["familyId"] as? String
        let colorHex = data["colorHex"] as? String
        let stars = data["stars"] as? Int
        let lifetimeStars = data["lifetimeStars"] as? Int
        let createdAt = (data["createdAt"] as? Timestamp)?.dateValue()
        let role = roleRaw.flatMap(UserRole.init(rawValue:))
        return UserProfile(
            id: id,
            displayName: displayName,
            role: role,
            familyId: familyId,
            colorHex: colorHex,
            stars: stars,
            lifetimeStars: lifetimeStars,
            createdAt: createdAt
        )
    }

    private func decodeFamily(id: String, data: [String: Any]) throws -> Family {
        let name = data["name"] as? String ?? "Family"
        let ownerId = data["ownerId"] as? String ?? ""
        let inviteCode = data["inviteCode"] as? String ?? ""
        let members = data["members"] as? [String] ?? []
        let createdAt = (data["createdAt"] as? Timestamp)?.dateValue()
        return Family(id: id, name: name, ownerId: ownerId, inviteCode: inviteCode, members: members, createdAt: createdAt)
    }

    private func fetchFamilyProfiles(familyId: String) async throws -> [UserProfile] {
        let usersRef = db.collection(Collection.users)
        let snapshot = try await usersRef
            .whereField("familyId", isEqualTo: familyId)
            .getDocuments()
        let profiles = snapshot.documents.compactMap { document in
            do {
                return try decodeUserProfile(id: document.documentID, data: document.data())
            } catch {
                return nil
            }
        }
        return profiles
    }

    private func buildKids(from profiles: [UserProfile]) -> [Kid] {
        let kids: [Kid] = profiles.compactMap { profile in
            guard profile.role == .kid else { return nil }
            let trimmedName = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmedName.isEmpty ? "Kid" : trimmedName
            let colorHex = profile.colorHex ?? Kid.defaultColorHex
            let stars = profile.stars ?? 0
            let lifetimeStars = profile.lifetimeStars ?? stars
            return Kid(id: profile.id, name: name, colorHex: colorHex, stars: stars, lifetimeStars: lifetimeStars)
        }
        return kids.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func buildParents(from profiles: [UserProfile]) -> [Parent] {
        let parents: [Parent] = profiles.compactMap { profile in
            guard profile.role == .parent else { return nil }
            let trimmedName = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmedName.isEmpty ? "Parent" : trimmedName
            let colorHex = profile.colorHex ?? Parent.defaultColorHex
            return Parent(id: profile.id, name: name, colorHex: colorHex)
        }
        return parents.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func fetchChores(familyId: String) async throws -> [Chore] {
        let snapshot = try await db.collection(Collection.families).document(familyId).collection(Collection.chores).getDocuments()
        return snapshot.documents.compactMap { document in
            do {
                let data = document.data()
                return try decodeChore(id: document.documentID, data: data)
            } catch {
                return nil
            }
        }
    }

    private func fetchRewards(familyId: String) async throws -> [Reward] {
        let snapshot = try await db.collection(Collection.families).document(familyId).collection(Collection.rewards).getDocuments()
        return snapshot.documents.compactMap { document in
            do {
                let data = document.data()
                return try decodeReward(id: document.documentID, data: data)
            } catch {
                return nil
            }
        }
    }

    private func decodeKid(id: String, data: [String: Any]) throws -> Kid {
        let name = data["displayName"] as? String ?? data["name"] as? String ?? ""
        let colorHex = data["colorHex"] as? String ?? Kid.defaultColorHex
        let stars = data["stars"] as? Int ?? 0
        let lifetimeStars = data["lifetimeStars"] as? Int
        return Kid(id: id, name: name, colorHex: colorHex, stars: stars, lifetimeStars: lifetimeStars ?? stars)
    }

    private func decodeChore(id: String, data: [String: Any]) throws -> Chore {
        let name = data["name"] as? String ?? ""
        let assignedTo = data["assignedTo"] as? [String] ?? []
        let dueTimestamp = data["dueDate"] as? Timestamp
        let dueDate = dueTimestamp?.dateValue() ?? Date()
        let rewardStars = data["rewardStars"] as? Int ?? 0
        let punishmentStars = data["punishmentStars"] as? Int ?? 0
        let frequencyRaw = data["frequency"] as? String ?? Chore.Frequency.once.rawValue
        let frequency = Chore.Frequency(rawValue: frequencyRaw) ?? .once
        let paused = data["paused"] as? Bool ?? false
        let icon = data["icon"] as? String ?? "🧹"
        return Chore(id: UUID(uuidString: id) ?? UUID(), name: name, assignedTo: assignedTo, dueDate: dueDate, rewardStars: rewardStars, punishmentStars: punishmentStars, frequency: frequency, paused: paused, icon: icon)
    }

    private func decodeReward(id: String, data: [String: Any]) throws -> Reward {
        let name = data["name"] as? String ?? ""
        let cost = data["cost"] as? Int ?? 0
        let details = data["details"] as? String ?? ""
        let icon = data["icon"] as? String ?? "🎁"
        return Reward(id: UUID(uuidString: id) ?? UUID(), name: name, cost: cost, details: details, icon: icon)
    }

    private func generateInviteCode(length: Int = 6) -> String {
        let characters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String((0..<length).compactMap { _ in characters.randomElement() })
    }

    private func randomParentColorHex() -> String {
        // A small, friendly palette
        let palette = ["#4F46E5", "#EF4444", "#10B981", "#F59E0B", "#3B82F6", "#8B5CF6", "#EC4899"]
        return palette.randomElement() ?? "#4F46E5"
    }
    
    private func storedParentColorsRemoveFamily(familyId: String) {
        // Placeholder for syncing with backend if needed
    }
    
    private func storedParentColorsRemoveMember(familyId: String, parentUid: String) {
        // Placeholder for syncing with backend if needed
    }
}
#endif

// Make MockFirestoreService always available so previews/tests can use it even when FirebaseFirestore is present.
final class MockFirestoreService: FirestoreService {
    static let shared = MockFirestoreService()

    private init() {}

    private var storedProfiles: [String: UserProfile] = [:]
    private var storedFamilies: [String: Family] = [:]
    private var storedFamilyData: [String: FamilyDataSnapshot] = [:]
    private var storedInvitesByCode: [String: FamilyInvite] = [:]
    private var storedSubmissionsByFamily: [String: [Submission]] = [:]
    private var storedHistoryByFamily: [String: [HistoryEntry]] = [:]
    private var reversedHistoryEntryIdsByFamily: [String: Set<UUID>] = [:]
    private var storedAPNSTokensByUser: [String: Set<String>] = [:]
    private var recordedChoreNotifications: [(familyId: String, choreId: UUID, addedKidIds: [String])] = []

    func fetchUserProfile(uid: String) async throws -> UserProfile? {
        storedProfiles[uid]
    }

    func saveUserProfile(_ profile: UserProfile) async throws {
        var updated = profile
        if let existing = storedProfiles[profile.id] {
            if updated.colorHex == nil { updated.colorHex = existing.colorHex }
            if updated.stars == nil { updated.stars = existing.stars }
            if updated.lifetimeStars == nil { updated.lifetimeStars = existing.lifetimeStars }
        }
        if updated.role == .parent {
            updated.lifetimeStars = nil
        }
        storedProfiles[profile.id] = updated
    }

    func addAPNSToken(_ token: String, forUserId userId: String) async throws {
        var set = storedAPNSTokensByUser[userId] ?? []
        set.insert(token)
        storedAPNSTokensByUser[userId] = set
    }

    func removeAPNSToken(_ token: String, forUserId userId: String) async throws {
        var set = storedAPNSTokensByUser[userId] ?? []
        set.remove(token)
        storedAPNSTokensByUser[userId] = set
    }

    func sendChoreAssignmentNotifications(familyId: String, choreId: UUID, addedKidIds: [String]) async throws {
        recordedChoreNotifications.append((familyId, choreId, addedKidIds))
    }

    func createFamily(named name: String, owner profile: UserProfile) async throws -> Family {
        let id = UUID().uuidString
        let family = Family(id: id, name: name, ownerId: profile.id, inviteCode: "", members: [profile.id], createdAt: Date())
        storedFamilies[id] = family
        storedFamilyData[id] = FamilyDataSnapshot(family: family, kids: [], chores: [], rewards: [])
        var updatedProfile = profile
        updatedProfile.familyId = id
        updatedProfile.role = .parent
        if updatedProfile.colorHex == nil {
            updatedProfile.colorHex = randomParentColorHex()
        }
        storedProfiles[profile.id] = updatedProfile
        return family
    }

    func createInvite(familyId: String, role: UserRole, maxUses: Int?) async throws -> FamilyInvite {
        guard storedFamilies[familyId] != nil else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Family not found."])
        }
        // Enforce a maximum of 4 invites per family by deleting the oldest if needed
        let invitesForFamily = storedInvitesByCode.values.filter { $0.familyId == familyId }
        if invitesForFamily.count >= 4 {
            if let oldest = invitesForFamily.sorted(by: { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }).first {
                // Remove the oldest from the dictionary
                if let keyToRemove = storedInvitesByCode.first(where: { $0.value.id == oldest.id })?.key {
                    storedInvitesByCode.removeValue(forKey: keyToRemove)
                }
            }
        }
        let id = UUID().uuidString
        let code = generateInviteCode(length: 8)
        let invite = FamilyInvite(
            id: id,
            familyId: familyId,
            code: code,
            role: role,
            createdAt: Date(),
            maxUses: maxUses,
            usedCount: 0
        )
        storedInvitesByCode[code] = invite
        return invite
    }

    func joinFamily(withInviteCode code: String, user profile: UserProfile) async throws -> (family: Family, role: UserRole) {
        guard var invite = storedInvitesByCode[code.uppercased()] else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Invite code not found."])
        }
        if let max = invite.maxUses, invite.usedCount >= max { throw NSError(domain: "MockFirestoreService", code: 403, userInfo: [NSLocalizedDescriptionKey: "Invite already used."]) }
        guard let family = storedFamilies[invite.familyId] else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Family not found."])
        }
        invite.usedCount += 1
        storedInvitesByCode[invite.code] = invite

        var updatedProfile = profile
        updatedProfile.familyId = family.id
        updatedProfile.role = invite.role
        if invite.role == .kid {
            updatedProfile.stars = 0
            updatedProfile.lifetimeStars = 0
            if updatedProfile.colorHex == nil { updatedProfile.colorHex = Kid.defaultColorHex }
        }
        if invite.role == .parent {
            updatedProfile.stars = nil
            updatedProfile.lifetimeStars = nil
            if updatedProfile.colorHex == nil { updatedProfile.colorHex = randomParentColorHex() }
        }
        storedProfiles[profile.id] = updatedProfile

        if var storedFamily = storedFamilies[family.id] {
            if !storedFamily.members.contains(profile.id) {
                storedFamily.members.append(profile.id)
            }
            storedFamilies[family.id] = storedFamily
            if var snapshot = storedFamilyData[family.id] {
                snapshot.family = storedFamily
                storedFamilyData[family.id] = snapshot
            }
        }

        return (storedFamilies[family.id] ?? family, invite.role)
    }

    func leaveFamilyAndDeleteIfLastParent(user profile: UserProfile) async throws {
        guard let familyId = profile.familyId else { return }
        let members = storedProfiles.values.filter { $0.familyId == familyId }
        let parentIds = members.filter { $0.role == .parent }.map(\.id)
        let parentCount = parentIds.count
        let leavingRole = profile.role ?? storedProfiles[profile.id]?.role

        if leavingRole == .kid {
            if var family = storedFamilies[familyId] {
                family.members.removeAll { $0 == profile.id }
                storedFamilies[familyId] = family
                if var snapshot = storedFamilyData[familyId] {
                    snapshot.family = family
                    storedFamilyData[familyId] = snapshot
                }
            }
            if var updated = storedProfiles[profile.id] {
                updated.familyId = nil
                updated.role = nil
                updated.stars = 0
                storedProfiles[profile.id] = updated
            }
            return
        }

        if leavingRole == .parent && parentCount <= 1 {
            storedFamilies.removeValue(forKey: familyId)
            storedFamilyData.removeValue(forKey: familyId)
            storedInvitesByCode = storedInvitesByCode.filter { $0.value.familyId != familyId }
        } else {
            if var family = storedFamilies[familyId] {
                family.members.removeAll { $0 == profile.id }
                storedFamilies[familyId] = family
                if var snapshot = storedFamilyData[familyId] {
                    snapshot.family = family
                    storedFamilyData[familyId] = snapshot
                }
            }
        }

        if var updated = storedProfiles[profile.id] {
            updated.familyId = nil
            updated.role = nil
            updated.stars = 0
            storedProfiles[profile.id] = updated
        }
    }

    func deleteAccountData(user profile: UserProfile) async throws {
        guard let familyId = profile.familyId else {
            storedProfiles.removeValue(forKey: profile.id)
            return
        }

        let members = storedProfiles.values.filter { $0.familyId == familyId }
        let parentIds = members.filter { $0.role == .parent }.map(\.id)
        let isParentMember = parentIds.contains(profile.id) || profile.role == .parent
        let remainingParents = parentIds.filter { $0 != profile.id }
        let shouldDeleteFamily = isParentMember && remainingParents.isEmpty

        if shouldDeleteFamily {
            storedFamilies.removeValue(forKey: familyId)
            storedFamilyData.removeValue(forKey: familyId)
            storedInvitesByCode = storedInvitesByCode.filter { $0.value.familyId != familyId }
            storedSubmissionsByFamily.removeValue(forKey: familyId)
            storedHistoryByFamily.removeValue(forKey: familyId)
            reversedHistoryEntryIdsByFamily.removeValue(forKey: familyId)
            storedProfiles.removeValue(forKey: profile.id)
            return
        }

        if var family = storedFamilies[familyId] {
            family.members.removeAll { $0 == profile.id }
            storedFamilies[familyId] = family
            if var snapshot = storedFamilyData[familyId] {
                snapshot.family = family
                storedFamilyData[familyId] = snapshot
            }
        }

        if !remainingParents.isEmpty, var family = storedFamilies[familyId], family.ownerId == profile.id {
            family.ownerId = remainingParents[0]
            storedFamilies[familyId] = family
            if var snapshot = storedFamilyData[familyId] {
                snapshot.family = family
                storedFamilyData[familyId] = snapshot
            }
        }

        if var snapshot = storedFamilyData[familyId] {
            snapshot.kids.removeAll { $0.id == profile.id }
            snapshot.chores = snapshot.chores.map { chore in
                var updated = chore
                updated.assignedTo = chore.assignedTo.filter { $0 != profile.id }
                return updated
            }
            storedFamilyData[familyId] = snapshot
        }

        if var submissions = storedSubmissionsByFamily[familyId] {
            submissions.removeAll { $0.kidUid == profile.id }
            submissions = submissions.map { submission in
                guard submission.reviewerUid == profile.id else { return submission }
                var updated = submission
                updated.reviewerUid = nil
                return updated
            }
            storedSubmissionsByFamily[familyId] = submissions
        }

        if var history = storedHistoryByFamily[familyId] {
            history.removeAll { entry in
                entry.kidId == profile.id
            }
            history = history.map { entry in
                let decidedUid = entry.decidedByUid == profile.id ? nil : entry.decidedByUid
                let reversedUid = entry.reversedByUid == profile.id ? nil : entry.reversedByUid
                if decidedUid == entry.decidedByUid && reversedUid == entry.reversedByUid {
                    return entry
                }
                return HistoryEntry(
                    id: entry.id,
                    type: entry.type,
                    kidId: entry.kidId,
                    title: entry.title,
                    icon: entry.icon,
                    amount: entry.amount,
                    timestamp: entry.timestamp,
                    submissionId: entry.submissionId,
                    photoURL: entry.photoURL,
                    result: entry.result,
                    decidedByUid: decidedUid,
                    note: entry.note,
                    reversedAt: entry.reversedAt,
                    reversedByUid: reversedUid
                )
            }
            storedHistoryByFamily[familyId] = history
        }

        storedProfiles.removeValue(forKey: profile.id)
    }

    func fetchFamilySnapshot(familyId: String) async throws -> FamilyDataSnapshot {
        guard let family = storedFamilies[familyId] else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Family not found."])
        }
        let members = storedProfiles.values.filter { $0.familyId == familyId }
        let parents: [Parent] = members.compactMap { profile in
            guard profile.role == .parent else { return nil }
            let trimmed = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? "Parent" : trimmed
            let hex = profile.colorHex ?? Parent.defaultColorHex
            return Parent(id: profile.id, name: name, colorHex: hex)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let kids: [Kid] = members.compactMap { profile in
            guard profile.role == .kid else { return nil }
            let trimmed = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? "Kid" : trimmed
            let hex = profile.colorHex ?? Kid.defaultColorHex
            let stars = profile.stars ?? 0
            let lifetimeStars = profile.lifetimeStars ?? stars
            return Kid(id: profile.id, name: name, colorHex: hex, stars: stars, lifetimeStars: lifetimeStars)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        if var snapshot = storedFamilyData[familyId] {
            snapshot.family = family
            snapshot.parents = parents
            snapshot.kids = kids
            storedFamilyData[familyId] = snapshot
            return snapshot
        }

        let snapshot = FamilyDataSnapshot(family: family, kids: kids, parents: parents, chores: [], rewards: [])
        storedFamilyData[familyId] = snapshot
        return snapshot
    }

    func fetchLatestInvite(familyId: String, role: UserRole) async throws -> FamilyInvite? {
        let candidates = storedInvitesByCode.values
            .filter { $0.familyId == familyId && $0.role == role }
            .sorted { (a, b) in
                (a.createdAt ?? .distantPast) > (b.createdAt ?? .distantPast)
            }
        return candidates.first
    }

    func fetchUserRoleInFamily(familyId: String, userId: String) async throws -> UserRole? {
        guard let profile = storedProfiles[userId] else { return nil }
        let inProfileFamily = profile.familyId == familyId
        let inFamilyArray = storedFamilies[familyId]?.members.contains(userId) == true
        let isMember = inProfileFamily || inFamilyArray
        guard isMember else { return nil }
        if let role = profile.role { return role }
        let isOwner = storedFamilies[familyId]?.ownerId == userId
        return isOwner ? .parent : nil
    }

    func updateFamilyName(familyId: String, name: String) async throws {
        if var family = storedFamilies[familyId] {
            family.name = name
            storedFamilies[familyId] = family
            if var snapshot = storedFamilyData[familyId] {
                snapshot.family = family
                storedFamilyData[familyId] = snapshot
            }
        } else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Family not found."])
        }
    }

    func updateParentColor(familyId: String, parentUid: String, colorHex: String) async throws {
        if var profile = storedProfiles[parentUid], profile.familyId == familyId {
            profile.colorHex = colorHex
            storedProfiles[parentUid] = profile
        }
    }

    func saveKids(_ kids: [Kid], familyId: String) async throws {
        let existingKids = storedProfiles.values.filter { $0.familyId == familyId && $0.role == .kid }
        let existingIds = Set(existingKids.map(\.id))
        let newIds = Set(kids.map(\.id))
        let toRemove = existingIds.subtracting(newIds)

        for kid in kids {
            guard var profile = storedProfiles[kid.id] else { continue }
            profile.displayName = kid.name
            profile.colorHex = kid.colorHex
            storedProfiles[kid.id] = profile
        }

        for kidId in toRemove {
            if var profile = storedProfiles[kidId] {
                profile.stars = 0
                storedProfiles[kidId] = profile
            }
        }

        if var family = storedFamilies[familyId] {
            family.members.removeAll { toRemove.contains($0) }
            for id in newIds where !family.members.contains(id) {
                family.members.append(id)
            }
            storedFamilies[familyId] = family
            if var snapshot = storedFamilyData[familyId] {
                snapshot.family = family
                snapshot.kids = kids
                storedFamilyData[familyId] = snapshot
            } else {
                storedFamilyData[familyId] = FamilyDataSnapshot(family: family, kids: kids, chores: [], rewards: [])
            }
        }
    }

    func saveChores(_ chores: [Chore], familyId: String) async throws {
        if var snapshot = storedFamilyData[familyId] {
            snapshot.chores = chores
            storedFamilyData[familyId] = snapshot
        } else if let family = storedFamilies[familyId] {
            storedFamilyData[familyId] = FamilyDataSnapshot(family: family, kids: [], chores: chores, rewards: [])
        }
    }

    func saveRewards(_ rewards: [Reward], familyId: String) async throws {
        if var snapshot = storedFamilyData[familyId] {
            snapshot.rewards = rewards
            storedFamilyData[familyId] = snapshot
        } else if let family = storedFamilies[familyId] {
            storedFamilyData[familyId] = FamilyDataSnapshot(family: family, kids: [], chores: [], rewards: rewards)
        }
    }

    func createSubmission(_ submission: Submission, familyId: String) async throws {
        var list = storedSubmissionsByFamily[familyId] ?? []
        list.append(submission)
        storedSubmissionsByFamily[familyId] = list
    }

    func addHistoryEntry(_ entry: HistoryEntry, familyId: String) async throws {
        var list = storedHistoryByFamily[familyId] ?? []
        list.append(entry)
        storedHistoryByFamily[familyId] = list
    }

    func fetchHistory(familyId: String) async throws -> [HistoryEntry] {
        return (storedHistoryByFamily[familyId] ?? []).sorted { $0.timestamp > $1.timestamp }
    }

    func reverseHistoryEntry(
        familyId: String,
        entryId: UUID,
        kidId: String,
        delta: Int,
        reversedByUid: String?
    ) async throws {
        guard var history = storedHistoryByFamily[familyId] else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "History not found for family."])
        }
        guard let entryIndex = history.firstIndex(where: { $0.id == entryId }) else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "History entry not found."])
        }
        let existing = history[entryIndex]
        if let reversedSet = reversedHistoryEntryIdsByFamily[familyId], reversedSet.contains(entryId) {
            throw NSError(domain: "MockFirestoreService", code: 409, userInfo: [NSLocalizedDescriptionKey: "History entry already reversed."])
        }

        guard !kidId.isEmpty,
              var profile = storedProfiles[kidId],
              profile.familyId == familyId else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Kid not found for reversal."])
        }

        let current = profile.stars ?? 0
        profile.stars = max(0, current + delta)
        storedProfiles[kidId] = profile

        var reversedSet = reversedHistoryEntryIdsByFamily[familyId] ?? Set<UUID>()
        reversedSet.insert(entryId)
        reversedHistoryEntryIdsByFamily[familyId] = reversedSet

        let updated = HistoryEntry(
            id: existing.id,
            type: existing.type,
            kidId: kidId,
            title: existing.title,
            icon: existing.icon,
            amount: existing.amount,
            timestamp: existing.timestamp,
            submissionId: existing.submissionId,
            choreId: existing.choreId,
            rewardId: existing.rewardId,
            photoURL: existing.photoURL,
            result: existing.result,
            decidedByUid: existing.decidedByUid,
            note: existing.note,
            reversedAt: Date(),
            reversedByUid: reversedByUid
        )

        history[entryIndex] = updated
        storedHistoryByFamily[familyId] = history
    }

    func fetchSubmissions(familyId: String) async throws -> [Submission] {
        return (storedSubmissionsByFamily[familyId] ?? []).sorted { $0.createdAt > $1.createdAt }
    }

    func updateSubmissionStatus(familyId: String, submissionId: UUID, status: SubmissionStatus, rejectionReason: String?) async throws {
        guard status != .pending else { return }
        var list = storedSubmissionsByFamily[familyId] ?? []
        guard let idx = list.firstIndex(where: { $0.id == submissionId }) else { return }

        var submission = list.remove(at: idx)
        submission.status = status
        submission.reviewedAt = Date()
        submission.decisionNote = rejectionReason
        storedSubmissionsByFamily[familyId] = list

        var history = storedHistoryByFamily[familyId] ?? []

        let now = Date()
        var amount = 0
        let snapshot = storedFamilyData[familyId]
        var entryIcon: String?

        switch submission.type {
        case .chore:
            let stars = submission.rewardStars ?? 0
            if status == .approved {
                amount = try await updateKidStars(kidId: submission.kidUid, delta: stars, familyId: familyId)
            }
            if let choreId = submission.choreId,
               let choreIcon = snapshot?.chores.first(where: { $0.id == choreId })?.icon {
                entryIcon = choreIcon
            } else if let choreName = submission.choreName,
                      let choreIcon = snapshot?.chores.first(where: { $0.name == choreName })?.icon {
                entryIcon = choreIcon
            }
        case .reward:
            let cost = submission.rewardCost ?? 0
            if status == .approved {
                amount = try await updateKidStars(kidId: submission.kidUid, delta: -cost, familyId: familyId)
            }
            if let rewardId = submission.rewardId,
               let rewardIcon = snapshot?.rewards.first(where: { $0.id == rewardId })?.icon {
                entryIcon = rewardIcon
            } else if let rewardName = submission.rewardName,
                      let rewardIcon = snapshot?.rewards.first(where: { $0.name == rewardName })?.icon {
                entryIcon = rewardIcon
            }
        }

        if status == .approved, submission.type == .chore, amount > 0, var profile = storedProfiles[submission.kidUid] {
            let currentLifetime = profile.lifetimeStars ?? 0
            profile.lifetimeStars = currentLifetime + amount
            storedProfiles[submission.kidUid] = profile
        }

        let entry = HistoryEntry(
            type: submission.type == .chore ? .choreCompleted : .rewardRedeemed,
            kidId: submission.kidUid,
            title: submission.displayTitle,
            icon: entryIcon,
            amount: amount,
            timestamp: now,
            submissionId: submission.id,
            choreId: submission.choreId,
            rewardId: submission.rewardId,
            photoURL: submission.photoURL,
            result: status,
            decidedByUid: submission.reviewerUid,
            note: (status == .rejected ? (rejectionReason ?? "Parent declined") : (submission.type == .reward && status == .approved ? "Reward fulfilled" : (submission.type == .chore && status == .approved ? "Approved" : nil)))
        )
        history.append(entry)
        storedHistoryByFamily[familyId] = history
    }

    func updateKidStars(kidId: String, delta: Int, familyId: String) async throws -> Int {
        guard !kidId.isEmpty, var profile = storedProfiles[kidId], profile.familyId == familyId else { return 0 }
        let current = profile.stars ?? 0
        let newValue = max(0, current + delta)
        let applied = newValue - current
        profile.stars = newValue
        storedProfiles[kidId] = profile
        return applied
    }

    func cancelPendingSubmission(familyId: String, submissionId: UUID, requesterUid: String) async throws {
        var list = storedSubmissionsByFamily[familyId] ?? []
        if let idx = list.firstIndex(where: { $0.id == submissionId && $0.status == .pending && $0.kidUid == requesterUid }) {
            list.remove(at: idx)
            storedSubmissionsByFamily[familyId] = list
        } else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Pending submission not found or not owned by requester."])
        }
    }

    private func generateInviteCode(length: Int = 6) -> String {
        let characters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String((0..<length).compactMap { _ in characters.randomElement() })
    }

    private func randomParentColorHex() -> String {
        let palette = ["#4F46E5", "#EF4444", "#10B981", "#F59E0B", "#3B82F6", "#8B5CF6", "#EC4899"]
        return palette.randomElement() ?? "#4F46E5"
    }
}
