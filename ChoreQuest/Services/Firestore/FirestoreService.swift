import CryptoKit
import Foundation
import OSLog

private let mockGiftBitReplenishThresholdMinor = 10_000
private let mockGiftBitReplenishAmountMinor = 25_000
private let mockGiftBitMaximumAvailableFundsMinor = 35_000
private let firestoreWalletLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "ChoreQuest",
    category: "WalletFirestore"
)

struct OverdueChorePenaltyProcessingResult {
    let didProcess: Bool
    let appliedPenalty: Int
    let resolvedDueDate: Date?
}

private let overduePenaltyHistoryEntryDateFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()

private func deterministicUUID(from source: String) -> UUID {
    let digest = SHA256.hash(data: Data(source.utf8))
    var bytes = Array(digest.prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x50
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    return UUID(uuid: (
        bytes[0], bytes[1], bytes[2], bytes[3],
        bytes[4], bytes[5], bytes[6], bytes[7],
        bytes[8], bytes[9], bytes[10], bytes[11],
        bytes[12], bytes[13], bytes[14], bytes[15]
    ))
}

private func overduePenaltyHistoryEntryId(choreId: UUID, kidId: String, dueDate: Date) -> UUID {
    deterministicUUID(
        from: [
            "overduePenalty",
            choreId.uuidString.lowercased(),
            kidId,
            overduePenaltyHistoryEntryDateFormatter.string(from: dueDate)
        ].joined(separator: "|")
    )
}

private func overduePenaltyHistoryNote(for dueDate: Date) -> String {
    let dueText = DateFormatter.localizedString(from: dueDate, dateStyle: .medium, timeStyle: .none)
    return "Missed due on \(dueText)"
}

private func dueDate(for userId: String, in assignees: [ChoreAssignee]) -> Date? {
    assignees.first(where: { $0.userId == userId })?.dueDate
}

private func replacingDueDate(
    for userId: String,
    in assignees: [ChoreAssignee],
    with updatedDueDate: Date?
) -> [ChoreAssignee] {
    assignees.compactMap { assignee in
        guard assignee.userId == userId else { return assignee }
        guard let updatedDueDate else { return nil }
        return ChoreAssignee(userId: assignee.userId, dueDate: updatedDueDate)
    }
}

private func choreSubmissionConflictError(domain: String, message: String) -> NSError {
    NSError(
        domain: domain,
        code: 409,
        userInfo: [NSLocalizedDescriptionKey: message]
    )
}

private func validateChoreSubmission(
    _ submission: Submission,
    currentChore: Chore?,
    existingSubmissions: [Submission],
    domain: String
) throws {
    guard submission.type == .chore else { return }

    guard let choreId = submission.choreId,
          !submission.kidUid.isEmpty else {
        throw choreSubmissionConflictError(domain: domain, message: ChoreSubmissionMessages.noLongerAssigned)
    }

    let duplicatePendingSubmissionExists = existingSubmissions.contains {
        $0.id != submission.id &&
        $0.type == .chore &&
        $0.status == .pending &&
        $0.kidUid == submission.kidUid &&
        $0.choreId == choreId
    }
    guard !duplicatePendingSubmissionExists else {
        throw choreSubmissionConflictError(domain: domain, message: ChoreSubmissionMessages.duplicatePending)
    }

    guard let currentChore,
          currentChore.isAssigned(to: submission.kidUid),
          let currentDueDate = currentChore.dueDate(for: submission.kidUid) else {
        throw choreSubmissionConflictError(domain: domain, message: ChoreSubmissionMessages.noLongerAssigned)
    }

    guard let submittedDueDate = submission.assignmentDueDate,
          submittedDueDate == currentDueDate else {
        throw choreSubmissionConflictError(domain: domain, message: ChoreSubmissionMessages.overdueMoved)
    }

    guard currentChore.isSubmissionOpen(for: currentDueDate, on: submission.createdAt) else {
        throw choreSubmissionConflictError(domain: domain, message: ChoreSubmissionMessages.overdueMoved)
    }
}

protocol FirestoreService {
    func fetchUserProfile(uid: String) async throws -> UserProfile?
    func saveUserProfile(_ profile: UserProfile) async throws
    func submitFeedback(message: String, userId: String) async throws
    func addAPNSToken(_ token: String, forUserId userId: String) async throws
    func removeAPNSToken(_ token: String, forUserId userId: String) async throws
    func sendChoreAssignmentNotifications(familyId: String, choreId: UUID, addedKidIds: [String]) async throws
    func createFamily(named name: String, owner profile: UserProfile) async throws -> Family
    func createInvite(familyId: String, role: UserRole, maxUses: Int?) async throws -> FamilyInvite
    func joinFamily(withInviteCode code: String, user profile: UserProfile) async throws -> (family: Family, role: UserRole)
    func fetchFamilySnapshot(familyId: String) async throws -> FamilyDataSnapshot
    func fetchFamilyWalletSnapshot(familyId: String) async throws -> FamilyWalletSnapshot
    func fetchWalletTopUpRecord(familyId: String, topUpId: String) async throws -> WalletTopUpRecord?
    func fetchPredefinedChores() async throws -> [PredefinedChoreTemplate]
    func fetchBonusValues() async throws -> ChoreBonusValues
    func fetchGiftCardCatalog(currencyCode: String) async throws -> [GiftCardCatalogItem]
    func fetchGiftCardVaultItems(familyId: String, userId: String, role: UserRole) async throws -> [GiftCardVaultItem]
    func fetchUserRoleInFamily(familyId: String, userId: String) async throws -> UserRole?

    func updateFamilyName(familyId: String, name: String) async throws
    func updateParentColor(familyId: String, parentUid: String, colorHex: String) async throws
    func adjustFamilyWallet(familyId: String, amountMinor: Int, note: String?) async throws -> FamilyWallet
    func createWalletPaymentMethodsSession(familyId: String, parentUid: String) async throws -> WalletPaymentMethodsSession
    func createWalletPaymentMethodSetupIntent(familyId: String, parentUid: String) async throws -> WalletPaymentMethodSetupIntentSession
    func createWalletTopUpCheckoutSession(familyId: String, parentUid: String, amountMinor: Int) async throws -> WalletTopUpCheckoutSession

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
    func processOverdueChorePenalty(
        familyId: String,
        choreId: UUID,
        kidId: String,
        expectedDueDate: Date,
        rescheduledDueDate: Date?
    ) async throws -> OverdueChorePenaltyProcessingResult
    func updateKidStars(kidId: String, delta: Int, familyId: String) async throws -> Int

    func fetchSubmissions(familyId: String) async throws -> [Submission]
    func updateSubmissionStatus(
        familyId: String,
        submissionId: UUID,
        status: SubmissionStatus,
        rejectionReason: String?,
        giftCardFulfillment: GiftCardFulfillment?
    ) async throws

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
        static let appConfig = "appConfig"
        static let users = "users"
        static let accountRequests = "accountRequests"
        static let feedback = "feedback"
        static let families = "families"
        static let chores = "chores"
        static let rewards = "rewards"
        static let invites = "invites"
        static let submissions = "submissions"
        static let submissionReviewRequests = "submissionReviewRequests"
        static let walletRequests = "walletRequests"
        static let history = "history"
        static let wallet = "wallet"
        static let walletLedger = "walletLedger"
        static let walletTopUps = "walletTopUps"
        static let giftCardVault = "giftCardVault"
    }

    private let db = Firestore.firestore()
#if canImport(FirebaseFunctions)
    private let functions = Functions.functions(region: "us-east1")
#endif

    private enum SubmissionReviewRequestStatus: String {
        case pending
        case completed
        case failed
    }

    private enum WalletRequestType: String {
        case paymentMethodsSession
        case paymentMethodSetupIntent
        case topUpCheckoutSession
        case adjustment
    }

    private enum WalletRequestStatus: String {
        case pending
        case completed
        case failed
    }

    private enum AccountRequestAction: String {
        case leaveFamily
        case deleteAccount
        case joinFamily
    }

    private enum AccountRequestStatus: String {
        case pending
        case completed
        case failed
    }

    private func currentUid(fallback: String) -> String {
#if canImport(FirebaseAuth)
        return Auth.auth().currentUser?.uid ?? fallback
#else
        return fallback
#endif
    }

    private func makeSubmissionReviewRequestData(
        reviewerUid: String,
        submissionId: UUID,
        status: SubmissionStatus,
        rejectionReason: String?,
        giftCardFulfillment: GiftCardFulfillment?
    ) -> [String: Any] {
        var data: [String: Any] = [
            "requesterUid": reviewerUid,
            "submissionId": submissionId.uuidString,
            "decision": status.rawValue,
            "status": SubmissionReviewRequestStatus.pending.rawValue,
            "createdAt": FieldValue.serverTimestamp()
        ]
        if let rejectionReason {
            data["note"] = rejectionReason
        }
        if let giftCardFulfillment {
            let sanitized = giftCardFulfillment.sanitized
            var payload: [String: Any] = [:]
            if !sanitized.claimURL.isEmpty { payload["claimURL"] = sanitized.claimURL }
            if !sanitized.code.isEmpty { payload["code"] = sanitized.code }
            if !sanitized.pin.isEmpty { payload["pin"] = sanitized.pin }
            if !sanitized.note.isEmpty { payload["note"] = sanitized.note }
            if let providerMetadata = sanitized.providerMetadata, !providerMetadata.isEmpty {
                payload["providerMetadata"] = providerMetadata
            }
            if !payload.isEmpty {
                data["giftCardFulfillment"] = payload
            }
        }
        return data
    }

    private func waitForSubmissionReviewRequestCompletion(
        requestRef: DocumentReference,
        timeoutNanoseconds: UInt64 = 45_000_000_000
    ) async throws {
        let sleepInterval: UInt64 = 250_000_000
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds

        while true {
            let snapshot = try await requestRef.getDocument()
            let data = snapshot.data() ?? [:]
            let statusRaw = data["status"] as? String ?? SubmissionReviewRequestStatus.pending.rawValue
            switch SubmissionReviewRequestStatus(rawValue: statusRaw) ?? .pending {
            case .completed:
                return
            case .failed:
                let message = (data["errorMessage"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                throw NSError(
                    domain: "FirebaseFirestoreService",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: message?.isEmpty == false ? message! : "Unable to review submission."]
                )
            case .pending:
                break
            }

            if DispatchTime.now().uptimeNanoseconds >= deadline {
                throw NSError(
                    domain: "FirebaseFirestoreService",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Submission review is still processing. Refresh and try again in a moment."]
                )
            }

            try await Task.sleep(nanoseconds: sleepInterval)
        }
    }

    private func makeWalletRequestData(
        requesterUid: String,
        parentUid: String,
        requestType: WalletRequestType,
        amountMinor: Int? = nil,
        note: String? = nil
    ) -> [String: Any] {
        var data: [String: Any] = [
            "requesterUid": requesterUid,
            "parentUid": parentUid,
            "requestType": requestType.rawValue,
            "status": WalletRequestStatus.pending.rawValue,
            "createdAt": FieldValue.serverTimestamp()
        ]
        if let amountMinor {
            data["amountMinor"] = amountMinor
        }
        if let note, !note.isEmpty {
            data["note"] = note
        }
        return data
    }

    private func waitForWalletRequestCompletion(
        requestRef: DocumentReference,
        timeoutNanoseconds: UInt64 = 45_000_000_000
    ) async throws -> [String: Any] {
        let sleepInterval: UInt64 = 250_000_000
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds

        while true {
            let snapshot = try await requestRef.getDocument()
            let data = snapshot.data() ?? [:]
            let statusRaw = data["status"] as? String ?? WalletRequestStatus.pending.rawValue
            switch WalletRequestStatus(rawValue: statusRaw) ?? .pending {
            case .completed:
                guard let result = data["result"] as? [String: Any] else {
                    throw NSError(
                        domain: "FirebaseFirestoreService",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "Wallet request completed without a valid response."]
                    )
                }
                return result
            case .failed:
                let message = (data["errorMessage"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                throw NSError(
                    domain: "FirebaseFirestoreService",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: message?.isEmpty == false ? message! : "Unable to complete wallet request."]
                )
            case .pending:
                break
            }

            if DispatchTime.now().uptimeNanoseconds >= deadline {
                throw NSError(
                    domain: "FirebaseFirestoreService",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Wallet request is still processing. Refresh and try again in a moment."]
                )
            }

            try await Task.sleep(nanoseconds: sleepInterval)
        }
    }

    private func makeAccountRequestData(
        requesterUid: String,
        action: AccountRequestAction,
        inviteCode: String? = nil
    ) -> [String: Any] {
        var data: [String: Any] = [
            "requesterUid": requesterUid,
            "action": action.rawValue,
            "status": AccountRequestStatus.pending.rawValue,
            "createdAt": FieldValue.serverTimestamp()
        ]
        if let inviteCode {
            data["inviteCode"] = inviteCode
        }
        return data
    }

    private func waitForAccountRequestCompletion(
        requestRef: DocumentReference,
        timeoutNanoseconds: UInt64 = 45_000_000_000
    ) async throws -> [String: Any] {
        let sleepInterval: UInt64 = 250_000_000
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds

        while true {
            let snapshot = try await requestRef.getDocument()
            let data = snapshot.data() ?? [:]
            let statusRaw = data["status"] as? String ?? AccountRequestStatus.pending.rawValue
            switch AccountRequestStatus(rawValue: statusRaw) ?? .pending {
            case .completed:
                return (data["result"] as? [String: Any]) ?? [:]
            case .failed:
                let message = (data["errorMessage"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                throw NSError(
                    domain: "FirebaseFirestoreService",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: message?.isEmpty == false ? message! : "Unable to complete account request."]
                )
            case .pending:
                break
            }

            if DispatchTime.now().uptimeNanoseconds >= deadline {
                throw NSError(
                    domain: "FirebaseFirestoreService",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Account request is still processing. Refresh and try again in a moment."]
                )
            }

            try await Task.sleep(nanoseconds: sleepInterval)
        }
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

        if let parentOnboarding = profile.parentOnboarding {
            data["parentOnboarding"] = encodeParentOnboarding(parentOnboarding)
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

        if profile.role == .parent {
            data["loginStreak"] = FieldValue.delete()
            data["lastActiveDay"] = FieldValue.delete()
        } else {
            if let loginStreak = profile.loginStreak {
                data["loginStreak"] = loginStreak
            }
            if let lastActiveDay = profile.lastActiveDay {
                data["lastActiveDay"] = Timestamp(date: lastActiveDay)
            }
        }

        if profile.createdAt == nil {
            data["createdAt"] = FieldValue.serverTimestamp()
        }

        let userDocId = currentUid(fallback: profile.id)
        try await db.collection(Collection.users).document(userDocId).setData(data, merge: true)
    }

    func submitFeedback(message: String, userId: String) async throws {
        let feedbackRef = db.collection(Collection.feedback).document()
        try await feedbackRef.setData([
            "userId": userId,
            "message": message,
            "createdAt": FieldValue.serverTimestamp()
        ])
    }

    func addAPNSToken(_ token: String, forUserId userId: String) async throws {
        let updates: [String: Any] = [
            "apnsTokens": FieldValue.arrayUnion([token]),
            "apnsToken": FieldValue.delete(),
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
        // Assignment notifications are dispatched server-side from Firestore triggers.
        _ = (familyId, choreId, addedKidIds)
        return
    }

    func createFamily(named name: String, owner profile: UserProfile) async throws -> Family {
        let ownerUid = currentUid(fallback: profile.id)
        let familyRef = db.collection(Collection.families).document()
        let familyData: [String: Any] = [
            "name": name,
            "ownerId": ownerUid,
            "members": [ownerUid],
            "state": FamilyState.active.rawValue,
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
        try await familyRef.collection(Collection.wallet).document("state").setData([
            "currencyCode": GiftCardCatalog.defaultCurrencyCode,
            "availableMinor": 0,
            "updatedAt": FieldValue.serverTimestamp()
        ], merge: true)

        let family = Family(
            id: familyRef.documentID,
            name: name,
            ownerId: ownerUid,
            inviteCode: "",
            members: [ownerUid],
            state: .active,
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

#if canImport(FirebaseFunctions)
        let requesterUid = currentUid(fallback: profile.id)
        guard !requesterUid.isEmpty else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Authentication is required to join a family."]
            )
        }

        let requestRef = db.collection(Collection.users)
            .document(requesterUid)
            .collection(Collection.accountRequests)
            .document()
        try await requestRef.setData(
            makeAccountRequestData(
                requesterUid: requesterUid,
                action: .joinFamily,
                inviteCode: normalizedCode
            ),
            merge: false
        )
        let data = try await waitForAccountRequestCompletion(requestRef: requestRef)

        guard
            let familyId = data["familyId"] as? String,
            let roleRaw = data["role"] as? String,
            let role = UserRole(rawValue: roleRaw)
        else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid join family response."]
            )
        }

        let family = Family(
            id: familyId,
            name: data["familyName"] as? String ?? "",
            ownerId: data["ownerId"] as? String ?? "",
            inviteCode: data["inviteCode"] as? String ?? "",
            members: data["members"] as? [String] ?? [],
            state: (data["state"] as? String).flatMap(FamilyState.init(rawValue:)) ?? .active
        )
        return (family, role)
#else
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
        guard family.state == .active else {
            throw NSError(domain: "FirestoreService", code: 410, userInfo: [NSLocalizedDescriptionKey: "This family is archived."])
        }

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
#endif
    }

    func fetchFamilySnapshot(familyId: String) async throws -> FamilyDataSnapshot {
        let familyDoc = try await db.collection(Collection.families).document(familyId).getDocument()
        guard let familyData = familyDoc.data() else {
            throw NSError(domain: "FirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Family not found."])
        }
        let family = try decodeFamily(id: familyDoc.documentID, data: familyData)
        guard family.state == .active else {
            throw NSError(domain: "FirestoreService", code: 410, userInfo: [NSLocalizedDescriptionKey: "Family is archived."])
        }

        let members = try await fetchFamilyProfiles(familyId: family.id)
        let kids = buildKids(from: members)
        let parents = buildParents(from: members)
        let chores = try await fetchChores(familyId: family.id)
        let rewards = try await fetchRewards(familyId: family.id)

        return FamilyDataSnapshot(family: family, kids: kids, parents: parents, chores: chores, rewards: rewards)
    }

    func fetchFamilyWalletSnapshot(familyId: String) async throws -> FamilyWalletSnapshot {
        let familyRef = db.collection(Collection.families).document(familyId)
        let walletSnap = try await familyRef.collection(Collection.wallet).document("state").getDocument()
        let ledgerSnap = try await familyRef.collection(Collection.walletLedger)
            .order(by: "createdAt", descending: true)
            .getDocuments()

        let wallet = decodeFamilyWallet(data: walletSnap.data() ?? [:])
        let ledger = ledgerSnap.documents.compactMap { document in
            try? decodeWalletLedgerEntry(id: document.documentID, data: document.data())
        }
        return FamilyWalletSnapshot(wallet: wallet, ledger: ledger)
    }

    func fetchWalletTopUpRecord(familyId: String, topUpId: String) async throws -> WalletTopUpRecord? {
        let familyRef = db.collection(Collection.families).document(familyId)
        let snapshot = try await familyRef.collection(Collection.walletTopUps).document(topUpId).getDocument()
        guard let data = snapshot.data() else { return nil }
        return decodeWalletTopUpRecord(id: snapshot.documentID, data: data)
    }

    func fetchPredefinedChores() async throws -> [PredefinedChoreTemplate] {
        let snapshot = try await db.collection(Collection.appConfig).document("choreTemplates").getDocument()
        guard snapshot.exists else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "The predefined chore catalog is unavailable."]
            )
        }

        let data = snapshot.data() ?? [:]
        guard let rawItems = data["items"] as? [[String: Any]] else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "The predefined chore catalog is invalid."]
            )
        }

        return rawItems.compactMap(decodePredefinedChoreTemplate)
    }

    func fetchBonusValues() async throws -> ChoreBonusValues {
        let snapshot = try await db.collection(Collection.appConfig).document("bonusValues").getDocument()
        guard snapshot.exists else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "The bonus values config is unavailable."]
            )
        }

        return try decodeChoreBonusValues(snapshot.data() ?? [:])
    }

    func fetchGiftCardCatalog(currencyCode: String) async throws -> [GiftCardCatalogItem] {
        let normalizedCurrencyCode = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let snapshot = try await db.collection(Collection.appConfig).document("giftCardProvider").getDocument()
        guard snapshot.exists else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "The gift card catalog is unavailable."]
            )
        }

        let data = snapshot.data() ?? [:]
        let rawItems: [[String: Any]]
        if let byCurrency = data["catalogCacheByCurrency"] as? [String: Any],
           let currencyItems = byCurrency[normalizedCurrencyCode] as? [[String: Any]] {
            rawItems = currencyItems
        } else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "The gift card catalog is invalid."]
            )
        }

        let rewardAmountsMinor = decodeIntegerArray(data["rewardAmountsMinor"])
        let decodedItems = rawItems.compactMap(decodeGiftCardCatalogItem)
        return applyConfiguredRewardAmounts(decodedItems, rewardAmountsMinor: rewardAmountsMinor)
    }

    func fetchGiftCardVaultItems(familyId: String, userId: String, role: UserRole) async throws -> [GiftCardVaultItem] {
        let familyRef = db.collection(Collection.families).document(familyId)
        let collection = familyRef.collection(Collection.giftCardVault)

        let snapshot: QuerySnapshot
        switch role {
        case .parent:
            snapshot = try await collection.getDocuments()
        case .kid:
            snapshot = try await collection.whereField("kidId", isEqualTo: userId).getDocuments()
        }

        return snapshot.documents.compactMap { document in
            try? decodeGiftCardVaultItem(id: document.documentID, data: document.data())
        }
        .sorted { $0.deliveredAt > $1.deliveredAt }
    }

    func fetchUserRoleInFamily(familyId: String, userId: String) async throws -> UserRole? {
        let userDoc = try await db.collection(Collection.users).document(userId).getDocument()
        guard let data = userDoc.data() else { return nil }
        let storedFamilyId = data["familyId"] as? String
        var isMember = storedFamilyId == familyId
        var isOwner = false
        var familyState: FamilyState = .active
        if let familyDoc = try? await db.collection(Collection.families).document(familyId).getDocument(),
           let familyData = familyDoc.data() {
            familyState = (familyData["state"] as? String).flatMap(FamilyState.init(rawValue:)) ?? .active
            if let familyMembers = familyData["members"] as? [String],
               familyMembers.contains(userId) {
                isMember = true
            }
            if let ownerId = familyData["ownerId"] as? String, ownerId == userId {
                isOwner = true
            }
        }
        guard familyState == .active else { return nil }
        guard isMember else { return nil }
        if let roleRaw = data["role"] as? String, let role = UserRole(rawValue: roleRaw) {
            return role
        }
        return isOwner ? .parent : nil
    }

    func leaveFamilyAndDeleteIfLastParent(user profile: UserProfile) async throws {
#if canImport(FirebaseFunctions)
        guard let familyId = profile.familyId else { return }
        let requesterUid = currentUid(fallback: "")
        guard !requesterUid.isEmpty else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Authentication is required to leave the current family."]
            )
        }

        let requestRef = db.collection(Collection.users)
            .document(requesterUid)
            .collection(Collection.accountRequests)
            .document()
        try await requestRef.setData(
            makeAccountRequestData(requesterUid: requesterUid, action: .leaveFamily),
            merge: false
        )
        let result = try await waitForAccountRequestCompletion(requestRef: requestRef)
        let familyDeleted = result["familyDeleted"] as? Bool ?? false
        if familyDeleted {
            storedParentColorsRemoveFamily(familyId: familyId)
        } else if profile.role == .parent {
            storedParentColorsRemoveMember(familyId: familyId, parentUid: profile.id)
        }
#else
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
            try await archiveFamily(familyRef: familyRef, familyId: familyId, members: members)
            return
        }

        // Otherwise, remove only this member
        try await familyRef.setData([
            "members": FieldValue.arrayRemove([profile.id]),
            "updatedAt": FieldValue.serverTimestamp()
        ], merge: true)
        storedParentColorsRemoveMember(familyId: familyId, parentUid: profile.id)

        try await db.collection(Collection.users).document(profile.id).setData([
            "familyId": FieldValue.delete(),
            "role": FieldValue.delete(),
            "stars": 0,
            "updatedAt": FieldValue.serverTimestamp()
        ], merge: true)
#endif
    }

    func deleteAccountData(user profile: UserProfile) async throws {
#if canImport(FirebaseFunctions)
        let requesterUid = currentUid(fallback: "")
        guard !requesterUid.isEmpty else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Authentication is required to delete the account."]
            )
        }

        let requestRef = db.collection(Collection.users)
            .document(requesterUid)
            .collection(Collection.accountRequests)
            .document()
        try await requestRef.setData(
            makeAccountRequestData(requesterUid: requesterUid, action: .deleteAccount),
            merge: false
        )
        let result = try await waitForAccountRequestCompletion(requestRef: requestRef)

        if let familyId = profile.familyId, profile.role == .parent {
            let familyDeleted = result["familyDeleted"] as? Bool ?? false
            if familyDeleted {
                storedParentColorsRemoveFamily(familyId: familyId)
            } else {
                storedParentColorsRemoveMember(familyId: familyId, parentUid: profile.id)
            }
            return
        }
#else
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
            try await archiveFamily(familyRef: familyRef, familyId: familyId, members: members)
            try await db.collection(Collection.users).document(profile.id).delete()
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
                let data = doc.data()
                let assignees = decodeAssignees(data["assignees"])
                let filteredAssignees = assignees.filter { $0.userId != profile.id }
                if filteredAssignees.count != assignees.count {
                    try await doc.reference.setData([
                        "assignees": encodeAssignees(filteredAssignees),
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
#endif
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

    func adjustFamilyWallet(familyId: String, amountMinor: Int, note: String?) async throws -> FamilyWallet {
        let requesterUid = currentUid(fallback: "")
        guard !requesterUid.isEmpty else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Authentication is required to manage the family wallet."]
            )
        }

        let familyRef = db.collection(Collection.families).document(familyId)
        let requestRef = familyRef.collection(Collection.walletRequests).document()
        let data = makeWalletRequestData(
            requesterUid: requesterUid,
            parentUid: requesterUid,
            requestType: .adjustment,
            amountMinor: amountMinor,
            note: note
        )
        try await requestRef.setData(data, merge: false)
        let result = try await waitForWalletRequestCompletion(requestRef: requestRef)
        return decodeFamilyWallet(data: result)
    }

    func createWalletPaymentMethodsSession(familyId: String, parentUid: String) async throws -> WalletPaymentMethodsSession {
        let requesterUid = currentUid(fallback: parentUid)
        guard !requesterUid.isEmpty else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Authentication is required to manage payment methods."]
            )
        }

        let familyRef = db.collection(Collection.families).document(familyId)
        let requestRef = familyRef.collection(Collection.walletRequests).document()
        let data = makeWalletRequestData(
            requesterUid: requesterUid,
            parentUid: parentUid,
            requestType: .paymentMethodsSession
        )
        try await requestRef.setData(data, merge: false)
        let result = try await waitForWalletRequestCompletion(requestRef: requestRef)
        guard
            let publishableKey = result["publishableKey"] as? String,
            let customerId = result["customerId"] as? String,
            let customerSessionClientSecret = result["customerSessionClientSecret"] as? String
        else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Payment methods session response was missing required fields."]
            )
        }
        return WalletPaymentMethodsSession(
            publishableKey: publishableKey,
            customerId: customerId,
            customerSessionClientSecret: customerSessionClientSecret
        )
    }

    func createWalletPaymentMethodSetupIntent(familyId: String, parentUid: String) async throws -> WalletPaymentMethodSetupIntentSession {
        let requesterUid = currentUid(fallback: parentUid)
        guard !requesterUid.isEmpty else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Authentication is required to add payment methods."]
            )
        }

        let familyRef = db.collection(Collection.families).document(familyId)
        let requestRef = familyRef.collection(Collection.walletRequests).document()
        let data = makeWalletRequestData(
            requesterUid: requesterUid,
            parentUid: parentUid,
            requestType: .paymentMethodSetupIntent
        )
        try await requestRef.setData(data, merge: false)
        let result = try await waitForWalletRequestCompletion(requestRef: requestRef)
        guard let setupIntentClientSecret = result["setupIntentClientSecret"] as? String else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid setup intent response."]
            )
        }
        return WalletPaymentMethodSetupIntentSession(setupIntentClientSecret: setupIntentClientSecret)
    }

    func createWalletTopUpCheckoutSession(familyId: String, parentUid: String, amountMinor: Int) async throws -> WalletTopUpCheckoutSession {
        let requesterUid = currentUid(fallback: parentUid)
        guard !requesterUid.isEmpty else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Authentication is required to fund the family wallet."]
            )
        }

        let familyRef = db.collection(Collection.families).document(familyId)
        let requestRef = familyRef.collection(Collection.walletRequests).document()
        let data = makeWalletRequestData(
            requesterUid: requesterUid,
            parentUid: parentUid,
            requestType: .topUpCheckoutSession,
            amountMinor: amountMinor
        )
        try await requestRef.setData(data, merge: false)
        let result = try await waitForWalletRequestCompletion(requestRef: requestRef)
        guard
            let publishableKey = result["publishableKey"] as? String,
            let paymentIntentClientSecret = result["paymentIntentClientSecret"] as? String,
            let customerId = result["customerId"] as? String,
            let customerSessionClientSecret = result["customerSessionClientSecret"] as? String,
            let topUpId = result["topUpId"] as? String
        else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Wallet top-up session response was missing required fields."]
            )
        }
        return WalletTopUpCheckoutSession(
            publishableKey: publishableKey,
            paymentIntentClientSecret: paymentIntentClientSecret,
            customerId: customerId,
            customerSessionClientSecret: customerSessionClientSecret,
            topUpId: topUpId
        )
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
                "assignees": encodeAssignees(chore.assignees),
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
                "kind": reward.kind.rawValue,
                "giftCardConfig": reward.giftCardConfig.map(encodeGiftCardConfig) ?? FieldValue.delete(),
                "updatedAt": FieldValue.serverTimestamp()
            ]
            batch.setData(data, forDocument: ref, merge: true)
        }
        try await batch.commit()
    }

    func createSubmission(_ submission: Submission, familyId: String) async throws {
        let familyRef = db.collection(Collection.families).document(familyId)
        let ref = familyRef.collection(Collection.submissions).document(submission.id.uuidString)
        let currentChore: Chore?
        let existingSubmissions: [Submission]

        if submission.type == .chore, let choreId = submission.choreId {
            let choreRef = familyRef.collection(Collection.chores).document(choreId.uuidString)
            let choreSnap = try await choreRef.getDocument()
            if let choreData = choreSnap.data() {
                currentChore = try decodeChore(id: choreId.uuidString, data: choreData)
            } else {
                currentChore = nil
            }
            existingSubmissions = try await fetchSubmissions(familyId: familyId)
        } else {
            currentChore = nil
            existingSubmissions = []
        }

        try validateChoreSubmission(
            submission,
            currentChore: currentChore,
            existingSubmissions: existingSubmissions,
            domain: "FirebaseFirestoreService"
        )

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
        if let assignmentDueDate = submission.assignmentDueDate {
            data["assignmentDueDate"] = Timestamp(date: assignmentDueDate)
        }
        if let rewardId = submission.rewardId {
            data["rewardId"] = rewardId.uuidString
        }
        if let rewardName = submission.rewardName {
            data["rewardName"] = rewardName
        }
        if let rewardKind = submission.rewardKind {
            data["rewardKind"] = rewardKind.rawValue
        }
        if let giftCardConfig = submission.giftCardConfig {
            data["giftCardConfig"] = encodeGiftCardConfig(giftCardConfig)
        }
        if let baseRewardStars = submission.baseRewardStars {
            data["baseRewardStars"] = baseRewardStars
        }
        if let bonusStars = submission.bonusStars {
            data["bonusStars"] = bonusStars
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
            "assignmentDueDate": entry.assignmentDueDate.map(Timestamp.init(date:)) as Any,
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
                assignmentDueDate: (data["assignmentDueDate"] as? Timestamp)?.dateValue(),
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

                let historyData = historySnap.data() ?? [:]
                if historyData["type"] as? String == HistoryType.rewardRedeemed.rawValue,
                   let submissionId = historyData["submissionId"] as? String,
                   !submissionId.isEmpty {
                    let giftCardRef = familyRef.collection(Collection.giftCardVault).document(submissionId)
                    let giftCardSnap = try txn.getDocument(giftCardRef)
                    if giftCardSnap.exists {
                        throw NSError(
                            domain: "FirebaseFirestoreService",
                            code: 400,
                            userInfo: [NSLocalizedDescriptionKey: "Gift card rewards cannot be reversed."]
                        )
                    }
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

    func processOverdueChorePenalty(
        familyId: String,
        choreId: UUID,
        kidId: String,
        expectedDueDate: Date,
        rescheduledDueDate: Date?
    ) async throws -> OverdueChorePenaltyProcessingResult {
        guard !kidId.isEmpty else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "Kid id is required for overdue processing."]
            )
        }

        let familyRef = db.collection(Collection.families).document(familyId)
        let choreRef = familyRef.collection(Collection.chores).document(choreId.uuidString)
        let historyEntryId = overduePenaltyHistoryEntryId(choreId: choreId, kidId: kidId, dueDate: expectedDueDate)
        let historyRef = familyRef.collection(Collection.history).document(historyEntryId.uuidString)
        let kidRef = db.collection(Collection.users).document(kidId)
        let processedAt = Date()
        let today = Calendar.current.startOfDay(for: processedAt)

        let payload = try await db.runTransaction { txn, errorPointer -> Any? in
            func resultPayload(
                didProcess: Bool,
                appliedPenalty: Int,
                resolvedDueDate: Date?
            ) -> [String: Any] {
                var result: [String: Any] = [
                    "didProcess": didProcess,
                    "appliedPenalty": appliedPenalty
                ]
                if let resolvedDueDate {
                    result["resolvedDueDate"] = Timestamp(date: resolvedDueDate)
                }
                return result
            }

            do {
                let historySnap = try txn.getDocument(historyRef)
                let choreSnap = try txn.getDocument(choreRef)
                let choreData = choreSnap.data() ?? [:]
                let currentAssignees = choreSnap.exists ? self.decodeAssignees(choreData["assignees"]) : []
                let currentDueDate = dueDate(for: kidId, in: currentAssignees)

                if historySnap.exists {
                    if currentDueDate == expectedDueDate,
                       Calendar.current.startOfDay(for: expectedDueDate) < today {
                        let updatedAssignees = replacingDueDate(
                            for: kidId,
                            in: currentAssignees,
                            with: rescheduledDueDate
                        )
                        if updatedAssignees.isEmpty {
                            txn.deleteDocument(choreRef)
                        } else {
                            txn.setData([
                                "assignees": self.encodeAssignees(updatedAssignees),
                                "updatedAt": FieldValue.serverTimestamp()
                            ], forDocument: choreRef, merge: true)
                        }
                        return resultPayload(
                            didProcess: false,
                            appliedPenalty: 0,
                            resolvedDueDate: rescheduledDueDate
                        )
                    }

                    return resultPayload(
                        didProcess: false,
                        appliedPenalty: 0,
                        resolvedDueDate: currentDueDate
                    )
                }

                guard choreSnap.exists else {
                    return resultPayload(didProcess: false, appliedPenalty: 0, resolvedDueDate: nil)
                }

                guard let currentDueDate, currentDueDate == expectedDueDate else {
                    return resultPayload(
                        didProcess: false,
                        appliedPenalty: 0,
                        resolvedDueDate: currentDueDate
                    )
                }

                guard Calendar.current.startOfDay(for: currentDueDate) < today else {
                    return resultPayload(
                        didProcess: false,
                        appliedPenalty: 0,
                        resolvedDueDate: currentDueDate
                    )
                }

                let kidSnap = try txn.getDocument(kidRef)
                guard kidSnap.exists else {
                    throw NSError(
                        domain: "FirebaseFirestoreService",
                        code: 404,
                        userInfo: [NSLocalizedDescriptionKey: "Kid entry not found for overdue processing."]
                    )
                }

                let penalty = -(self.decodeInteger(choreData["punishmentStars"]) ?? 0)
                let currentStars = self.decodeInteger(kidSnap.data()?["stars"]) ?? 0
                let newStars = max(0, currentStars + penalty)
                let appliedPenalty = newStars - currentStars

                txn.updateData([
                    "stars": newStars,
                    "updatedAt": FieldValue.serverTimestamp()
                ], forDocument: kidRef)

                let updatedAssignees = replacingDueDate(
                    for: kidId,
                    in: currentAssignees,
                    with: rescheduledDueDate
                )
                if updatedAssignees.isEmpty {
                    txn.deleteDocument(choreRef)
                } else {
                    txn.setData([
                        "assignees": self.encodeAssignees(updatedAssignees),
                        "updatedAt": FieldValue.serverTimestamp()
                    ], forDocument: choreRef, merge: true)
                }

                var historyData: [String: Any] = [
                    "entryId": historyEntryId.uuidString,
                    "type": HistoryType.choreMissed.rawValue,
                    "kidId": kidId,
                    "title": choreData["name"] as? String ?? "",
                    "icon": choreData["icon"] as Any,
                    "amount": appliedPenalty,
                    "timestamp": Timestamp(date: processedAt),
                    "choreId": choreId.uuidString,
                    "assignmentDueDate": Timestamp(date: expectedDueDate),
                    "note": overduePenaltyHistoryNote(for: expectedDueDate)
                ]
                historyData = historyData.compactMapValues { $0 }
                txn.setData(historyData, forDocument: historyRef)

                return resultPayload(
                    didProcess: true,
                    appliedPenalty: appliedPenalty,
                    resolvedDueDate: rescheduledDueDate
                )
            } catch {
                errorPointer?.pointee = error as NSError
                return nil
            }
        }

        guard let payload = payload as? [String: Any] else {
            return OverdueChorePenaltyProcessingResult(didProcess: false, appliedPenalty: 0, resolvedDueDate: nil)
        }

        return OverdueChorePenaltyProcessingResult(
            didProcess: payload["didProcess"] as? Bool ?? false,
            appliedPenalty: payload["appliedPenalty"] as? Int ?? 0,
            resolvedDueDate: (payload["resolvedDueDate"] as? Timestamp)?.dateValue()
        )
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
                assignmentDueDate: (data["assignmentDueDate"] as? Timestamp)?.dateValue(),
                rewardId: (data["rewardId"] as? String).flatMap(UUID.init(uuidString:)),
                rewardName: data["rewardName"] as? String,
                rewardKind: (data["rewardKind"] as? String).flatMap(RewardKind.init(rawValue:)),
                giftCardConfig: decodeGiftCardConfig(data["giftCardConfig"]),
                baseRewardStars: data["baseRewardStars"] as? Int,
                bonusStars: data["bonusStars"] as? Int,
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

    func updateSubmissionStatus(
        familyId: String,
        submissionId: UUID,
        status: SubmissionStatus,
        rejectionReason: String?,
        giftCardFulfillment: GiftCardFulfillment?
    ) async throws {
        guard status != .pending else { return }
        let reviewerUid = currentUid(fallback: "")
        guard !reviewerUid.isEmpty else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Authentication is required to review submissions."]
            )
        }

        let familyRef = db.collection(Collection.families).document(familyId)
        let requestRef = familyRef.collection(Collection.submissionReviewRequests).document()
        let data = makeSubmissionReviewRequestData(
            reviewerUid: reviewerUid,
            submissionId: submissionId,
            status: status,
            rejectionReason: rejectionReason,
            giftCardFulfillment: giftCardFulfillment
        )
        try await requestRef.setData(data, merge: false)
        try await waitForSubmissionReviewRequestCompletion(requestRef: requestRef)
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
        let parentOnboarding = decodeParentOnboarding(data["parentOnboarding"])
        let colorHex = data["colorHex"] as? String
        let stars = data["stars"] as? Int
        let lifetimeStars = data["lifetimeStars"] as? Int
        let loginStreak = data["loginStreak"] as? Int
        let lastActiveDay = (data["lastActiveDay"] as? Timestamp)?.dateValue()
        let createdAt = (data["createdAt"] as? Timestamp)?.dateValue()
        let role = roleRaw.flatMap(UserRole.init(rawValue:))
        return UserProfile(
            id: id,
            displayName: displayName,
            role: role,
            familyId: familyId,
            parentOnboarding: parentOnboarding,
            colorHex: colorHex,
            stars: stars,
            lifetimeStars: lifetimeStars,
            loginStreak: loginStreak,
            lastActiveDay: lastActiveDay,
            createdAt: createdAt
        )
    }

    private func encodeParentOnboarding(_ onboarding: ParentOnboardingState) -> [String: Any] {
        var data: [String: Any] = [
            "version": onboarding.version,
            "familyId": onboarding.familyId,
            "completedStepIds": onboarding.completedStepIds,
            "skippedStepIds": onboarding.skippedStepIds,
            "startedAt": Timestamp(date: onboarding.startedAt)
        ]
        if let completedAt = onboarding.completedAt {
            data["completedAt"] = Timestamp(date: completedAt)
        }
        return data
    }

    private func decodeParentOnboarding(_ rawValue: Any?) -> ParentOnboardingState? {
        guard let data = rawValue as? [String: Any] else { return nil }
        guard let familyId = data["familyId"] as? String, !familyId.isEmpty else { return nil }
        let version = data["version"] as? Int ?? ParentOnboardingState.currentVersion
        let completedStepIds = data["completedStepIds"] as? [String] ?? []
        let skippedStepIds = data["skippedStepIds"] as? [String] ?? []
        let startedAt = (data["startedAt"] as? Timestamp)?.dateValue() ?? Date()
        let completedAt = (data["completedAt"] as? Timestamp)?.dateValue()
        return ParentOnboardingState(
            version: version,
            familyId: familyId,
            completedStepIds: completedStepIds,
            skippedStepIds: skippedStepIds,
            startedAt: startedAt,
            completedAt: completedAt
        )
    }

    private func decodeFamily(id: String, data: [String: Any]) throws -> Family {
        let name = data["name"] as? String ?? "Family"
        let ownerId = data["ownerId"] as? String ?? ""
        let inviteCode = data["inviteCode"] as? String ?? ""
        let members = data["members"] as? [String] ?? []
        let state = (data["state"] as? String).flatMap(FamilyState.init(rawValue:)) ?? .active
        let createdAt = (data["createdAt"] as? Timestamp)?.dateValue()
        return Family(id: id, name: name, ownerId: ownerId, inviteCode: inviteCode, members: members, state: state, createdAt: createdAt)
    }

    private func archiveFamily(
        familyRef: DocumentReference,
        familyId: String,
        members: [UserProfile]
    ) async throws {
        let timestamp = FieldValue.serverTimestamp()
        let batch = db.batch()

        batch.setData([
            "members": [],
            "state": FamilyState.archived.rawValue,
            "updatedAt": timestamp
        ], forDocument: familyRef, merge: true)

        for member in members {
            var userData: [String: Any] = [
                "familyId": FieldValue.delete(),
                "role": FieldValue.delete(),
                "updatedAt": timestamp
            ]
            if member.role == .kid {
                userData["stars"] = 0
            }
            batch.setData(userData, forDocument: db.collection(Collection.users).document(member.id), merge: true)
        }

        try await batch.commit()
        try await deleteCollection(familyRef.collection(Collection.invites))
        storedParentColorsRemoveFamily(familyId: familyId)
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
        let assignees = decodeAssignees(data["assignees"])
        let dueDate = assignees.map(\.dueDate).min() ?? Date()
        let rewardStars = data["rewardStars"] as? Int ?? 0
        let punishmentStars = data["punishmentStars"] as? Int ?? 0
        let frequencyRaw = data["frequency"] as? String ?? Chore.Frequency.once.rawValue
        let frequency = Chore.Frequency(rawValue: frequencyRaw) ?? .once
        let paused = data["paused"] as? Bool ?? false
        let icon = data["icon"] as? String ?? "🧹"
        return Chore(id: UUID(uuidString: id) ?? UUID(), name: name, assignees: assignees, dueDate: dueDate, rewardStars: rewardStars, punishmentStars: punishmentStars, frequency: frequency, paused: paused, icon: icon)
    }

    private func decodeReward(id: String, data: [String: Any]) throws -> Reward {
        let name = data["name"] as? String ?? ""
        let cost = data["cost"] as? Int ?? 0
        let details = data["details"] as? String ?? ""
        let icon = data["icon"] as? String ?? "🎁"
        let kind = (data["kind"] as? String).flatMap(RewardKind.init(rawValue:)) ?? .standard
        let giftCardConfig = decodeGiftCardConfig(data["giftCardConfig"])
        return Reward(
            id: UUID(uuidString: id) ?? UUID(),
            name: name,
            cost: cost,
            details: details,
            icon: icon,
            kind: kind,
            giftCardConfig: giftCardConfig
        )
    }

    private func encodeAssignees(_ assignees: [ChoreAssignee]) -> [[String: Any]] {
        assignees.map { assignee in
            [
                "userId": assignee.userId,
                "dueDate": Timestamp(date: assignee.dueDate)
            ]
        }
    }

    private func decodeAssignees(_ rawValue: Any?) -> [ChoreAssignee] {
        if let values = rawValue as? [[String: Any]] {
            return values.compactMap { value -> ChoreAssignee? in
                guard let userId = value["userId"] as? String, !userId.isEmpty else { return nil }
                let dueDate =
                    (value["dueDate"] as? Timestamp)?.dateValue() ??
                    (value["dueDate"] as? Date)
                guard let dueDate else { return nil }
                return ChoreAssignee(userId: userId, dueDate: dueDate)
            }
        }
        return []
    }

    private func encodeGiftCardConfig(_ config: GiftCardConfig) -> [String: Any] {
        [
            "provider": config.provider.rawValue,
            "brandCode": config.brandCode as Any,
            "brandImageURL": config.brandImageURL as Any,
            "brandName": config.brandName,
            "displayValueMinor": config.displayValueMinor,
            "currencyCode": config.currencyCode
        ].compactMapValues { $0 }
    }

    private func decodeGiftCardConfig(_ rawValue: Any?) -> GiftCardConfig? {
        guard let data = rawValue as? [String: Any] else { return nil }
        let provider = (data["provider"] as? String).flatMap(GiftCardProvider.init(rawValue:)) ?? .manual
        let brandCode = data["brandCode"] as? String
        let brandImageURL = data["brandImageURL"] as? String
        let brandName = data["brandName"] as? String ?? ""
        let displayValueMinor = data["displayValueMinor"] as? Int ?? 0
        let currencyCode = data["currencyCode"] as? String ?? GiftCardCatalog.defaultCurrencyCode
        guard !brandName.isEmpty, displayValueMinor > 0 else { return nil }
        return GiftCardConfig(
            provider: provider,
            brandCode: brandCode,
            brandImageURL: brandImageURL,
            brandName: brandName,
            displayValueMinor: displayValueMinor,
            currencyCode: currencyCode
        )
    }

    private func decodePredefinedChoreTemplate(_ data: [String: Any]) -> PredefinedChoreTemplate? {
        let name = (data["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let icon = (data["icon"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty, !icon.isEmpty else { return nil }
        return PredefinedChoreTemplate(name: name, icon: String(icon.prefix(1)))
    }

    private func decodeChoreBonusValues(_ data: [String: Any]) throws -> ChoreBonusValues {
        guard let rawEligibleFrequencies = data["eligibleFrequencies"] as? [Any],
              let rawItems = data["items"] as? [[String: Any]] else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "The bonus values config is invalid."]
            )
        }

        let eligibleFrequencies = rawEligibleFrequencies.compactMap(decodeChoreFrequency)
        let items = rawItems.compactMap(decodeChoreBonusRule)
        let bonusValues = ChoreBonusValues(
            eligibleFrequencies: eligibleFrequencies,
            items: items
        )

        guard !bonusValues.eligibleFrequencies.isEmpty, !bonusValues.items.isEmpty else {
            throw NSError(
                domain: "FirebaseFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "The bonus values config is invalid."]
            )
        }

        return bonusValues
    }

    private func decodeChoreBonusRule(_ data: [String: Any]) -> ChoreBonusRule? {
        guard let minimumDaysEarly = decodeInteger(data["minimumDaysEarly"]),
              let bonusStars = decodeInteger(data["bonusStars"]) else {
            return nil
        }

        return ChoreBonusRule(
            minimumDaysEarly: minimumDaysEarly,
            bonusStars: bonusStars
        )
    }

    private func decodeChoreFrequency(_ rawValue: Any?) -> Chore.Frequency? {
        guard let value = rawValue as? String else { return nil }
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "daily":
            return .daily
        case "weekly":
            return .weekly
        case "monthly":
            return .monthly
        case "once":
            return .once
        default:
            return nil
        }
    }

    private func decodeInteger(_ rawValue: Any?) -> Int? {
        if let value = rawValue as? Int {
            return value
        }
        if let value = rawValue as? NSNumber {
            return value.intValue
        }
        return nil
    }

    private func decodeIntegerArray(_ rawValue: Any?) -> [Int] {
        guard let rawValues = rawValue as? [Any] else { return [] }
        return Array(
            Set(
                rawValues.compactMap { value -> Int? in
                    if let intValue = value as? Int {
                        return intValue
                    }
                    if let numberValue = value as? NSNumber {
                        return numberValue.intValue
                    }
                    return nil
                }
                .filter { $0 > 0 }
            )
        )
        .sorted()
    }

    private func decodeGiftCardCatalogItem(_ data: [String: Any]) -> GiftCardCatalogItem? {
        let provider = (data["provider"] as? String).flatMap(GiftCardProvider.init(rawValue:)) ?? .giftbit
        let brandCode = (data["brandCode"] as? String) ?? (data["brand_code"] as? String) ?? (data["id"] as? String) ?? ""
        let displayName = data["name"] as? String ?? data["displayName"] as? String ?? data["brandName"] as? String ?? ""
        let currencyCode = data["currencyCode"] as? String ?? GiftCardCatalog.defaultCurrencyCode
        let countryCode = data["countryCode"] as? String ?? GiftCardCatalog.defaultCountryCode
        let minValueMinor = data["minValueMinor"] as? Int ?? 0
        let maxValueMinor = data["maxValueMinor"] as? Int ?? 0
        let allowedValuesMinor = decodeIntegerArray(data["allowedValuesMinor"])
        guard !brandCode.isEmpty, !displayName.isEmpty, minValueMinor > 0, maxValueMinor >= minValueMinor else {
            return nil
        }
        return GiftCardCatalogItem(
            provider: provider,
            brandCode: brandCode,
            displayName: displayName,
            brandImageURL: data["brandImageURL"] as? String ?? data["image_url"] as? String,
            fallbackIcon: data["fallbackIcon"] as? String ?? GiftCardCatalog.fallbackIcon(for: displayName, brandCode: brandCode),
            countryCode: countryCode,
            currencyCode: currencyCode,
            minValueMinor: minValueMinor,
            maxValueMinor: maxValueMinor,
            allowedValuesMinor: allowedValuesMinor.isEmpty ? nil : allowedValuesMinor
        )
    }

    private func applyConfiguredRewardAmounts(
        _ items: [GiftCardCatalogItem],
        rewardAmountsMinor: [Int]
    ) -> [GiftCardCatalogItem] {
        guard !rewardAmountsMinor.isEmpty else { return items }
        return items.map { item in
            let baseAllowedValues = item.allowedValuesMinor
            let configuredAllowedValues = rewardAmountsMinor
                .filter { amountMinor in
                    guard amountMinor >= item.minValueMinor, amountMinor <= item.maxValueMinor else {
                        return false
                    }
                    return baseAllowedValues?.contains(amountMinor) ?? true
                }
                .prefix(3)
            return GiftCardCatalogItem(
                provider: item.provider,
                brandCode: item.brandCode,
                displayName: item.displayName,
                brandImageURL: item.brandImageURL,
                fallbackIcon: item.fallbackIcon,
                countryCode: item.countryCode,
                currencyCode: item.currencyCode,
                minValueMinor: item.minValueMinor,
                maxValueMinor: item.maxValueMinor,
                allowedValuesMinor: Array(configuredAllowedValues)
            )
        }
    }

    private func decodeFamilyWallet(data: [String: Any]) -> FamilyWallet {
        let currencyCode = data["currencyCode"] as? String ?? GiftCardCatalog.defaultCurrencyCode
        let availableMinor = data["availableMinor"] as? Int ?? 0
        let updatedAt = (data["updatedAt"] as? Timestamp)?.dateValue()
        return FamilyWallet(currencyCode: currencyCode, availableMinor: availableMinor, updatedAt: updatedAt)
    }

    private func decodeWalletLedgerEntry(id: String, data: [String: Any]) throws -> WalletLedgerEntry {
        let createdAt = (data["createdAt"] as? Timestamp)?.dateValue() ?? Date()
        return WalletLedgerEntry(
            id: UUID(uuidString: id) ?? UUID(),
            type: (data["type"] as? String).flatMap(WalletLedgerType.init(rawValue:)) ?? .adjustment,
            amountMinor: data["amountMinor"] as? Int ?? 0,
            balanceAfterMinor: data["balanceAfterMinor"] as? Int ?? 0,
            currencyCode: data["currencyCode"] as? String ?? GiftCardCatalog.defaultCurrencyCode,
            note: data["note"] as? String,
            provider: (data["provider"] as? String).flatMap(GiftCardProvider.init(rawValue:)),
            brandName: data["brandName"] as? String,
            faceValueMinor: data["faceValueMinor"] as? Int,
            serviceFeeMinor: data["serviceFeeMinor"] as? Int,
            walletChargeMinor: data["walletChargeMinor"] as? Int,
            providerCampaignId: data["providerCampaignId"] as? String,
            providerRequestId: data["providerRequestId"] as? String,
            topUpId: data["topUpId"] as? String,
            stripePaymentIntentId: data["stripePaymentIntentId"] as? String,
            submissionId: (data["submissionId"] as? String).flatMap(UUID.init(uuidString:)),
            rewardId: (data["rewardId"] as? String).flatMap(UUID.init(uuidString:)),
            kidId: data["kidId"] as? String,
            rewardName: data["rewardName"] as? String,
            createdAt: createdAt,
            createdByUid: data["createdByUid"] as? String
        )
    }

    private func decodeWalletTopUpRecord(id: String, data: [String: Any]) -> WalletTopUpRecord {
        WalletTopUpRecord(
            id: id,
            familyId: data["familyId"] as? String ?? "",
            parentUid: data["parentUid"] as? String ?? "",
            amountMinor: data["amountMinor"] as? Int ?? 0,
            currencyCode: data["currencyCode"] as? String ?? GiftCardCatalog.defaultCurrencyCode,
            status: (data["status"] as? String).flatMap(WalletTopUpStatus.init(rawValue:)) ?? .pending,
            stripePaymentIntentId: data["stripePaymentIntentId"] as? String,
            createdAt: (data["createdAt"] as? Timestamp)?.dateValue(),
            updatedAt: (data["updatedAt"] as? Timestamp)?.dateValue(),
            completedAt: (data["completedAt"] as? Timestamp)?.dateValue(),
            failureMessage: data["failureMessage"] as? String
        )
    }

    private func decodeGiftCardVaultItem(id: String, data: [String: Any]) throws -> GiftCardVaultItem {
        let deliveredAt = (data["deliveredAt"] as? Timestamp)?.dateValue() ?? Date()
        let rewardName = data["rewardName"] as? String ?? "Gift Card"
        let brandName = data["brandName"] as? String ?? rewardName
        return GiftCardVaultItem(
            id: UUID(uuidString: id) ?? UUID(),
            kidId: data["kidId"] as? String ?? "",
            familyId: data["familyId"] as? String ?? "",
            rewardId: (data["rewardId"] as? String).flatMap(UUID.init(uuidString:)),
            submissionId: (data["submissionId"] as? String).flatMap(UUID.init(uuidString:)) ?? UUID(uuidString: id) ?? UUID(),
            rewardName: rewardName,
            brandName: brandName,
            provider: (data["provider"] as? String).flatMap(GiftCardProvider.init(rawValue:)) ?? .manual,
            brandCode: data["brandCode"] as? String,
            brandImageURL: data["brandImageURL"] as? String,
            status: (data["status"] as? String).flatMap(GiftCardVaultStatus.init(rawValue:)) ?? .available,
            maskedCode: data["maskedCode"] as? String,
            claimURL: data["claimURL"] as? String,
            code: data["code"] as? String,
            pin: data["pin"] as? String,
            currencyCode: data["currencyCode"] as? String ?? GiftCardCatalog.defaultCurrencyCode,
            valueMinor: data["valueMinor"] as? Int ?? 0,
            serviceFeeMinor: data["serviceFeeMinor"] as? Int ?? 0,
            walletChargeMinor: data["walletChargeMinor"] as? Int,
            note: data["note"] as? String,
            deliveredAt: deliveredAt,
            deliveredByUid: data["deliveredByUid"] as? String,
            providerCampaignId: data["providerCampaignId"] as? String,
            providerGiftId: data["providerGiftId"] as? String,
            providerRequestId: data["providerRequestId"] as? String,
            providerMetadata: data["providerMetadata"] as? [String: String]
        )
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
    struct FeedbackSubmission: Equatable {
        let id: String
        let userId: String
        let message: String
        let createdAt: Date
    }

    static let shared = MockFirestoreService()

    private init() {}

    private var storedProfiles: [String: UserProfile] = [:]
    private var storedFeedbackSubmissions: [FeedbackSubmission] = []
    private var storedFamilies: [String: Family] = [:]
    private var storedFamilyData: [String: FamilyDataSnapshot] = [:]
    private var storedInvitesByCode: [String: FamilyInvite] = [:]
    private var storedSubmissionsByFamily: [String: [Submission]] = [:]
    private var storedHistoryByFamily: [String: [HistoryEntry]] = [:]
    private var storedFamilyWalletByFamily: [String: FamilyWallet] = [:]
    private var storedWalletLedgerByFamily: [String: [WalletLedgerEntry]] = [:]
    private var storedWalletTopUpsByFamily: [String: [String: WalletTopUpRecord]] = [:]
    private var storedBillingCustomerIdByParent: [String: String] = [:]
    private var storedGiftCardVaultByFamily: [String: [GiftCardVaultItem]] = [:]
    private var storedPredefinedChoreTemplates: [PredefinedChoreTemplate] = []
    private var storedBonusValues: ChoreBonusValues?
    private var storedGiftCardCatalogItems: [GiftCardCatalogItem] = []
    private var mockPredefinedChoreFetchCount = 0
    private var mockBonusValuesFetchCount = 0
    private var mockGiftCardCatalogFetchCount = 0
    private var mockFamilySnapshotFetchErrorMessage: String?
    private var mockBonusValuesFetchErrorMessage: String?
    private var mockGiftBitAvailableFundsMinorByCurrency: [String: Int] = [GiftCardCatalog.defaultCurrencyCode: 0]
    private var mockGiftBitPendingFundsMinorByCurrency: [String: Int] = [GiftCardCatalog.defaultCurrencyCode: 0]
    private var mockGiftBitFundingShouldFail = false
    private var mockGiftBitOrderShouldFail = false
    private var storedGiftBitOperationIds: Set<String> = []
    private var reversedHistoryEntryIdsByFamily: [String: Set<UUID>] = [:]
    private var storedAPNSTokensByUser: [String: Set<String>] = [:]
    private var recordedChoreNotifications: [(familyId: String, choreId: UUID, addedKidIds: [String])] = []

    func resetForTesting() {
        storedProfiles.removeAll()
        storedFeedbackSubmissions.removeAll()
        storedFamilies.removeAll()
        storedFamilyData.removeAll()
        storedInvitesByCode.removeAll()
        storedSubmissionsByFamily.removeAll()
        storedHistoryByFamily.removeAll()
        storedFamilyWalletByFamily.removeAll()
        storedWalletLedgerByFamily.removeAll()
        storedWalletTopUpsByFamily.removeAll()
        storedBillingCustomerIdByParent.removeAll()
        storedGiftCardVaultByFamily.removeAll()
        storedPredefinedChoreTemplates = []
        storedBonusValues = nil
        storedGiftCardCatalogItems = []
        mockPredefinedChoreFetchCount = 0
        mockBonusValuesFetchCount = 0
        mockGiftCardCatalogFetchCount = 0
        mockFamilySnapshotFetchErrorMessage = nil
        mockBonusValuesFetchErrorMessage = nil
        mockGiftBitAvailableFundsMinorByCurrency = [GiftCardCatalog.defaultCurrencyCode: 0]
        mockGiftBitPendingFundsMinorByCurrency = [GiftCardCatalog.defaultCurrencyCode: 0]
        mockGiftBitFundingShouldFail = false
        mockGiftBitOrderShouldFail = false
        storedGiftBitOperationIds.removeAll()
        reversedHistoryEntryIdsByFamily.removeAll()
        storedAPNSTokensByUser.removeAll()
        recordedChoreNotifications.removeAll()
    }

    func configureMockGiftBit(
        catalogItems: [GiftCardCatalogItem]? = nil,
        availableFundsMinor: Int? = nil,
        pendingFundsMinor: Int? = nil,
        fundingShouldFail: Bool? = nil,
        orderShouldFail: Bool? = nil
    ) {
        if let catalogItems {
            storedGiftCardCatalogItems = catalogItems
        }
        if let availableFundsMinor {
            mockGiftBitAvailableFundsMinorByCurrency[GiftCardCatalog.defaultCurrencyCode] = max(0, availableFundsMinor)
        }
        if let pendingFundsMinor {
            mockGiftBitPendingFundsMinorByCurrency[GiftCardCatalog.defaultCurrencyCode] = max(0, pendingFundsMinor)
        }
        if let fundingShouldFail {
            mockGiftBitFundingShouldFail = fundingShouldFail
        }
        if let orderShouldFail {
            mockGiftBitOrderShouldFail = orderShouldFail
        }
    }

    func configureMockPredefinedChores(_ templates: [PredefinedChoreTemplate]) {
        storedPredefinedChoreTemplates = templates
    }

    func configureMockBonusValues(_ bonusValues: ChoreBonusValues?) {
        storedBonusValues = bonusValues
        mockBonusValuesFetchErrorMessage = nil
    }

    func configureMockFamilySnapshotFetchError(_ message: String?) {
        mockFamilySnapshotFetchErrorMessage = message
    }

    func configureMockBonusValuesFetchError(_ message: String?) {
        mockBonusValuesFetchErrorMessage = message
    }

    func mockPredefinedChoreFetches() -> Int {
        mockPredefinedChoreFetchCount
    }

    func mockBonusValuesFetches() -> Int {
        mockBonusValuesFetchCount
    }

    func mockGiftCardCatalogFetches() -> Int {
        mockGiftCardCatalogFetchCount
    }

    func mockGiftBitAvailableFunds(currencyCode: String = GiftCardCatalog.defaultCurrencyCode) -> Int {
        mockGiftBitAvailableFundsMinorByCurrency[currencyCode] ?? 0
    }

    func mockGiftBitPendingFunds(currencyCode: String = GiftCardCatalog.defaultCurrencyCode) -> Int {
        mockGiftBitPendingFundsMinorByCurrency[currencyCode] ?? 0
    }

    func fetchUserProfile(uid: String) async throws -> UserProfile? {
        storedProfiles[uid]
    }

    func saveUserProfile(_ profile: UserProfile) async throws {
        var updated = profile
        if let existing = storedProfiles[profile.id] {
            if updated.parentOnboarding == nil {
                updated.parentOnboarding = existing.parentOnboarding
            }
            if updated.colorHex == nil { updated.colorHex = existing.colorHex }
            if updated.stars == nil { updated.stars = existing.stars }
            if updated.lifetimeStars == nil { updated.lifetimeStars = existing.lifetimeStars }
            if updated.loginStreak == nil { updated.loginStreak = existing.loginStreak }
            if updated.lastActiveDay == nil { updated.lastActiveDay = existing.lastActiveDay }
        }
        if updated.role == .parent {
            updated.lifetimeStars = nil
            updated.loginStreak = nil
            updated.lastActiveDay = nil
        }
        storedProfiles[profile.id] = updated
    }

    func submitFeedback(message: String, userId: String) async throws {
        storedFeedbackSubmissions.append(
            FeedbackSubmission(
                id: UUID().uuidString,
                userId: userId,
                message: message,
                createdAt: Date()
            )
        )
    }

    func mockFeedbackSubmissions() -> [FeedbackSubmission] {
        storedFeedbackSubmissions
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
        let family = Family(
            id: id,
            name: name,
            ownerId: profile.id,
            inviteCode: "",
            members: [profile.id],
            state: .active,
            createdAt: Date()
        )
        storedFamilies[id] = family
        storedFamilyData[id] = FamilyDataSnapshot(family: family, kids: [], chores: [], rewards: [])
        storedFamilyWalletByFamily[id] = FamilyWallet(currencyCode: GiftCardCatalog.defaultCurrencyCode, availableMinor: 0, updatedAt: Date())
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
        guard family.state == .active else {
            throw NSError(domain: "MockFirestoreService", code: 410, userInfo: [NSLocalizedDescriptionKey: "This family is archived."])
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
        let remainingParentIds = parentIds.filter { $0 != profile.id }
        let leavingRole = profile.role ?? storedProfiles[profile.id]?.role

        if leavingRole == .parent && remainingParentIds.isEmpty {
            let memberIds = members.map(\.id)
            for memberId in memberIds {
                clearStoredMembership(for: memberId)
            }
            deleteStoredFamily(familyId: familyId)
            return
        }

        removeUserFromStoredFamilyContent(familyId: familyId, userId: profile.id)
        removeUserFromStoredFamilyMembership(
            familyId: familyId,
            userId: profile.id,
            replacementOwnerId: leavingRole == .parent ? remainingParentIds.first : nil
        )
        clearStoredMembership(for: profile.id)
    }

    func deleteAccountData(user profile: UserProfile) async throws {
        guard let familyId = profile.familyId else {
            storedProfiles.removeValue(forKey: profile.id)
            storedBillingCustomerIdByParent.removeValue(forKey: profile.id)
            return
        }

        let members = storedProfiles.values.filter { $0.familyId == familyId }
        let parentIds = members.filter { $0.role == .parent }.map(\.id)
        let isParentMember = parentIds.contains(profile.id) || profile.role == .parent
        let remainingParents = parentIds.filter { $0 != profile.id }
        let shouldDeleteFamily = isParentMember && remainingParents.isEmpty

        if shouldDeleteFamily {
            let remainingMemberIds = members.map(\.id).filter { $0 != profile.id }
            for memberId in remainingMemberIds {
                clearStoredMembership(for: memberId)
            }
            deleteStoredFamily(familyId: familyId)
            storedProfiles.removeValue(forKey: profile.id)
            storedBillingCustomerIdByParent.removeValue(forKey: profile.id)
            return
        }

        removeUserFromStoredFamilyContent(familyId: familyId, userId: profile.id)
        removeUserFromStoredFamilyMembership(
            familyId: familyId,
            userId: profile.id,
            replacementOwnerId: profile.role == .parent ? remainingParents.first : nil
        )
        storedProfiles.removeValue(forKey: profile.id)
        storedBillingCustomerIdByParent.removeValue(forKey: profile.id)
    }

    func fetchFamilySnapshot(familyId: String) async throws -> FamilyDataSnapshot {
        if let mockFamilySnapshotFetchErrorMessage {
            throw NSError(
                domain: "MockFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: mockFamilySnapshotFetchErrorMessage]
            )
        }
        guard let family = storedFamilies[familyId] else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Family not found."])
        }
        guard family.state == .active else {
            throw NSError(domain: "MockFirestoreService", code: 410, userInfo: [NSLocalizedDescriptionKey: "Family is archived."])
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

    func fetchFamilyWalletSnapshot(familyId: String) async throws -> FamilyWalletSnapshot {
        let wallet = storedFamilyWalletByFamily[familyId] ?? FamilyWallet(currencyCode: GiftCardCatalog.defaultCurrencyCode, availableMinor: 0)
        let ledger = (storedWalletLedgerByFamily[familyId] ?? []).sorted { $0.createdAt > $1.createdAt }
        return FamilyWalletSnapshot(wallet: wallet, ledger: ledger)
    }

    func fetchWalletTopUpRecord(familyId: String, topUpId: String) async throws -> WalletTopUpRecord? {
        storedWalletTopUpsByFamily[familyId]?[topUpId]
    }

    func fetchPredefinedChores() async throws -> [PredefinedChoreTemplate] {
        mockPredefinedChoreFetchCount += 1
        return storedPredefinedChoreTemplates
    }

    func fetchBonusValues() async throws -> ChoreBonusValues {
        mockBonusValuesFetchCount += 1
        if let mockBonusValuesFetchErrorMessage {
            throw NSError(
                domain: "MockFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: mockBonusValuesFetchErrorMessage]
            )
        }
        guard let storedBonusValues else {
            throw NSError(
                domain: "MockFirestoreService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "The bonus values config is unavailable."]
            )
        }
        return storedBonusValues
    }

    func fetchGiftCardCatalog(currencyCode: String) async throws -> [GiftCardCatalogItem] {
        mockGiftCardCatalogFetchCount += 1
        let normalizedCurrencyCode = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return storedGiftCardCatalogItems.filter {
            GiftCardCatalog.supportedCurrencyCode(from: $0.currencyCode) == normalizedCurrencyCode
        }
    }

    func fetchGiftCardVaultItems(familyId: String, userId: String, role: UserRole) async throws -> [GiftCardVaultItem] {
        let items = storedGiftCardVaultByFamily[familyId] ?? []
        switch role {
        case .parent:
            return items.sorted { $0.deliveredAt > $1.deliveredAt }
        case .kid:
            return items
                .filter { $0.kidId == userId }
                .sorted { $0.deliveredAt > $1.deliveredAt }
        }
    }

    func fetchUserRoleInFamily(familyId: String, userId: String) async throws -> UserRole? {
        guard let profile = storedProfiles[userId] else { return nil }
        guard storedFamilies[familyId]?.state == .active else { return nil }
        let inProfileFamily = profile.familyId == familyId
        let inFamilyArray = storedFamilies[familyId]?.members.contains(userId) == true
        let isMember = inProfileFamily || inFamilyArray
        guard isMember else { return nil }
        if let role = profile.role { return role }
        let isOwner = storedFamilies[familyId]?.ownerId == userId
        return isOwner ? .parent : nil
    }

    private func clearStoredMembership(for userId: String) {
        guard var memberProfile = storedProfiles[userId] else { return }
        memberProfile.familyId = nil
        memberProfile.role = nil
        if memberProfile.stars != nil {
            memberProfile.stars = 0
        }
        storedProfiles[userId] = memberProfile
    }

    private func removeUserFromStoredFamilyMembership(
        familyId: String,
        userId: String,
        replacementOwnerId: String?
    ) {
        guard var family = storedFamilies[familyId] else { return }
        family.members.removeAll { $0 == userId }
        if family.ownerId == userId, let replacementOwnerId {
            family.ownerId = replacementOwnerId
        }
        storedFamilies[familyId] = family
        if var snapshot = storedFamilyData[familyId] {
            snapshot.family = family
            snapshot.kids.removeAll { $0.id == userId }
            snapshot.parents.removeAll { $0.id == userId }
            storedFamilyData[familyId] = snapshot
        }
    }

    private func removeUserFromStoredFamilyContent(familyId: String, userId: String) {
        if var snapshot = storedFamilyData[familyId] {
            snapshot.kids.removeAll { $0.id == userId }
            snapshot.parents.removeAll { $0.id == userId }
            snapshot.chores = snapshot.chores.map { chore in
                var updated = chore
                updated.removeAssignee(userId)
                return updated
            }
            storedFamilyData[familyId] = snapshot
        }

        if var submissions = storedSubmissionsByFamily[familyId] {
            submissions.removeAll { $0.kidUid == userId }
            submissions = submissions.map { submission in
                guard submission.reviewerUid == userId else { return submission }
                var updated = submission
                updated.reviewerUid = nil
                return updated
            }
            storedSubmissionsByFamily[familyId] = submissions
        }

        if var history = storedHistoryByFamily[familyId] {
            history.removeAll { entry in
                entry.kidId == userId
            }
            history = history.map { entry in
                let decidedUid = entry.decidedByUid == userId ? nil : entry.decidedByUid
                let reversedUid = entry.reversedByUid == userId ? nil : entry.reversedByUid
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
                    choreId: entry.choreId,
                    assignmentDueDate: entry.assignmentDueDate,
                    rewardId: entry.rewardId,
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

        if var giftCards = storedGiftCardVaultByFamily[familyId] {
            giftCards.removeAll { $0.kidId == userId }
            storedGiftCardVaultByFamily[familyId] = giftCards
        }
    }

    private func deleteStoredFamily(familyId: String) {
        storedFamilies.removeValue(forKey: familyId)
        storedFamilyData.removeValue(forKey: familyId)
        storedSubmissionsByFamily.removeValue(forKey: familyId)
        storedHistoryByFamily.removeValue(forKey: familyId)
        storedFamilyWalletByFamily.removeValue(forKey: familyId)
        storedWalletLedgerByFamily.removeValue(forKey: familyId)
        storedWalletTopUpsByFamily.removeValue(forKey: familyId)
        storedGiftCardVaultByFamily.removeValue(forKey: familyId)
        reversedHistoryEntryIdsByFamily.removeValue(forKey: familyId)
        recordedChoreNotifications.removeAll { $0.familyId == familyId }
        storedInvitesByCode = storedInvitesByCode.filter { $0.value.familyId != familyId }
        storedParentColorsRemoveFamily(familyId: familyId)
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

    func adjustFamilyWallet(familyId: String, amountMinor: Int, note: String?) async throws -> FamilyWallet {
        if amountMinor > 0 {
            throw NSError(
                domain: "MockFirestoreService",
                code: 403,
                userInfo: [NSLocalizedDescriptionKey: "Positive wallet funding must use Stripe checkout."]
            )
        }
        var wallet = storedFamilyWalletByFamily[familyId] ?? FamilyWallet(currencyCode: GiftCardCatalog.defaultCurrencyCode, availableMinor: 0)
        let updatedBalance = wallet.availableMinor + amountMinor
        guard updatedBalance >= 0 else {
            throw NSError(domain: "MockFirestoreService", code: 409, userInfo: [NSLocalizedDescriptionKey: "Wallet balance cannot go below zero."])
        }

        wallet.availableMinor = updatedBalance
        wallet.updatedAt = Date()
        storedFamilyWalletByFamily[familyId] = wallet

        let type: WalletLedgerType = amountMinor >= 0 ? .topUp : .adjustment
        let entry = WalletLedgerEntry(
            type: type,
            amountMinor: amountMinor,
            balanceAfterMinor: updatedBalance,
            currencyCode: wallet.currencyCode,
            note: note,
            createdAt: Date()
        )
        var ledger = storedWalletLedgerByFamily[familyId] ?? []
        ledger.insert(entry, at: 0)
        storedWalletLedgerByFamily[familyId] = ledger
        return wallet
    }

    func createWalletPaymentMethodsSession(familyId: String, parentUid: String) async throws -> WalletPaymentMethodsSession {
        let customerId = try ensureBillingCustomerId(familyId: familyId, parentUid: parentUid)
        return WalletPaymentMethodsSession(
            publishableKey: "pk_test_mock_chorequest",
            customerId: customerId,
            customerSessionClientSecret: "cuss_mock_\(UUID().uuidString)"
        )
    }

    func createWalletPaymentMethodSetupIntent(familyId: String, parentUid: String) async throws -> WalletPaymentMethodSetupIntentSession {
        _ = try ensureBillingCustomerId(familyId: familyId, parentUid: parentUid)
        return WalletPaymentMethodSetupIntentSession(
            setupIntentClientSecret: "seti_mock_\(UUID().uuidString)_secret_\(UUID().uuidString)"
        )
    }

    func createWalletTopUpCheckoutSession(familyId: String, parentUid: String, amountMinor: Int) async throws -> WalletTopUpCheckoutSession {
        guard amountMinor >= 1_000 else {
            throw NSError(
                domain: "MockFirestoreService",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: "Minimum wallet top-up is $10.00."]
            )
        }
        let customerId = try ensureBillingCustomerId(familyId: familyId, parentUid: parentUid)
        let wallet = storedFamilyWalletByFamily[familyId] ?? FamilyWallet(currencyCode: GiftCardCatalog.defaultCurrencyCode, availableMinor: 0)
        guard wallet.currencyCode == GiftCardCatalog.defaultCurrencyCode else {
            throw NSError(
                domain: "MockFirestoreService",
                code: 409,
                userInfo: [NSLocalizedDescriptionKey: "Wallet top-up currency must be CAD in v1."]
            )
        }

        let topUpId = UUID().uuidString
        let paymentIntentId = "pi_mock_\(UUID().uuidString)"
        let now = Date()
        let record = WalletTopUpRecord(
            id: topUpId,
            familyId: familyId,
            parentUid: parentUid,
            amountMinor: amountMinor,
            currencyCode: wallet.currencyCode,
            status: .pending,
            stripePaymentIntentId: paymentIntentId,
            createdAt: now,
            updatedAt: now
        )
        var topUps = storedWalletTopUpsByFamily[familyId] ?? [:]
        topUps[topUpId] = record
        storedWalletTopUpsByFamily[familyId] = topUps

        return WalletTopUpCheckoutSession(
            publishableKey: "pk_test_mock_chorequest",
            paymentIntentClientSecret: "\(paymentIntentId)_secret_\(UUID().uuidString)",
            customerId: customerId,
            customerSessionClientSecret: "cuss_mock_\(UUID().uuidString)",
            topUpId: topUpId
        )
    }

    func resolveWalletTopUp(
        familyId: String,
        topUpId: String,
        status: WalletTopUpStatus,
        stripePaymentIntentId: String? = nil,
        failureMessage: String? = nil
    ) async throws -> WalletTopUpRecord {
        guard var topUps = storedWalletTopUpsByFamily[familyId],
              var record = topUps[topUpId] else {
            throw NSError(domain: "MockFirestoreService", code: 404, userInfo: [NSLocalizedDescriptionKey: "Wallet top-up record not found."])
        }

        if record.status == .succeeded {
            return record
        }

        record.updatedAt = Date()
        if let stripePaymentIntentId {
            record.stripePaymentIntentId = stripePaymentIntentId
        }

        switch status {
        case .pending:
            record.status = .pending
            record.failureMessage = nil
        case .succeeded:
            var wallet = storedFamilyWalletByFamily[familyId] ?? FamilyWallet(currencyCode: record.currencyCode, availableMinor: 0)
            wallet.availableMinor += record.amountMinor
            wallet.updatedAt = Date()
            storedFamilyWalletByFamily[familyId] = wallet

            let entry = WalletLedgerEntry(
                id: UUID(uuidString: record.id) ?? UUID(),
                type: .topUp,
                amountMinor: record.amountMinor,
                balanceAfterMinor: wallet.availableMinor,
                currencyCode: record.currencyCode,
                note: "Stripe top-up",
                topUpId: record.id,
                stripePaymentIntentId: record.stripePaymentIntentId,
                createdAt: Date(),
                createdByUid: record.parentUid
            )
            var ledger = storedWalletLedgerByFamily[familyId] ?? []
            ledger.removeAll { $0.topUpId == record.id }
            ledger.insert(entry, at: 0)
            storedWalletLedgerByFamily[familyId] = ledger

            record.status = .succeeded
            record.completedAt = Date()
            record.failureMessage = nil
        case .failed, .canceled:
            record.status = status
            record.failureMessage = failureMessage
        }

        topUps[topUpId] = record
        storedWalletTopUpsByFamily[familyId] = topUps
        return record
    }

    private func ensureBillingCustomerId(familyId: String, parentUid: String) throws -> String {
        guard let profile = storedProfiles[parentUid], profile.familyId == familyId, profile.role == .parent else {
            throw NSError(
                domain: "MockFirestoreService",
                code: 403,
                userInfo: [NSLocalizedDescriptionKey: "Only parents in the family can fund the wallet."]
            )
        }
        if let customerId = storedBillingCustomerIdByParent[parentUid] {
            return customerId
        }
        let customerId = "cus_mock_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        storedBillingCustomerIdByParent[parentUid] = customerId
        return customerId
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
        let list = storedSubmissionsByFamily[familyId] ?? []
        let currentChore = submission.choreId.flatMap { choreId in
            storedFamilyData[familyId]?.chores.first(where: { $0.id == choreId })
        }

        try validateChoreSubmission(
            submission,
            currentChore: currentChore,
            existingSubmissions: list,
            domain: "MockFirestoreService"
        )

        var updatedList = list
        updatedList.append(submission)
        storedSubmissionsByFamily[familyId] = updatedList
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
        if existing.type == .rewardRedeemed,
           let submissionId = existing.submissionId,
           storedGiftCardVaultByFamily[familyId]?.contains(where: { $0.submissionId == submissionId }) == true {
            throw NSError(domain: "MockFirestoreService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Gift card rewards cannot be reversed."])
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
            assignmentDueDate: existing.assignmentDueDate,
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

    func processOverdueChorePenalty(
        familyId: String,
        choreId: UUID,
        kidId: String,
        expectedDueDate: Date,
        rescheduledDueDate: Date?
    ) async throws -> OverdueChorePenaltyProcessingResult {
        guard !kidId.isEmpty else {
            throw NSError(
                domain: "MockFirestoreService",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "Kid id is required for overdue processing."]
            )
        }

        let historyEntryId = overduePenaltyHistoryEntryId(choreId: choreId, kidId: kidId, dueDate: expectedDueDate)
        let today = Calendar.current.startOfDay(for: Date())
        let historyAlreadyRecorded = storedHistoryByFamily[familyId]?.contains(where: { $0.id == historyEntryId }) == true

        guard var snapshot = storedFamilyData[familyId] else {
            return OverdueChorePenaltyProcessingResult(didProcess: false, appliedPenalty: 0, resolvedDueDate: nil)
        }
        guard let choreIndex = snapshot.chores.firstIndex(where: { $0.id == choreId }) else {
            return OverdueChorePenaltyProcessingResult(didProcess: false, appliedPenalty: 0, resolvedDueDate: nil)
        }

        var chore = snapshot.chores[choreIndex]
        let currentDueDate = chore.dueDate(for: kidId)

        if historyAlreadyRecorded {
            if currentDueDate == expectedDueDate,
               Calendar.current.startOfDay(for: expectedDueDate) < today {
                if let rescheduledDueDate {
                    chore.setDueDate(rescheduledDueDate, for: kidId)
                } else {
                    chore.removeAssignee(kidId)
                }

                if chore.frequency == .once, chore.assignees.isEmpty {
                    snapshot.chores.remove(at: choreIndex)
                } else {
                    snapshot.chores[choreIndex] = chore
                }
                storedFamilyData[familyId] = snapshot

                return OverdueChorePenaltyProcessingResult(
                    didProcess: false,
                    appliedPenalty: 0,
                    resolvedDueDate: rescheduledDueDate
                )
            }

            return OverdueChorePenaltyProcessingResult(
                didProcess: false,
                appliedPenalty: 0,
                resolvedDueDate: currentDueDate
            )
        }

        guard let currentDueDate, currentDueDate == expectedDueDate else {
            return OverdueChorePenaltyProcessingResult(
                didProcess: false,
                appliedPenalty: 0,
                resolvedDueDate: currentDueDate
            )
        }

        guard Calendar.current.startOfDay(for: currentDueDate) < today else {
            return OverdueChorePenaltyProcessingResult(
                didProcess: false,
                appliedPenalty: 0,
                resolvedDueDate: currentDueDate
            )
        }

        let appliedPenalty = try await updateKidStars(
            kidId: kidId,
            delta: -chore.punishmentStars,
            familyId: familyId
        )

        let entry = HistoryEntry(
            id: historyEntryId,
            type: .choreMissed,
            kidId: kidId,
            title: chore.name,
            icon: chore.icon,
            amount: appliedPenalty,
            choreId: chore.id,
            assignmentDueDate: expectedDueDate,
            note: overduePenaltyHistoryNote(for: expectedDueDate)
        )
        var history = storedHistoryByFamily[familyId] ?? []
        history.append(entry)
        storedHistoryByFamily[familyId] = history

        if let rescheduledDueDate {
            chore.setDueDate(rescheduledDueDate, for: kidId)
        } else {
            chore.removeAssignee(kidId)
        }

        if chore.frequency == .once, chore.assignees.isEmpty {
            snapshot.chores.remove(at: choreIndex)
        } else {
            snapshot.chores[choreIndex] = chore
        }
        storedFamilyData[familyId] = snapshot

        return OverdueChorePenaltyProcessingResult(
            didProcess: true,
            appliedPenalty: appliedPenalty,
            resolvedDueDate: rescheduledDueDate
        )
    }

    func fetchSubmissions(familyId: String) async throws -> [Submission] {
        return (storedSubmissionsByFamily[familyId] ?? []).sorted { $0.createdAt > $1.createdAt }
    }

    func updateSubmissionStatus(
        familyId: String,
        submissionId: UUID,
        status: SubmissionStatus,
        rejectionReason: String?,
        giftCardFulfillment: GiftCardFulfillment?
    ) async throws {
        guard status != .pending else { return }
        var list = storedSubmissionsByFamily[familyId] ?? []
        guard let idx = list.firstIndex(where: { $0.id == submissionId }) else { return }

        var submission = list[idx]
        submission.status = status
        submission.reviewedAt = Date()
        submission.decisionNote = rejectionReason

        let now = Date()
        let snapshot = storedFamilyData[familyId]
        var amount = 0
        var entryIcon: String?
        var entryNote = rejectionReason
        var assignmentDueDate = submission.assignmentDueDate
        let currentChore = submission.choreId.flatMap { choreId in
            snapshot?.chores.first(where: { $0.id == choreId })
        }
        let currentReward = submission.rewardId.flatMap { rewardId in
            snapshot?.rewards.first(where: { $0.id == rewardId })
        }
        let earnedBonusStars = max(0, submission.bonusStars ?? 0)
        let fallbackSubmissionRewardStars = max(0, submission.rewardStars ?? 0)
        let fallbackBaseRewardStars = max(
            0,
            submission.baseRewardStars ?? (fallbackSubmissionRewardStars - earnedBonusStars)
        )
        let resolvedChoreName = currentChore?.name ?? submission.choreName ?? "Chore"
        let resolvedChoreRewardStars = (currentChore?.rewardStars ?? fallbackBaseRewardStars) + earnedBonusStars
        let resolvedRewardName = currentReward?.name ?? submission.rewardName ?? submission.giftCardConfig?.brandName ?? "Reward"
        let resolvedRewardKind = currentReward?.kind ?? submission.rewardKind ?? .standard
        let resolvedRewardCost = max(0, currentReward?.cost ?? submission.rewardCost ?? 0)
        let resolvedGiftCardConfig = resolvedRewardKind == .giftCard
            ? (currentReward?.giftCardConfig ?? submission.giftCardConfig)
            : nil

        switch submission.type {
        case .chore:
            let stars = resolvedChoreRewardStars
            if status == .approved {
                if let choreId = submission.choreId {
                    assignmentDueDate = advanceStoredApprovedChore(
                        familyId: familyId,
                        choreId: choreId,
                        approvedKidId: submission.kidUid,
                        asOf: now
                    )
                }
                amount = try await updateKidStars(kidId: submission.kidUid, delta: stars, familyId: familyId)
            }
            entryIcon = currentChore?.icon
            if status == .approved {
                entryNote = "Approved"
            }
        case .reward:
            let cost = resolvedRewardCost
            entryIcon = currentReward?.icon

            if status == .approved && resolvedRewardKind == .giftCard {
                guard let giftCardConfig = resolvedGiftCardConfig else {
                    throw NSError(domain: "MockFirestoreService", code: 422, userInfo: [NSLocalizedDescriptionKey: "Gift card configuration missing from submission."])
                }
                let rewardName = resolvedRewardName
                let faceValueMinor = giftCardConfig.displayValueMinor
                let serviceFeeMinor = giftCardConfig.serviceFeeMinor
                let walletChargeMinor = giftCardConfig.walletChargeMinor
                var wallet = storedFamilyWalletByFamily[familyId] ?? FamilyWallet(currencyCode: giftCardConfig.currencyCode, availableMinor: 0)
                if wallet.currencyCode != giftCardConfig.currencyCode {
                    throw NSError(domain: "MockFirestoreService", code: 409, userInfo: [NSLocalizedDescriptionKey: "Gift card currency does not match the family wallet currency."])
                }
                guard wallet.availableMinor >= walletChargeMinor else {
                    throw NSError(domain: "MockFirestoreService", code: 409, userInfo: [NSLocalizedDescriptionKey: "Insufficient wallet balance to fulfill this gift card."])
                }
                if giftCardConfig.isProviderBacked && giftCardConfig.currencyCode != GiftCardCatalog.defaultCurrencyCode {
                    throw NSError(
                        domain: "MockFirestoreService",
                        code: 409,
                        userInfo: [NSLocalizedDescriptionKey: "GiftBit gift cards currently support only CAD."]
                    )
                }

                let fulfillment: GiftCardFulfillment
                let providerCampaignId: String?
                let providerRequestId: String?

                if giftCardConfig.isProviderBacked {
                    let currencyCode = giftCardConfig.currencyCode
                    let existingOperationId = submission.id.uuidString
                    let existingCampaignId = "giftbit-campaign-\(submission.id.uuidString.lowercased())"

                    if !storedGiftBitOperationIds.contains(existingOperationId) {
                        var availableProviderFunds = mockGiftBitAvailableFundsMinorByCurrency[currencyCode] ?? 0
                        var pendingProviderFunds = mockGiftBitPendingFundsMinorByCurrency[currencyCode] ?? 0
                        let availableAndPendingProviderFunds = availableProviderFunds + pendingProviderFunds
                        if availableAndPendingProviderFunds < mockGiftBitReplenishThresholdMinor {
                            if mockGiftBitFundingShouldFail {
                                throw NSError(
                                    domain: "MockFirestoreService",
                                    code: 502,
                                    userInfo: [NSLocalizedDescriptionKey: "GiftBit funding failed."]
                                )
                            }
                            let replenishmentAmount = min(
                                mockGiftBitReplenishAmountMinor,
                                max(0, mockGiftBitMaximumAvailableFundsMinor - availableAndPendingProviderFunds)
                            )
                            availableProviderFunds += replenishmentAmount
                            mockGiftBitAvailableFundsMinorByCurrency[currencyCode] = availableProviderFunds
                        }

                        if mockGiftBitOrderShouldFail {
                            throw NSError(
                                domain: "MockFirestoreService",
                                code: 502,
                                userInfo: [NSLocalizedDescriptionKey: "GiftBit order failed."]
                            )
                        }

                        if availableProviderFunds < faceValueMinor, pendingProviderFunds > 0 {
                            availableProviderFunds += pendingProviderFunds
                            pendingProviderFunds = 0
                            mockGiftBitAvailableFundsMinorByCurrency[currencyCode] = availableProviderFunds
                            mockGiftBitPendingFundsMinorByCurrency[currencyCode] = pendingProviderFunds
                        }

                        guard availableProviderFunds >= faceValueMinor else {
                            throw NSError(
                                domain: "MockFirestoreService",
                                code: 409,
                                userInfo: [NSLocalizedDescriptionKey: "GiftBit account has insufficient funds."]
                            )
                        }
                        mockGiftBitAvailableFundsMinorByCurrency[currencyCode] = availableProviderFunds - faceValueMinor
                        storedGiftBitOperationIds.insert(existingOperationId)
                    }

                    fulfillment = GiftCardFulfillment(
                        claimURL: "https://testbed.giftbit.com/direct/\(submission.id.uuidString.lowercased())",
                        note: "Ordered through GiftBit",
                        providerMetadata: [
                            "provider": GiftCardProvider.giftbit.rawValue,
                            "brandCode": giftCardConfig.brandCode ?? "",
                            "providerRequestId": existingOperationId,
                            "providerCampaignId": existingCampaignId
                        ]
                    )
                    providerCampaignId = existingCampaignId
                    providerRequestId = existingOperationId
                } else {
                    let sanitizedFulfillment = giftCardFulfillment?.sanitized ?? GiftCardFulfillment()
                    guard sanitizedFulfillment.hasUsableDelivery else {
                        throw NSError(domain: "MockFirestoreService", code: 422, userInfo: [NSLocalizedDescriptionKey: "Gift card fulfillment details are required."])
                    }
                    fulfillment = sanitizedFulfillment
                    providerCampaignId = nil
                    providerRequestId = nil
                }

                wallet.availableMinor -= walletChargeMinor
                wallet.updatedAt = now
                storedFamilyWalletByFamily[familyId] = wallet

                let ledgerEntry = WalletLedgerEntry(
                    id: submission.id,
                    type: .giftCardDebit,
                    amountMinor: -walletChargeMinor,
                    balanceAfterMinor: wallet.availableMinor,
                    currencyCode: wallet.currencyCode,
                    note: fulfillment.note.isEmpty ? (giftCardConfig.isProviderBacked ? "Ordered through GiftBit" : "Gift card delivered") : fulfillment.note,
                    provider: giftCardConfig.provider,
                    brandName: giftCardConfig.brandName,
                    faceValueMinor: faceValueMinor,
                    serviceFeeMinor: serviceFeeMinor,
                    walletChargeMinor: walletChargeMinor,
                    providerCampaignId: providerCampaignId,
                    providerRequestId: providerRequestId,
                    submissionId: submission.id,
                    rewardId: submission.rewardId,
                    kidId: submission.kidUid,
                    rewardName: rewardName,
                    createdAt: now
                )
                var ledger = storedWalletLedgerByFamily[familyId] ?? []
                ledger.removeAll { $0.id == submission.id }
                ledger.insert(ledgerEntry, at: 0)
                storedWalletLedgerByFamily[familyId] = ledger

                let vaultItem = GiftCardVaultItem(
                    id: submission.id,
                    kidId: submission.kidUid,
                    familyId: familyId,
                    rewardId: submission.rewardId,
                    submissionId: submission.id,
                    rewardName: rewardName,
                    brandName: giftCardConfig.brandName,
                    provider: giftCardConfig.provider,
                    brandCode: giftCardConfig.brandCode,
                    brandImageURL: giftCardConfig.brandImageURL,
                    status: .available,
                    maskedCode: fulfillment.maskedCode,
                    claimURL: fulfillment.claimURL.isEmpty ? nil : fulfillment.claimURL,
                    code: fulfillment.code.isEmpty ? nil : fulfillment.code,
                    pin: fulfillment.pin.isEmpty ? nil : fulfillment.pin,
                    currencyCode: giftCardConfig.currencyCode,
                    valueMinor: faceValueMinor,
                    serviceFeeMinor: serviceFeeMinor,
                    walletChargeMinor: walletChargeMinor,
                    note: fulfillment.note.isEmpty ? nil : fulfillment.note,
                    deliveredAt: now,
                    providerCampaignId: providerCampaignId,
                    providerRequestId: providerRequestId,
                    providerMetadata: fulfillment.providerMetadata
                )
                var vaultItems = storedGiftCardVaultByFamily[familyId] ?? []
                vaultItems.removeAll { $0.id == submission.id }
                vaultItems.append(vaultItem)
                storedGiftCardVaultByFamily[familyId] = vaultItems.sorted { $0.deliveredAt > $1.deliveredAt }
                amount = try await updateKidStars(kidId: submission.kidUid, delta: -cost, familyId: familyId)
                entryNote = fulfillment.note.isEmpty ? (giftCardConfig.isProviderBacked ? "Ordered through GiftBit" : "Gift card delivered") : fulfillment.note
            } else if status == .approved {
                amount = try await updateKidStars(kidId: submission.kidUid, delta: -cost, familyId: familyId)
                entryNote = "Reward fulfilled"
            } else if status == .rejected {
                entryNote = rejectionReason ?? "Parent declined"
            }
        }

        list.remove(at: idx)
        storedSubmissionsByFamily[familyId] = list

        if status == .approved, submission.type == .chore, amount > 0, var profile = storedProfiles[submission.kidUid] {
            let currentLifetime = profile.lifetimeStars ?? 0
            profile.lifetimeStars = currentLifetime + amount
            storedProfiles[submission.kidUid] = profile
        }

        let entry = HistoryEntry(
            type: submission.type == .chore ? .choreCompleted : .rewardRedeemed,
            kidId: submission.kidUid,
            title: submission.type == .chore ? resolvedChoreName : resolvedRewardName,
            icon: entryIcon,
            amount: amount,
            timestamp: now,
            submissionId: submission.id,
            choreId: submission.choreId,
            assignmentDueDate: assignmentDueDate,
            rewardId: submission.rewardId,
            photoURL: submission.photoURL,
            result: status,
            decidedByUid: submission.reviewerUid,
            note: entryNote
        )
        var history = storedHistoryByFamily[familyId] ?? []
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

    private func advanceStoredApprovedChore(
        familyId: String,
        choreId: UUID,
        approvedKidId: String,
        asOf now: Date
    ) -> Date? {
        guard var snapshot = storedFamilyData[familyId],
              let index = snapshot.chores.firstIndex(where: { $0.id == choreId }) else {
            return nil
        }

        var chore = snapshot.chores[index]
        let approvedDueDate = chore.dueDate(for: approvedKidId)
        switch chore.frequency {
        case .once:
            chore.removeAssignee(approvedKidId)
            chore.paused = false
        case .daily, .weekly, .monthly:
            let currentDueDate = approvedDueDate ?? chore.dueDate
            chore.setDueDate(
                nextStoredDueDate(for: chore.frequency, from: currentDueDate, asOf: now),
                for: approvedKidId
            )
            chore.paused = false
        }

        snapshot.chores[index] = chore
        storedFamilyData[familyId] = snapshot
        return approvedDueDate
    }

    private func nextStoredDueDate(for frequency: Chore.Frequency, from current: Date, asOf now: Date) -> Date {
        guard frequency != .once else { return current }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        var candidate = current

        func advance(_ value: Date) -> Date {
            switch frequency {
            case .daily:
                return calendar.date(byAdding: .day, value: 1, to: value) ?? value
            case .weekly:
                return calendar.date(byAdding: .day, value: 7, to: value) ?? value
            case .monthly:
                return calendar.date(byAdding: .month, value: 1, to: value) ?? value
            case .once:
                return value
            }
        }

        candidate = advance(candidate)
        guard candidate != current else { return current }

        while calendar.startOfDay(for: candidate) <= today {
            let advanced = advance(candidate)
            guard advanced != candidate else { return candidate }
            candidate = advanced
        }

        return candidate
    }

    private func storedParentColorsRemoveFamily(familyId: String) {
        // Placeholder for parity with the Firebase-backed service.
    }
}
