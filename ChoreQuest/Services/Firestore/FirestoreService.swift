import Foundation

protocol FirestoreService {
    func fetchUserProfile(uid: String) async throws -> UserProfile?
    func saveUserProfile(_ profile: UserProfile) async throws
    func createFamily(named name: String, owner profile: UserProfile) async throws -> Family
    func createInvite(familyId: String, role: UserRole, maxUses: Int?, expiresAt: Date?) async throws -> FamilyInvite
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
        kidId: String?,
        kidName: String,
        delta: Int,
        reversedByUid: String?,
        reversedByName: String?
    ) async throws
    func updateKidCoins(kidId: String?, kidName: String, delta: Int, familyId: String) async throws -> Int

    func fetchSubmissions(familyId: String) async throws -> [Submission]
    func updateSubmissionStatus(familyId: String, submissionId: UUID, status: SubmissionStatus, reviewer: String?, rejectionReason: String?) async throws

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
        static let members = "members"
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

        if profile.createdAt == nil {
            data["createdAt"] = FieldValue.serverTimestamp()
        }

        let userDocId = currentUid(fallback: profile.id)
        try await db.collection(Collection.users).document(userDocId).setData(data, merge: true)
    }

    func createFamily(named name: String, owner profile: UserProfile) async throws -> Family {
        let ownerUid = currentUid(fallback: profile.id)
        let familyRef = db.collection(Collection.families).document()
        let familyData: [String: Any] = [
            "name": name,
            "ownerId": ownerUid,
            "createdAt": FieldValue.serverTimestamp()
        ]
        try await familyRef.setData(familyData)

        // Persist owner profile family linkage before writing members/{uid},
        // because member writes are authorized via users/{uid}.familyId.
        var ownerProfile = profile
        ownerProfile.familyId = familyRef.documentID
        ownerProfile.role = .parent
        try await saveUserProfile(ownerProfile)

        let memberData: [String: Any] = [
            "role": UserRole.parent.rawValue,
            "displayName": profile.displayName,
            "colorHex": randomParentColorHex(),
            "joinedAt": FieldValue.serverTimestamp(),
            "updatedAt": FieldValue.serverTimestamp()
        ]
        try await familyRef.collection(Collection.members).document(ownerUid).setData(memberData)

        let family = Family(
            id: familyRef.documentID,
            name: name,
            ownerId: ownerUid,
            inviteCode: "",
            createdAt: Date()
        )
        return family
    }

    func createInvite(familyId: String, role: UserRole, maxUses: Int?, expiresAt: Date?) async throws -> FamilyInvite {
        let familyRef = db.collection(Collection.families).document(familyId)
        let invitesRef = familyRef.collection(Collection.invites)
        // Purge expired invites first so they don't count toward the cap
        let nowTs = Timestamp(date: Date())
        let expiredSnap = try await invitesRef.whereField("expiresAt", isLessThan: nowTs).getDocuments()
        for doc in expiredSnap.documents {
            try await doc.reference.delete()
        }
        // Enforce a maximum of 4 invites per family by deleting the oldest if needed
        let existingInvites = try await invitesRef.order(by: "createdAt", descending: false).getDocuments()
        if existingInvites.documents.count >= 4 {
            if let oldest = existingInvites.documents.first {
                try await oldest.reference.delete()
            }
        }
        let inviteRef = invitesRef.document()
        let code = generateInviteCode(length: 8)
        // Determine current user id if available; fallback to empty string
        let createdBy = ""
        var data: [String: Any] = [
            "code": code,
            "role": role.rawValue,
            "createdBy": createdBy,
            "createdAt": FieldValue.serverTimestamp(),
            "usedCount": 0,
            "revoked": false
        ]
        if let maxUses { data["maxUses"] = maxUses }
        if let expiresAt { data["expiresAt"] = Timestamp(date: expiresAt) }
        try await inviteRef.setData(data)
        return FamilyInvite(
            id: inviteRef.documentID,
            familyId: familyId,
            code: code,
            role: role,
            createdBy: createdBy,
            createdAt: Date(),
            expiresAt: expiresAt,
            maxUses: maxUses,
            usedCount: 0,
            revoked: false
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
        let revoked = inviteData["revoked"] as? Bool ?? false
        let usedCount = inviteData["usedCount"] as? Int ?? 0
        let maxUses = inviteData["maxUses"] as? Int
        let expiresAt = (inviteData["expiresAt"] as? Timestamp)?.dateValue()
        if revoked { throw NSError(domain: "FirestoreService", code: 403, userInfo: [NSLocalizedDescriptionKey: "Invite revoked."]) }
        if let expiresAt, expiresAt < Date() {
            // Delete expired invite proactively
            try? await inviteDoc.reference.delete()
            throw NSError(domain: "FirestoreService", code: 403, userInfo: [NSLocalizedDescriptionKey: "Invite expired."])
        }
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
        do {
            try await saveUserProfile(joinedProfile)
        } catch {
            throw NSError(
                domain: "FirestoreService.JoinFamily",
                code: (error as NSError).code,
                userInfo: [NSLocalizedDescriptionKey: "Join failed while updating user profile: \(error.localizedDescription)"]
            )
        }

        // 2) Create/update member and increment invite usage.
        let memberRef = familyRef.collection(Collection.members).document(memberUid)
        var memberData: [String: Any] = [
            "role": role.rawValue,
            "displayName": profile.displayName,
            "updatedAt": FieldValue.serverTimestamp(),
            "joinedAt": FieldValue.serverTimestamp(),
            "createdAt": FieldValue.serverTimestamp()
        ]
        if role == .kid {
            memberData["coins"] = 0
            memberData["colorHex"] = Kid.defaultColorHex
        }
        if role == .parent {
            memberData["colorHex"] = randomParentColorHex()
        }

        let batch = db.batch()
        batch.setData(memberData, forDocument: memberRef, merge: true)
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

        async let kidsTask = fetchKids(familyId: family.id)
        async let parentsTask: [Parent] = fetchParents(familyId: family.id)
        async let choresTask = fetchChores(familyId: family.id)
        async let rewardsTask = fetchRewards(familyId: family.id)

        let kids = try await kidsTask
        let parents = try await parentsTask
        let chores = try await choresTask
        let rewards = try await rewardsTask

        return FamilyDataSnapshot(family: family, kids: kids, parents: parents, chores: chores, rewards: rewards)
    }

    func fetchLatestInvite(familyId: String, role: UserRole) async throws -> FamilyInvite? {
        let invitesRef = db.collection(Collection.families).document(familyId).collection(Collection.invites)
        // Query latest by createdAt desc and filter for role/revoked in client to avoid index issues
        let snap = try await invitesRef.order(by: "createdAt", descending: true).limit(to: 10).getDocuments()
        let now = Date()
        for doc in snap.documents {
            let data = doc.data()
            let roleRaw = data["role"] as? String
            let revoked = data["revoked"] as? Bool ?? false
            let expiresAt = (data["expiresAt"] as? Timestamp)?.dateValue()
            guard roleRaw == role.rawValue, !revoked else { continue }
            if let expiresAt, expiresAt < now { continue }
            // Build FamilyInvite from snapshot
            let code = data["code"] as? String ?? ""
            let createdBy = data["createdBy"] as? String ?? ""
            let createdAt = (data["createdAt"] as? Timestamp)?.dateValue()
            let maxUses = data["maxUses"] as? Int
            let usedCount = data["usedCount"] as? Int ?? 0
            let invite = FamilyInvite(
                id: doc.documentID,
                familyId: familyId,
                code: code,
                role: role,
                createdBy: createdBy,
                createdAt: createdAt,
                expiresAt: expiresAt,
                maxUses: maxUses,
                usedCount: usedCount,
                revoked: revoked
            )
            return invite
        }
        return nil
    }

    func fetchUserRoleInFamily(familyId: String, userId: String) async throws -> UserRole? {
        let familyRef = db.collection(Collection.families).document(familyId)
        let memberDoc = try await familyRef.collection(Collection.members).document(userId).getDocument()
        guard let data = memberDoc.data(), let roleRaw = data["role"] as? String else { return nil }
        return UserRole(rawValue: roleRaw)
    }

    func leaveFamilyAndDeleteIfLastParent(user profile: UserProfile) async throws {
        guard let familyId = profile.familyId else { return }
        let familyRef = db.collection(Collection.families).document(familyId)
        let membersRef = familyRef.collection(Collection.members)

        // Determine the leaving user's role (prefer profile.role, fallback to member doc)
        var leavingRole: UserRole? = profile.role
        if leavingRole == nil {
            let memberDoc = try await membersRef.document(profile.id).getDocument()
            if let data = memberDoc.data(), let roleRaw = data["role"] as? String {
                leavingRole = UserRole(rawValue: roleRaw)
            }
        }

        // Count current parents
        let parentsSnap = try await membersRef
            .whereField("role", isEqualTo: UserRole.parent.rawValue)
            .getDocuments()
        let parentCount = parentsSnap.documents.count

        // If a kid leaves, remove only their membership document
        if leavingRole == .kid {
            // Remove membership
            try await membersRef.document(profile.id).delete()
            return
        }

        // If a parent leaves and they are the last parent, delete the entire family
        if leavingRole == .parent && parentCount <= 1 {
            try await deleteCollection(membersRef)
            try await deleteCollection(familyRef.collection(Collection.chores))
            try await deleteCollection(familyRef.collection(Collection.rewards))
            try await deleteCollection(familyRef.collection(Collection.invites))
            try await familyRef.delete()
            storedParentColorsRemoveFamily(familyId: familyId)
        } else {
            // Otherwise, remove only this member
            try await membersRef.document(profile.id).delete()
            storedParentColorsRemoveMember(familyId: familyId, parentUid: profile.id)
        }
    }

    func deleteAccountData(user profile: UserProfile) async throws {
        guard let familyId = profile.familyId else {
            try await db.collection(Collection.users).document(profile.id).delete()
            return
        }

        let familyRef = db.collection(Collection.families).document(familyId)
        let membersRef = familyRef.collection(Collection.members)
        let memberSnap = try await membersRef.document(profile.id).getDocument()
        let memberRole = (memberSnap.data()?["role"] as? String).flatMap(UserRole.init(rawValue:))

        let parentsSnap = try await membersRef
            .whereField("role", isEqualTo: UserRole.parent.rawValue)
            .getDocuments()
        let parentIds = parentsSnap.documents.map { $0.documentID }
        let isParentMember = parentIds.contains(profile.id) || memberRole == .parent
        let remainingParents = parentIds.filter { $0 != profile.id }
        let shouldDeleteFamily = isParentMember && remainingParents.isEmpty

        if shouldDeleteFamily {
            try await deleteCollection(membersRef)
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

        if memberSnap.exists {
            try await membersRef.document(profile.id).delete()
            storedParentColorsRemoveMember(familyId: familyId, parentUid: profile.id)
        }

        if !remainingParents.isEmpty {
            let familySnap = try await familyRef.getDocument()
            if let ownerId = familySnap.data()?["ownerId"] as? String, ownerId == profile.id {
                try await familyRef.setData([
                    "ownerId": remainingParents[0],
                    "updatedAt": FieldValue.serverTimestamp()
                ], merge: true)
            }
        }

        let normalizedName = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalizedName.isEmpty {
            let normalizedLower = normalizedName.lowercased()
            let choresSnap = try await familyRef.collection(Collection.chores).getDocuments()
            for doc in choresSnap.documents {
                let assigned = doc.data()["assignedTo"] as? [String] ?? []
                let filtered = assigned.filter {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != normalizedLower
                }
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
        var historyDocs: [DocumentSnapshot] = []
        let historyById = try await historyRef.whereField("kidId", isEqualTo: profile.id).getDocuments()
        historyDocs.append(contentsOf: historyById.documents)
        if !normalizedName.isEmpty {
            let historyByName = try await historyRef.whereField("kidName", isEqualTo: normalizedName).getDocuments()
            historyDocs.append(contentsOf: historyByName.documents)
        }
        let uniqueHistory = Dictionary(grouping: historyDocs, by: { $0.documentID })
            .compactMap { $0.value.first }
        for doc in uniqueHistory {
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
        let familyRef = db.collection(Collection.families).document(familyId)
        let memberRef = familyRef.collection(Collection.members).document(parentUid)
        try await memberRef.setData([
            "colorHex": colorHex,
            "updatedAt": FieldValue.serverTimestamp()
        ], merge: true)
    }

    func saveKids(_ kids: [Kid], familyId: String) async throws {
        let familyRef = db.collection(Collection.families).document(familyId)
        let membersRef = familyRef.collection(Collection.members)
        let existingDocs = try await membersRef
            .whereField("role", isEqualTo: UserRole.kid.rawValue)
            .getDocuments()
            .documents
        let existingIds = Set(existingDocs.map { $0.documentID })
        let newIds = Set(kids.map { $0.id })
        let toDelete = existingIds.subtracting(newIds)

        let batch = db.batch()
        // Delete removed kids
        for id in toDelete {
            batch.deleteDocument(membersRef.document(id))
        }
        // Upsert current kids
        for kid in kids {
            guard !kid.id.isEmpty else { continue }
            let ref = membersRef.document(kid.id)
            var data: [String: Any] = [
                "role": UserRole.kid.rawValue,
                "displayName": kid.name,
                "colorHex": kid.colorHex,
                "coins": kid.coins,
                "updatedAt": FieldValue.serverTimestamp()
            ]
            if !existingIds.contains(kid.id) {
                data["createdAt"] = FieldValue.serverTimestamp()
                data["joinedAt"] = FieldValue.serverTimestamp()
            }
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
                "rewardCoins": chore.rewardCoins,
                "punishmentCoins": chore.punishmentCoins,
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
            "kidName": submission.kidName,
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
        if let rewardCoins = submission.rewardCoins {
            data["rewardCoins"] = rewardCoins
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
        if let reviewerName = submission.reviewerName {
            data["reviewerName"] = reviewerName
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
            "kidName": entry.kidName,
            "title": entry.title,
            "icon": entry.icon as Any,
//            "details": entry.details, // Removed as per instructions
            "amount": entry.amount,
            "timestamp": Timestamp(date: entry.timestamp),
            "submissionId": entry.submissionId?.uuidString as Any,
            "photoURL": entry.photoURL as Any,
            "result": entry.result?.rawValue as Any,
            "decidedByUid": entry.decidedByUid as Any,
            "decidedByName": entry.decidedByName as Any,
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
            let kidName = data["kidName"] as? String ?? ""
            let title = data["title"] as? String ?? ""
            let amount = data["amount"] as? Int ?? 0
            let ts = (data["timestamp"] as? Timestamp)?.dateValue() ?? Date()
            let entryIdSource = (data["entryId"] as? String) ?? doc.documentID
            let entryUUID = UUID(uuidString: entryIdSource) ?? UUID()

            let entry = HistoryEntry(
                id: entryUUID,
                type: type,
                kidName: kidName,
                title: title,
                icon: data["icon"] as? String,
                amount: amount,
                timestamp: ts,
                submissionId: (data["submissionId"] as? String).flatMap(UUID.init(uuidString:)),
                photoURL: data["photoURL"] as? String,
                result: (data["result"] as? String).flatMap(SubmissionStatus.init(rawValue:)),
                decidedByUid: data["decidedByUid"] as? String,
                decidedByName: data["decidedByName"] as? String,
                note: data["note"] as? String,
                reversedAt: (data["reversedAt"] as? Timestamp)?.dateValue(),
                reversedByUid: data["reversedByUid"] as? String,
                reversedByName: data["reversedByName"] as? String,
                kidId: data["kidId"] as? String
            )
            entries.append(entry)
        }
        return entries
    }

    func reverseHistoryEntry(
        familyId: String,
        entryId: UUID,
        kidId: String?,
        kidName: String,
        delta: Int,
        reversedByUid: String?,
        reversedByName: String?
    ) async throws {
        let familyRef = db.collection(Collection.families).document(familyId)
        let historyRef = familyRef.collection(Collection.history).document(entryId.uuidString)
        let membersRef = familyRef.collection(Collection.members)

        let kidRef: DocumentReference
        if let kidId, !kidId.isEmpty {
            kidRef = membersRef.document(kidId)
        } else {
            let kidQuery = try await membersRef
                .whereField("role", isEqualTo: UserRole.kid.rawValue)
                .whereField("displayName", isEqualTo: kidName)
                .limit(to: 1)
                .getDocuments()
            guard let kidDoc = kidQuery.documents.first else {
                throw NSError(
                    domain: "FirebaseFirestoreService",
                    code: 404,
                    userInfo: [NSLocalizedDescriptionKey: "Unable to locate kid for reversal."]
                )
            }
            kidRef = kidDoc.reference
        }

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

                txn.updateData([
                    "coins": FieldValue.increment(Int64(delta)),
                    "updatedAt": FieldValue.serverTimestamp()
                ], forDocument: kidRef)

                var updates: [String: Any] = [
                    "reversedAt": FieldValue.serverTimestamp(),
                    "kidId": kidRef.documentID
                ]
                if let reversedByUid {
                    updates["reversedByUid"] = reversedByUid
                }
                if let reversedByName {
                    updates["reversedByName"] = reversedByName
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
            let kidName = data["kidName"] as? String ?? ""
            let createdAt = ((data["createdAt"] as? Timestamp) ?? (data["submittedAt"] as? Timestamp))?.dateValue() ?? Date()
            let statusRaw = data["status"] as? String ?? SubmissionStatus.pending.rawValue
            let status = SubmissionStatus(rawValue: statusRaw) ?? .pending
            let reviewedAt = (data["reviewedAt"] as? Timestamp)?.dateValue()
            let reviewerUid = data["reviewerUid"] as? String
            let reviewerName = data["reviewerName"] as? String
            let decisionNote = data["decisionNote"] as? String

            return Submission(
                id: submissionId,
                type: type,
                kidUid: kidUid,
                kidName: kidName,
                createdAt: createdAt,
                choreId: (data["choreId"] as? String).flatMap(UUID.init(uuidString:)),
                choreName: data["choreName"] as? String,
                rewardId: (data["rewardId"] as? String).flatMap(UUID.init(uuidString:)),
                rewardName: data["rewardName"] as? String,
                rewardCoins: data["rewardCoins"] as? Int,
                rewardCost: data["rewardCost"] as? Int,
                storagePath: data["storagePath"] as? String,
                photoURL: data["photoURL"] as? String,
                status: status,
                reviewedAt: reviewedAt,
                reviewerUid: reviewerUid,
                reviewerName: reviewerName,
                decisionNote: decisionNote
            )
        }
    }

    func updateSubmissionStatus(familyId: String, submissionId: UUID, status: SubmissionStatus, reviewer: String?, rejectionReason: String?) async throws {
        guard status != .pending else { return }
#if canImport(FirebaseFunctions)
        let callable = functions.httpsCallable("approveOrRejectSubmission")
        var data: [String: Any] = [
            "familyId": familyId,
            "submissionId": submissionId.uuidString,
            "decision": status.rawValue
        ]
        if let reviewer { data["reviewerName"] = reviewer }
        if let rejectionReason { data["note"] = rejectionReason }
        _ = try await callable.call(data)
#else
        throw NSError(domain: "FirebaseFirestoreService", code: -1, userInfo: [NSLocalizedDescriptionKey: "FirebaseFunctions is not available. Add FirebaseFunctions to the project to review submissions."])
#endif
    }

    func updateKidCoins(kidId: String?, kidName: String, delta: Int, familyId: String) async throws -> Int {
        let familyRef = db.collection(Collection.families).document(familyId)
        let membersRef = familyRef.collection(Collection.members)
        let targetRef: DocumentReference
        if let kidId, !kidId.isEmpty {
            targetRef = membersRef.document(kidId)
        } else {
            let querySnap = try await membersRef
                .whereField("role", isEqualTo: UserRole.kid.rawValue)
                .whereField("displayName", isEqualTo: kidName)
                .limit(to: 1)
                .getDocuments()
            guard let doc = querySnap.documents.first else { return 0 }
            targetRef = doc.reference
        }

        let applied = try await db.runTransaction { txn, errorPointer -> Any? in
            do {
                let snap = try txn.getDocument(targetRef)
                guard var data = snap.data() else { return 0 }
                let current = data["coins"] as? Int ?? 0
                let newValue = max(0, current + delta)
                data["coins"] = newValue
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
        let createdAt = (data["createdAt"] as? Timestamp)?.dateValue()
        let role = roleRaw.flatMap(UserRole.init(rawValue:))
        return UserProfile(id: id, displayName: displayName, role: role, familyId: familyId, createdAt: createdAt)
    }

    private func decodeFamily(id: String, data: [String: Any]) throws -> Family {
        let name = data["name"] as? String ?? "Family"
        let ownerId = data["ownerId"] as? String ?? ""
        let inviteCode = data["inviteCode"] as? String ?? ""
        let createdAt = (data["createdAt"] as? Timestamp)?.dateValue()
        return Family(id: id, name: name, ownerId: ownerId, inviteCode: inviteCode, createdAt: createdAt)
    }

    private func fetchKids(familyId: String) async throws -> [Kid] {
        let familyRef = db.collection(Collection.families).document(familyId)
        let membersSnap = try await familyRef
            .collection(Collection.members)
            .whereField("role", isEqualTo: UserRole.kid.rawValue)
            .getDocuments()
        let kids = membersSnap.documents.compactMap { document in
            do {
                return try decodeKid(id: document.documentID, data: document.data())
            } catch {
                return nil
            }
        }
        return kids.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func fetchParents(familyId: String) async throws -> [Parent] {
        let familyRef = db.collection(Collection.families).document(familyId)
        let membersSnap = try await familyRef
            .collection(Collection.members)
            .whereField("role", isEqualTo: UserRole.parent.rawValue)
            .getDocuments()

        var parents: [Parent] = []
        for document in membersSnap.documents {
            let data = document.data()
            let uid = document.documentID
            let displayName = (data["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let colorHex = (data["colorHex"] as? String) ?? Parent.defaultColorHex
            if let displayName, !displayName.isEmpty {
                parents.append(Parent(id: uid, name: displayName, colorHex: colorHex))
                continue
            }

            // Fallback to users collection for name if needed
            if let userDoc = try? await db.collection(Collection.users).document(uid).getDocument(),
               let userName = (userDoc.data()? ["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !userName.isEmpty {
                parents.append(Parent(id: uid, name: userName, colorHex: colorHex))
            } else {
                parents.append(Parent(id: uid, name: "Parent", colorHex: colorHex))
            }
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
        let coins = data["coins"] as? Int ?? 0
        return Kid(id: id, name: name, colorHex: colorHex, coins: coins)
    }

    private func decodeChore(id: String, data: [String: Any]) throws -> Chore {
        let name = data["name"] as? String ?? ""
        let assignedTo = data["assignedTo"] as? [String] ?? []
        let dueTimestamp = data["dueDate"] as? Timestamp
        let dueDate = dueTimestamp?.dateValue() ?? Date()
        let rewardCoins = data["rewardCoins"] as? Int ?? 0
        let punishmentCoins = data["punishmentCoins"] as? Int ?? 0
        let frequencyRaw = data["frequency"] as? String ?? Chore.Frequency.once.rawValue
        let frequency = Chore.Frequency(rawValue: frequencyRaw) ?? .once
        let paused = data["paused"] as? Bool ?? false
        let icon = data["icon"] as? String ?? "🧹"
        return Chore(id: UUID(uuidString: id) ?? UUID(), name: name, assignedTo: assignedTo, dueDate: dueDate, rewardCoins: rewardCoins, punishmentCoins: punishmentCoins, frequency: frequency, paused: paused, icon: icon)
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
    private var storedMembersByFamily: [String: [String: UserRole]] = [:]

    private var storedSubmissionsByFamily: [String: [Submission]] = [:]
    private var storedHistoryByFamily: [String: [HistoryEntry]] = [:]
    private var reversedHistoryEntryIdsByFamily: [String: Set<UUID>] = [:]
    private var storedParentColorsByFamily: [String: [String: String]] = [:] // familyId -> (parentUid -> colorHex)

    func fetchUserProfile(uid: String) async throws -> UserProfile? {
        storedProfiles[uid]
    }

    func saveUserProfile(_ profile: UserProfile) async throws {
        storedProfiles[profile.id] = profile
    }

    func createFamily(named name: String, owner profile: UserProfile) async throws -> Family {
        let id = UUID().uuidString
        let family = Family(id: id, name: name, ownerId: profile.id, inviteCode: "", createdAt: Date())
        storedFamilies[id] = family
        storedFamilyData[id] = FamilyDataSnapshot(family: family, kids: [], chores: [], rewards: [])
        storedMembersByFamily[id] = [profile.id: .parent]
        storedParentColorsByFamily[id] = [profile.id: randomParentColorHex()]
        return family
    }

    func createInvite(familyId: String, role: UserRole, maxUses: Int?, expiresAt: Date?) async throws -> FamilyInvite {
        guard storedFamilies[familyId] != nil else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Family not found."])
        }
        // Purge expired invites for this family
        let now = Date()
        for (codeKey, invite) in storedInvitesByCode where invite.familyId == familyId {
            if let exp = invite.expiresAt, exp < now {
                storedInvitesByCode.removeValue(forKey: codeKey)
            }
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
            createdBy: "mock",
            createdAt: Date(),
            expiresAt: expiresAt,
            maxUses: maxUses,
            usedCount: 0,
            revoked: false
        )
        storedInvitesByCode[code] = invite
        return invite
    }

    func joinFamily(withInviteCode code: String, user profile: UserProfile) async throws -> (family: Family, role: UserRole) {
        guard var invite = storedInvitesByCode[code.uppercased()] else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Invite code not found."])
        }
        if invite.revoked { throw NSError(domain: "MockFirestoreService", code: 403, userInfo: [NSLocalizedDescriptionKey: "Invite revoked."]) }
        if let exp = invite.expiresAt, exp < Date() {
            // Delete expired invite proactively
            storedInvitesByCode.removeValue(forKey: invite.code)
            throw NSError(domain: "MockFirestoreService", code: 403, userInfo: [NSLocalizedDescriptionKey: "Invite expired."])
        }
        if let max = invite.maxUses, invite.usedCount >= max { throw NSError(domain: "MockFirestoreService", code: 403, userInfo: [NSLocalizedDescriptionKey: "Invite already used."]) }
        guard let family = storedFamilies[invite.familyId] else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Family not found."])
        }
        invite.usedCount += 1
        storedInvitesByCode[invite.code] = invite

        var members = storedMembersByFamily[family.id] ?? [:]
        members[profile.id] = invite.role
        storedMembersByFamily[family.id] = members

        if invite.role == .parent {
            var colors = storedParentColorsByFamily[family.id] ?? [:]
            if colors[profile.id] == nil { colors[profile.id] = randomParentColorHex() }
            storedParentColorsByFamily[family.id] = colors
        }

        return (family, invite.role)
    }

    func leaveFamilyAndDeleteIfLastParent(user profile: UserProfile) async throws {
        guard let familyId = profile.familyId else { return }
        var members = storedMembersByFamily[familyId] ?? [:]
        let parentCount = members.values.filter { $0 == .parent }.count
        let leavingRole = members[profile.id] ?? profile.role

        // If a kid leaves, remove only their membership and any kid entry in the snapshot
        if leavingRole == .kid {
            members.removeValue(forKey: profile.id)
            storedMembersByFamily[familyId] = members
            if var snapshot = storedFamilyData[familyId] {
                snapshot.kids.removeAll { $0.id == profile.id }
                storedFamilyData[familyId] = snapshot
            }
            return
        }

        // If a parent leaves and they are the last parent, delete the entire family
        if leavingRole == .parent && parentCount <= 1 {
            storedFamilies.removeValue(forKey: familyId)
            storedFamilyData.removeValue(forKey: familyId)
            storedMembersByFamily.removeValue(forKey: familyId)
            storedInvitesByCode = storedInvitesByCode.filter { $0.value.familyId != familyId }
            storedParentColorsByFamily.removeValue(forKey: familyId)
        } else {
            // Otherwise, remove only this member
            members.removeValue(forKey: profile.id)
            storedMembersByFamily[familyId] = members
            storedParentColorsByFamily[familyId]?.removeValue(forKey: profile.id)
        }
    }

    func deleteAccountData(user profile: UserProfile) async throws {
        guard let familyId = profile.familyId else {
            storedProfiles.removeValue(forKey: profile.id)
            return
        }

        let normalizedName = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let members = storedMembersByFamily[familyId] ?? [:]
        let parentIds = members.filter { $0.value == .parent }.map(\.key)
        let isParentMember = parentIds.contains(profile.id) || members[profile.id] == .parent
        let remainingParents = parentIds.filter { $0 != profile.id }
        let shouldDeleteFamily = isParentMember && remainingParents.isEmpty

        if shouldDeleteFamily {
            storedFamilies.removeValue(forKey: familyId)
            storedFamilyData.removeValue(forKey: familyId)
            storedMembersByFamily.removeValue(forKey: familyId)
            storedInvitesByCode = storedInvitesByCode.filter { $0.value.familyId != familyId }
            storedSubmissionsByFamily.removeValue(forKey: familyId)
            storedHistoryByFamily.removeValue(forKey: familyId)
            reversedHistoryEntryIdsByFamily.removeValue(forKey: familyId)
            storedParentColorsByFamily.removeValue(forKey: familyId)
            storedProfiles.removeValue(forKey: profile.id)
            return
        }

        if storedMembersByFamily[familyId]?[profile.id] != nil {
            storedMembersByFamily[familyId]?.removeValue(forKey: profile.id)
            storedParentColorsByFamily[familyId]?.removeValue(forKey: profile.id)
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
            if !normalizedName.isEmpty {
                let normalizedLower = normalizedName.lowercased()
                snapshot.chores = snapshot.chores.map { chore in
                    var updated = chore
                    updated.assignedTo = chore.assignedTo.filter {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != normalizedLower
                    }
                    return updated
                }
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
                entry.kidId == profile.id || (!normalizedName.isEmpty && entry.kidName == normalizedName)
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
                    kidName: entry.kidName,
                    title: entry.title,
                    icon: entry.icon,
                    amount: entry.amount,
                    timestamp: entry.timestamp,
                    submissionId: entry.submissionId,
                    photoURL: entry.photoURL,
                    result: entry.result,
                    decidedByUid: decidedUid,
                    decidedByName: entry.decidedByName,
                    note: entry.note,
                    reversedAt: entry.reversedAt,
                    reversedByUid: reversedUid,
                    reversedByName: entry.reversedByName,
                    kidId: entry.kidId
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
        let memberRoles = storedMembersByFamily[familyId] ?? [:]
        let colors = storedParentColorsByFamily[familyId] ?? [:]
        let parents: [Parent] = memberRoles
            .filter { $0.value == .parent }
            .map { uid, _ in
                let name = storedProfiles[uid]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                let display = (name?.isEmpty == false ? name! : "Parent")
                let hex = colors[uid] ?? Parent.defaultColorHex
                return Parent(id: uid, name: display, colorHex: hex)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        if var snapshot = storedFamilyData[familyId] {
            snapshot.family = family
            snapshot.parents = parents
            storedFamilyData[familyId] = snapshot
            return snapshot
        }

        let snapshot = FamilyDataSnapshot(family: family, kids: [], parents: parents, chores: [], rewards: [])
        storedFamilyData[familyId] = snapshot
        return snapshot
    }

    func fetchLatestInvite(familyId: String, role: UserRole) async throws -> FamilyInvite? {
        let now = Date()
        let candidates = storedInvitesByCode.values
            .filter { $0.familyId == familyId && $0.role == role && !$0.revoked }
            .filter { invite in
                if let exp = invite.expiresAt { return exp >= now } else { return true }
            }
            .sorted { (a, b) in
                (a.createdAt ?? .distantPast) > (b.createdAt ?? .distantPast)
            }
        return candidates.first
    }

    func fetchUserRoleInFamily(familyId: String, userId: String) async throws -> UserRole? {
        return storedMembersByFamily[familyId]?[userId]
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
        var colors = storedParentColorsByFamily[familyId] ?? [:]
        colors[parentUid] = colorHex
        storedParentColorsByFamily[familyId] = colors
    }

    func saveKids(_ kids: [Kid], familyId: String) async throws {
        if var snapshot = storedFamilyData[familyId] {
            snapshot.kids = kids
            storedFamilyData[familyId] = snapshot
        } else if let family = storedFamilies[familyId] {
            storedFamilyData[familyId] = FamilyDataSnapshot(family: family, kids: kids, chores: [], rewards: [])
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
        kidId: String?,
        kidName: String,
        delta: Int,
        reversedByUid: String?,
        reversedByName: String?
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

        guard var snapshot = storedFamilyData[familyId] else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Family snapshot not found."])
        }

        let resolvedKidId: String?
        if let kidId, !kidId.isEmpty {
            resolvedKidId = kidId
        } else {
            resolvedKidId = snapshot.kids.first(where: { $0.name == kidName })?.id
        }

        guard let finalKidId = resolvedKidId,
              let kidIndex = snapshot.kids.firstIndex(where: { $0.id == finalKidId }) else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Kid not found for reversal."])
        }

        var kid = snapshot.kids[kidIndex]
        kid.coins = max(0, kid.coins + delta)
        snapshot.kids[kidIndex] = kid
        storedFamilyData[familyId] = snapshot

        var reversedSet = reversedHistoryEntryIdsByFamily[familyId] ?? Set<UUID>()
        reversedSet.insert(entryId)
        reversedHistoryEntryIdsByFamily[familyId] = reversedSet

        let updated = HistoryEntry(
            id: existing.id,
            type: existing.type,
            kidName: existing.kidName,
            title: existing.title,
            icon: existing.icon,
            amount: existing.amount,
            timestamp: existing.timestamp,
            submissionId: existing.submissionId,
            photoURL: existing.photoURL,
            result: existing.result,
            decidedByUid: existing.decidedByUid,
            decidedByName: existing.decidedByName,
            note: existing.note,
            reversedAt: Date(),
            reversedByUid: reversedByUid,
            reversedByName: reversedByName,
            kidId: finalKidId
        )

        history[entryIndex] = updated
        storedHistoryByFamily[familyId] = history
    }

    func fetchSubmissions(familyId: String) async throws -> [Submission] {
        return (storedSubmissionsByFamily[familyId] ?? []).sorted { $0.createdAt > $1.createdAt }
    }

    func updateSubmissionStatus(familyId: String, submissionId: UUID, status: SubmissionStatus, reviewer: String?, rejectionReason: String?) async throws {
        guard status != .pending else { return }
        var list = storedSubmissionsByFamily[familyId] ?? []
        guard let idx = list.firstIndex(where: { $0.id == submissionId }) else { return }

        var submission = list.remove(at: idx)
        submission.status = status
        submission.reviewedAt = Date()
        submission.reviewerName = reviewer
        submission.decisionNote = rejectionReason
        storedSubmissionsByFamily[familyId] = list

        var history = storedHistoryByFamily[familyId] ?? []

        let now = Date()
        var amount = 0
        let snapshot = storedFamilyData[familyId]
        var entryIcon: String?

        switch submission.type {
        case .chore:
            let coins = submission.rewardCoins ?? 0
            if status == .approved {
                amount = try await updateKidCoins(kidId: submission.kidUid, kidName: submission.kidName, delta: coins, familyId: familyId)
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
                amount = try await updateKidCoins(kidId: submission.kidUid, kidName: submission.kidName, delta: -cost, familyId: familyId)
            }
            if let rewardId = submission.rewardId,
               let rewardIcon = snapshot?.rewards.first(where: { $0.id == rewardId })?.icon {
                entryIcon = rewardIcon
            } else if let rewardName = submission.rewardName,
                      let rewardIcon = snapshot?.rewards.first(where: { $0.name == rewardName })?.icon {
                entryIcon = rewardIcon
            }
        }

        let entry = HistoryEntry(
            type: submission.type == .chore ? .choreCompleted : .rewardRedeemed,
            kidName: submission.kidName,
            title: submission.displayTitle,
            icon: entryIcon,
            amount: amount,
            timestamp: now,
            submissionId: submission.id,
            photoURL: submission.photoURL,
            result: status,
            decidedByName: reviewer,
            note: (status == .rejected ? (rejectionReason ?? "Parent declined") : (submission.type == .reward && status == .approved ? "Reward fulfilled" : (submission.type == .chore && status == .approved ? "Approved by \(reviewer ?? "Parent")" : nil)))
        )
        history.append(entry)
        storedHistoryByFamily[familyId] = history
    }

    func updateKidCoins(kidId: String?, kidName: String, delta: Int, familyId: String) async throws -> Int {
        guard var snapshot = storedFamilyData[familyId] else { return 0 }
        let targetIndex: Int?
        if let kidId, let idx = snapshot.kids.firstIndex(where: { $0.id == kidId }) {
            targetIndex = idx
        } else {
            targetIndex = snapshot.kids.firstIndex(where: { $0.name == kidName })
        }
        guard let idx = targetIndex else { return 0 }
        var kid = snapshot.kids[idx]
        let current = kid.coins
        let newValue = max(0, current + delta)
        let applied = newValue - current
        kid.coins = newValue
        snapshot.kids[idx] = kid
        storedFamilyData[familyId] = snapshot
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

