import Foundation
import Combine
import SwiftUI
#if canImport(AuthenticationServices)
import AuthenticationServices
#endif
#if canImport(GoogleSignIn)
import GoogleSignIn
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(StripePaymentSheet)
import StripePaymentSheet
#endif

enum FeedbackSubmissionError: LocalizedError {
    case emptyMessage
    case missingProfile

    var errorDescription: String? {
        switch self {
        case .emptyMessage:
            return "Enter feedback before sending."
        case .missingProfile:
            return "Unable to identify the current user."
        }
    }
}

@MainActor
final class AppSessionViewModel: ObservableObject {
    static let signInCancelledMessage = "Sign In Cancelled"

    enum FlowState: Equatable {
        case loading
        case unauthenticated
        case profileSetup(AuthenticatedUser)
        case choosingRole(UserProfile)
        case parent(UserProfile)
        case kid(UserProfile)
        case loadFailed(String)
    }

    @Published private(set) var state: FlowState = .loading
    @Published private(set) var isProcessing = false
    @Published private(set) var profile: UserProfile?
    @Published private(set) var currentFamily: Family?
    @Published private(set) var familyWallet: FamilyWallet = .empty
    @Published private(set) var walletLedger: [WalletLedgerEntry] = []
    @Published private(set) var giftCardVaultItems: [GiftCardVaultItem] = []
    @Published private(set) var choreBonusValues: ChoreBonusValues = .empty
    @Published var errorMessage: String?
    /// The device's notification permission, as last read (see refreshNotificationPermission()).
    @Published private(set) var notificationPermission: PushNotificationService.Permission = .notDetermined
    /// True when the app should explain notifications before iOS asks for permission.
    @Published private(set) var isNotificationPrimerPending = false
    @Published var infoMessage: String?

    private let authService: AuthService
    private let firestoreService: FirestoreService
    private let storageService: StorageService
    private let familyViewModel: FamilyViewModel
    private let choresViewModel: ChoresViewModel
    private let rewardsViewModel: RewardsViewModel
    private let pushService: PushNotificationService
    private let shouldBootstrapOnInit: Bool
    private let shouldProcessOverdueChoresAutomatically: Bool

    private var cancellables = Set<AnyCancellable>()
    private var isSyncSuspended = false
    private var isProcessingOverdue = false
    private var cachedPredefinedChores: [PredefinedChoreTemplate]?
    private var cachedBonusValues: ChoreBonusValues?
    private var cachedGiftCardCatalogByCurrency: [String: [GiftCardCatalogItem]] = [:]
    private var didResolvePredefinedChoresForSession = false
    private var didResolveBonusValuesForSession = false
    private var didResolveGiftCardCatalogCurrencies = Set<String>()
    private var didScheduleParentConfigPreload = false
    private var predefinedChoresFetchTask: Task<[PredefinedChoreTemplate], Never>?
    private var bonusValuesFetchTask: Task<ChoreBonusValues, Error>?
    private var giftCardCatalogFetchTasksByCurrency: [String: Task<[GiftCardCatalogItem], Never>] = [:]
    @Published private(set) var predefinedChoresLoadErrorMessage: String?
    @Published private(set) var giftCardCatalogLoadErrorMessage: String?

    var activeParentOnboarding: ParentOnboardingState? {
        guard let profile, profile.role == .parent else { return nil }
        guard let onboarding = profile.parentOnboarding else { return nil }
        guard onboarding.version == ParentOnboardingState.currentVersion else { return nil }
        guard onboarding.completedAt == nil else { return nil }
        guard let familyId = profile.familyId, onboarding.familyId == familyId else { return nil }
        return onboarding
    }

    var currentParentOnboardingStep: ParentOnboardingStep? {
        activeParentOnboarding?.firstUnfinishedStep
    }

    var isParentOnboardingActive: Bool {
        activeParentOnboarding != nil
    }

    func isParentOnboardingStepFinished(_ step: ParentOnboardingStep) -> Bool {
        profile?.parentOnboarding?.isStepFinished(step) == true
    }

    var shouldPresentGlobalErrorAlert: Bool {
        guard let errorMessage else { return false }
        return errorMessage != Self.signInCancelledMessage
    }

    convenience init(
        familyViewModel: FamilyViewModel,
        choresViewModel: ChoresViewModel,
        rewardsViewModel: RewardsViewModel,
        pushService: PushNotificationService? = nil,
        shouldBootstrapOnInit: Bool = true,
        shouldProcessOverdueChoresAutomatically: Bool = true
    ) {
        self.init(
            authService: AuthServiceFactory.make(),
            firestoreService: FirestoreServiceFactory.make(),
            storageService: StorageServiceFactory.make(),
            familyViewModel: familyViewModel,
            choresViewModel: choresViewModel,
            rewardsViewModel: rewardsViewModel,
            pushService: pushService,
            shouldBootstrapOnInit: shouldBootstrapOnInit,
            shouldProcessOverdueChoresAutomatically: shouldProcessOverdueChoresAutomatically
        )
    }

    init(
        authService: AuthService,
        firestoreService: FirestoreService,
        storageService: StorageService,
        familyViewModel: FamilyViewModel,
        choresViewModel: ChoresViewModel,
        rewardsViewModel: RewardsViewModel,
        pushService: PushNotificationService? = nil,
        shouldBootstrapOnInit: Bool = true,
        shouldProcessOverdueChoresAutomatically: Bool = true
    ) {
        self.authService = authService
        self.firestoreService = firestoreService
        self.storageService = storageService
        self.familyViewModel = familyViewModel
        self.choresViewModel = choresViewModel
        self.rewardsViewModel = rewardsViewModel
        // Resolved here rather than as a default argument: default arguments are evaluated
        // outside the main actor, and PushNotificationService.shared is main-actor isolated.
        self.pushService = pushService ?? .shared
        self.shouldBootstrapOnInit = shouldBootstrapOnInit
        self.shouldProcessOverdueChoresAutomatically = shouldProcessOverdueChoresAutomatically
        if shouldBootstrapOnInit {
            Task { await bootstrap() }
        }
        setUpSync()
    }

    func bootstrap() async {
        state = .loading
        clearFamilyData()
        if let user = authService.currentUser {
            await loadSession(for: user)
        } else {
            state = .unauthenticated
        }
    }

    /// Retries loading the signed-in user's session after a transient failure.
    func retryLoadSession() {
        Task { await bootstrap() }
    }

    func signInWithApple() {
        Task {
            await authenticate(using: { try await self.authService.signInWithApple() })
        }
    }

    func signInWithGoogle() {
        Task {
            #if canImport(UIKit)
            let controller = Self.presentingController()
            #else
            let controller: UIViewController? = nil
            #endif
            await authenticate(using: { try await self.authService.signInWithGoogle(presentingController: controller) })
        }
    }

    func signInWithEmail(_ email: String, password: String) {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !trimmedPassword.isEmpty else {
            errorMessage = "Enter both email and password."
            return
        }

        clearError()
        Task {
            await authenticate(using: {
                try await self.authService.signInWithEmail(trimmedEmail, password: trimmedPassword)
            })
        }
    }

    func signUpWithEmail(_ email: String, password: String) {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !trimmedPassword.isEmpty else {
            errorMessage = "Enter both email and password."
            return
        }

        clearError()
        Task {
            await authenticate(using: {
                try await self.authService.signUpWithEmail(trimmedEmail, password: trimmedPassword)
            })
        }
    }

    func completeProfileSetup(displayName: String) {
        guard case let .profileSetup(user) = state else { return }
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        Task {
            await setProcessing(true)
            do {
                let profile = UserProfile(id: user.id, displayName: trimmed, lifetimeStars: 0)
                try await firestoreService.saveUserProfile(profile)
                self.profile = profile
                state = .choosingRole(profile)
            } catch {
                handle(error)
            }
            await setProcessing(false)
        }
    }

    func createFamily(named name: String) {
        guard let profile else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        Task {
            await setProcessing(true)
            do {
                let family = try await firestoreService.createFamily(named: trimmed, owner: profile)
                var updatedProfile = profile
                updatedProfile.familyId = family.id
                updatedProfile.role = .parent
                try await firestoreService.saveUserProfile(updatedProfile)
                applyProfile(updatedProfile)
                try await startParentOnboardingIfNeeded(forNewFamilyId: family.id)
                await loadFamilyData(familyId: family.id)
                if let profile = self.profile {
                    state = .parent(profile)
                }
                scheduleParentConfigPreloadIfNeeded()
                registerPushNotificationsIfNeeded()
            } catch {
                handle(error)
            }
            await setProcessing(false)
        }
    }

    func startParentOnboardingIfNeeded(forNewFamilyId familyId: String) async throws {
        guard var profile else { return }
        guard profile.role == .parent else { return }
        if profile.parentOnboarding?.completedAt != nil {
            return
        }

        profile.parentOnboarding = ParentOnboardingState.started(for: familyId)
        try await persistProfile(profile)
    }

    func completeParentOnboardingStep(_ step: ParentOnboardingStep) async throws {
        guard var onboarding = activeParentOnboarding else { return }
        onboarding.markCompleted(step)
        try await persistParentOnboarding(onboarding)
        if onboarding.isFinished {
            try await completeParentOnboarding()
        }
    }

    func skipParentOnboardingStep(_ step: ParentOnboardingStep) async throws {
        guard var onboarding = activeParentOnboarding else { return }
        onboarding.markSkipped(step)
        try await persistParentOnboarding(onboarding)
        if onboarding.isFinished {
            try await completeParentOnboarding()
        }
    }

    func completeParentOnboarding() async throws {
        guard var profile else { return }
        guard var onboarding = profile.parentOnboarding else { return }
        onboarding.completedAt = onboarding.completedAt ?? Date()
        profile.parentOnboarding = onboarding
        try await persistProfile(profile)
    }

    func addStarterChores(from templates: [PredefinedChoreTemplate]) async throws {
        guard let profile, profile.role == .parent, let familyId = profile.familyId else {
            throw NSError(domain: "AppSessionViewModel", code: 403, userInfo: [NSLocalizedDescriptionKey: "Only parents can add starter chores."])
        }

        let dueDate = Calendar.current.startOfDay(for: Date())
        var seen = Set<String>()
        let starterChores = templates.compactMap { template -> Chore? in
            let name = template.trimmedName
            let icon = template.trimmedIcon
            let key = "\(name.lowercased())|\(icon)"
            guard !name.isEmpty, !seen.contains(key) else { return nil }
            seen.insert(key)
            return Chore(
                name: name,
                assignees: [],
                dueDate: dueDate,
                rewardStars: 10,
                punishmentStars: 5,
                frequency: .daily,
                icon: icon.isEmpty ? "🧹" : icon
            )
        }

        guard !starterChores.isEmpty else { return }
        let updatedChores = choresViewModel.chores + starterChores
        try await firestoreService.saveChores(updatedChores, familyId: familyId)
        await loadFamilyData(familyId: familyId)
    }

    func addStarterGiftCardRewards(from items: [GiftCardCatalogItem]) async throws {
        guard let profile, profile.role == .parent, let familyId = profile.familyId else {
            throw NSError(domain: "AppSessionViewModel", code: 403, userInfo: [NSLocalizedDescriptionKey: "Only parents can add starter rewards."])
        }

        let starterRewards = items.compactMap { item -> Reward? in
            guard let valueMinor = defaultStarterGiftCardValueMinor(for: item) else { return nil }
            return Reward(
                name: item.displayName,
                cost: starterGiftCardRewardCost(forMinor: valueMinor),
                details: "",
                icon: item.fallbackRewardIcon,
                kind: .giftCard,
                giftCardConfig: GiftCardConfig(
                    provider: item.provider,
                    brandCode: item.brandCode,
                    brandImageURL: item.brandImageURL,
                    brandName: item.displayName,
                    displayValueMinor: valueMinor,
                    currencyCode: item.currencyCode
                )
            )
        }

        guard !starterRewards.isEmpty else { return }
        let updatedRewards = rewardsViewModel.rewards + starterRewards
        try await firestoreService.saveRewards(updatedRewards, familyId: familyId)
        await loadFamilyData(familyId: familyId)
    }

    func joinFamily(withCode code: String) {
        guard let profile else { return }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        Task {
            await setProcessing(true)
            do {
                let result = try await firestoreService.joinFamily(withInviteCode: trimmed, user: profile)
                var updatedProfile = profile
                updatedProfile.familyId = result.family.id
                updatedProfile.role = result.role
                if result.role == .kid {
                    updatedProfile.stars = 0
                    updatedProfile.lifetimeStars = 0
                } else {
                    updatedProfile.stars = nil
                    updatedProfile.lifetimeStars = nil
                }
                try await firestoreService.saveUserProfile(updatedProfile)
                self.profile = updatedProfile
                await loadFamilyData(familyId: result.family.id)
                switch result.role {
                case .parent:
                    state = .parent(updatedProfile)
                    scheduleParentConfigPreloadIfNeeded()
                case .kid:
                    state = .kid(updatedProfile)
                }
                registerPushNotificationsIfNeeded()
            } catch {
                handle(error)
            }
            await setProcessing(false)
        }
    }

    /// Force-refresh family snapshot from the server and update local view models.
    /// Use this when you need the latest stars/chores/rewards immediately.
    @discardableResult
    func refreshFamilyFromServer(preserveCurrentStateOnFailure: Bool = false) async -> Bool {
        guard let familyId = self.profile?.familyId else { return false }
        return await loadFamilyData(
            familyId: familyId,
            preserveCurrentStateOnFailure: preserveCurrentStateOnFailure
        )
    }

    func refreshKidLoginStreakIfNeeded(referenceDate: Date = Date()) async {
        guard var profile = self.profile, profile.role == .kid else { return }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: referenceDate)

        if let lastActiveDay = profile.lastActiveDay,
           let loginStreak = profile.loginStreak,
           loginStreak > 0 {
            let normalizedLastActiveDay = calendar.startOfDay(for: lastActiveDay)
            if normalizedLastActiveDay > today {
                return
            }
            if calendar.isDate(normalizedLastActiveDay, inSameDayAs: today) {
                return
            }

            let elapsedDays = calendar.dateComponents([.day], from: normalizedLastActiveDay, to: today).day ?? 0
            profile.loginStreak = elapsedDays == 1 ? loginStreak + 1 : 1
            profile.lastActiveDay = today
        } else {
            profile.loginStreak = 1
            profile.lastActiveDay = today
        }

        do {
            try await persistProfile(profile)
        } catch {
            handle(error)
        }
    }

    func signOut() {
        Task {
            await setProcessing(true)
            let userId = authService.currentUser?.id
            await pushService.removeCurrentToken(forUserId: userId)
            do {
                try authService.signOut()
                resetStripeCustomerCache()
                clearFamilyData()
                profile = nil
                currentFamily = nil
                state = .unauthenticated
            } catch {
                handle(error)
            }
            await setProcessing(false)
        }
    }

    func deleteAccount() {
        guard let profile else { return }
        Task {
            await setProcessing(true)
            do {
                // Re-authenticate first. If this fails or is cancelled, nothing has been deleted yet.
                try await authService.reauthenticateForAccountDeletion(presentingController: Self.presentingController())
                await pushService.removeCurrentToken(forUserId: profile.id)
                await deleteStoredSubmissionAssets(for: profile)
                try await firestoreService.deleteAccountData(user: profile)

                var authDeletionError: Error?
                do {
                    try await authService.deleteCurrentUser()
                } catch {
                    authDeletionError = error
                    try? authService.signOut()
                }

                await MainActor.run {
                    self.resetSessionForDeletedAccount()
                }

                if let authDeletionError {
                    handle(authDeletionError)
                }
            } catch {
                if !isAuthenticationCancellation(error) {
                    handle(error)
                }
            }
            await setProcessing(false)
        }
    }

    var userEmail: String? {
        authService.currentUser?.email
    }

    func updateDisplayName(_ newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var profile = self.profile else { return }
        Task {
            await setProcessing(true)
            do {
                profile.displayName = trimmed
                try await firestoreService.saveUserProfile(profile)
                await MainActor.run {
                    self.profile = profile
                    switch profile.role {
                    case .kid:
                        if let idx = self.familyViewModel.kids.firstIndex(where: { $0.id == profile.id }) {
                            var updatedKids = self.familyViewModel.kids
                            updatedKids[idx].name = trimmed
                            self.familyViewModel.replaceKids(updatedKids)
                            self.choresViewModel.updateKidName(id: profile.id, to: trimmed)
                            self.choresViewModel.replaceAvailableKids(with: updatedKids)
                        }
                    case .parent:
                        if let idx = self.familyViewModel.parents.firstIndex(where: { $0.id == profile.id }) {
                            var updatedParents = self.familyViewModel.parents
                            updatedParents[idx].name = trimmed
                            self.familyViewModel.replaceParents(updatedParents)
                        }
                    case .none:
                        break
                    }
                }
            } catch {
                handle(error)
            }
            await setProcessing(false)
        }
    }

    func updateFamilyName(_ newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let profile = self.profile, profile.role == .parent, let familyId = profile.familyId else { return }
        Task {
            await setProcessing(true)
            do {
                try await firestoreService.updateFamilyName(familyId: familyId, name: trimmed)
                await MainActor.run {
                    if var family = self.currentFamily {
                        family.name = trimmed
                        self.currentFamily = family
                    }
                }
            } catch {
                handle(error)
            }
            await setProcessing(false)
        }
    }

    func updateMyParentColor(to newColor: Color) async {
        guard let profile = self.profile, profile.role == .parent, let familyId = profile.familyId else { return }
        guard let hex = newColor.hexString else { return }
        await setProcessing(true)
        do {
            try await firestoreService.updateParentColor(familyId: familyId, parentUid: profile.id, colorHex: hex)
            await MainActor.run {
                self.familyViewModel.updateParentColor(parentId: profile.id, to: newColor)
            }
        } catch {
            handle(error)
        }
        await setProcessing(false)
    }

    @discardableResult
    func submitChoreEvidence(chore: Chore, photoData: Data) async -> Bool {
        guard let profile = self.profile, let familyId = profile.familyId else { return false }
        await setProcessing(true)
        var didSubmit = false
        do {
            let submittedAt = Date()
            let preparedSubmission = try await prepareChoreForSubmission(
                chore: chore,
                kidId: profile.id,
                submittedAt: submittedAt
            )
            let bonusValues = try await fetchBonusValues()
            let baseRewardStars = preparedSubmission.chore.rewardStars
            let bonusStars = bonusValues.bonusStars(
                for: preparedSubmission.chore.frequency,
                dueDate: preparedSubmission.dueDate,
                submissionDate: submittedAt
            )
            let submissionId = UUID()
            let storagePath = SubmissionPhoto.storagePath(familyId: familyId, submissionId: submissionId)
            // Only the storage path is saved, not the download URL: a download URL works for
            // anyone who has it, while loading by path is checked by the Storage rules.
            _ = try await storageService.upload(data: photoData, to: storagePath, contentType: "image/jpeg")

            do {
                let submission = Submission(
                    id: submissionId,
                    type: .chore,
                    kidUid: profile.id,
                    createdAt: submittedAt,
                    choreId: preparedSubmission.chore.id,
                    choreName: preparedSubmission.chore.name,
                    assignmentDueDate: preparedSubmission.dueDate,
                    baseRewardStars: baseRewardStars,
                    bonusStars: bonusStars,
                    rewardStars: baseRewardStars + bonusStars,
                    storagePath: storagePath
                )
                try await firestoreService.createSubmission(submission, familyId: familyId)
            } catch {
                try? await storageService.delete(path: storagePath)
                throw error
            }

            await MainActor.run {
                self.infoMessage = "Submitted \(preparedSubmission.chore.name) for approval"
            }
            didSubmit = true
        } catch {
            handle(error)
        }
        await setProcessing(false)
        return didSubmit
    }

    func submitFeedback(message: String) async throws {
        guard let profile = self.profile else {
            throw FeedbackSubmissionError.missingProfile
        }

        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else {
            throw FeedbackSubmissionError.emptyMessage
        }

        try await firestoreService.submitFeedback(message: trimmedMessage, userId: profile.id)
    }

    func fetchHistory() async -> [HistoryEntry] {
        guard let familyId = self.profile?.familyId else { return [] }
        do { return try await firestoreService.fetchHistory(familyId: familyId) } catch { handle(error); return [] }
    }

    func redeemReward(_ reward: Reward, forKidId kidId: String) async {
        guard let profile = self.profile, let familyId = profile.familyId else { return }
        guard !kidId.isEmpty else {
            await MainActor.run {
                self.errorMessage = "Unable to identify the kid account for this reward redemption."
            }
            return
        }
        // Prevent submitting a reward request that would exceed available stars considering pending requests
        if let familyId = self.profile?.familyId {
            do {
                let submissions = try await self.firestoreService.fetchSubmissions(familyId: familyId)
                let pendingCost = submissions
                    .filter { $0.type == .reward && $0.status == .pending && $0.kidUid == kidId }
                    .compactMap { $0.rewardCost }
                    .reduce(0, +)
                let currentStars = self.familyViewModel.kids.first(where: { $0.id == kidId })?.stars ?? 0
                let available = max(0, currentStars - pendingCost)
                if reward.cost > available {
                    await MainActor.run {
                        self.errorMessage = "Not enough stars available after pending requests."
                    }
                    return
                }
            } catch {
                // If we can't fetch submissions, fall back to a strict local check
                let currentStars = self.familyViewModel.kids.first(where: { $0.id == kidId })?.stars ?? 0
                if reward.cost > currentStars {
                    await MainActor.run { self.errorMessage = "Not enough stars to redeem this reward." }
                    return
                }
            }
        }
        await setProcessing(true)
        do {
            let submission = Submission(
                type: .reward,
                kidUid: kidId,
                rewardId: reward.id,
                rewardName: reward.name,
                rewardKind: reward.kind,
                giftCardConfig: reward.giftCardConfig,
                rewardCost: reward.cost
            )

            try await firestoreService.createSubmission(submission, familyId: familyId)

            await MainActor.run {
                self.infoMessage = "Requested \(reward.name) – waiting for parent approval"
            }
        } catch {
            handle(error)
        }
        await setProcessing(false)
    }

    func redeemRewardAsCurrentKid(_ reward: Reward) async {
        guard let profile = self.profile else { return }
        await redeemReward(reward, forKidId: profile.id)
    }

    func reverseHistoryEntry(_ entry: HistoryEntry) async -> Bool {
        guard let profile = self.profile, let familyId = profile.familyId else { return false }
        await setProcessing(true)
        let delta = -entry.amount
        var success = false
        do {
            try await firestoreService.reverseHistoryEntry(
                familyId: familyId,
                entryId: entry.id,
                kidId: entry.kidId,
                delta: delta,
                reversedByUid: profile.id
            )
            success = true
            reopenChoreIfNeeded(for: entry)
            await MainActor.run {
                let kidName = self.familyViewModel.kids.first(where: { $0.id == entry.kidId })?.name ?? "Kid"
                if delta > 0 {
                    self.infoMessage = "Returned \(delta) stars to \(kidName)"
                } else if delta < 0 {
                    self.infoMessage = "Removed \(abs(delta)) stars from \(kidName)"
                } else {
                    self.infoMessage = "Reversed entry for \(kidName)"
                }
            }
        } catch {
            handle(error)
        }
        await setProcessing(false)
        return success
    }

    func leaveCurrentFamily() {
        Task { _ = await performLeaveCurrentFamily() }
    }

    /// Leaves the current family and, only if that succeeded, joins the family for `code`.
    func leaveCurrentFamilyThenJoin(withCode code: String) {
        Task {
            if profile?.familyId != nil {
                guard await performLeaveCurrentFamily() else { return }
            }
            joinFamily(withCode: code)
        }
    }

    /// Returns `true` if the user is no longer in a family afterwards.
    @discardableResult
    private func performLeaveCurrentFamily() async -> Bool {
        guard var profile = self.profile, profile.familyId != nil else { return true }
        await setProcessing(true)
        do {
            try await firestoreService.leaveFamilyAndDeleteIfLastParent(user: profile)
            profile.familyId = nil
            profile.role = nil
            profile.stars = 0
            self.profile = profile
            self.currentFamily = nil
            self.clearFamilyData()
            self.state = .choosingRole(profile)
            await setProcessing(false)
            return true
        } catch {
            handle(error)
            await setProcessing(false)
            return false
        }
    }

    // New methods for managing chore submissions

    func fetchSubmissions() async -> [Submission] {
        guard let familyId = self.profile?.familyId else { return [] }
        do { return try await firestoreService.fetchSubmissions(familyId: familyId) } catch { handle(error); return [] }
    }

    func refreshKidPendingChoreCycles(
        previousPendingChoreCycles: Set<ChoreSubmissionCycle>
    ) async -> Set<ChoreSubmissionCycle> {
        guard let profile = self.profile,
              profile.role == .kid,
              let familyId = profile.familyId else {
            return previousPendingChoreCycles
        }

        let submissions: [Submission]
        do {
            submissions = try await firestoreService.fetchSubmissions(familyId: familyId)
        } catch {
            handle(error)
            return previousPendingChoreCycles
        }

        let currentPendingChoreCycles = Set(
            submissions
                .filter { $0.type == .chore && $0.kidUid == profile.id && $0.status == .pending }
                .compactMap(\.choreSubmissionCycle)
        )

        let disappearedPendingChoreCycles = previousPendingChoreCycles.subtracting(currentPendingChoreCycles)
        guard !disappearedPendingChoreCycles.isEmpty else {
            return currentPendingChoreCycles
        }

        let didRefreshFamily = await refreshFamilyFromServer(preserveCurrentStateOnFailure: true)
        return didRefreshFamily ? currentPendingChoreCycles : previousPendingChoreCycles
    }

    func fetchPredefinedChores(forceRefresh: Bool = false) async -> [PredefinedChoreTemplate] {
        if !forceRefresh, didResolvePredefinedChoresForSession {
            return cachedPredefinedChores ?? []
        }
        if !forceRefresh, let task = predefinedChoresFetchTask {
            return await task.value
        }

        let task: Task<[PredefinedChoreTemplate], Never> = Task { @MainActor [weak self] in
            guard let self else { return [] }
            defer { self.predefinedChoresFetchTask = nil }
            do {
                let fetchedItems = try await self.firestoreService.fetchPredefinedChores()
                if Task.isCancelled { return [] }
                self.cachedPredefinedChores = fetchedItems
                self.didResolvePredefinedChoresForSession = true
                self.predefinedChoresLoadErrorMessage = nil
                if self.profile?.role == .parent {
                    self.choresViewModel.replacePredefinedChores(with: fetchedItems)
                }
                return fetchedItems
            } catch {
                if Task.isCancelled { return [] }
                self.didResolvePredefinedChoresForSession = true
                if let cachedPredefinedChores = self.cachedPredefinedChores {
                    self.predefinedChoresLoadErrorMessage = nil
                    return cachedPredefinedChores
                }
                self.cachedPredefinedChores = nil
                self.predefinedChoresLoadErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if self.profile?.role == .parent {
                    self.choresViewModel.replacePredefinedChores(with: [])
                }
                return []
            }
        }
        predefinedChoresFetchTask = task
        return await task.value
    }

    func preloadBonusValues(forceRefresh: Bool = false) async {
        do {
            _ = try await fetchBonusValues(forceRefresh: forceRefresh)
        } catch {
            handle(error)
        }
    }

    func fetchBonusValues(forceRefresh: Bool = false) async throws -> ChoreBonusValues {
        if !forceRefresh, didResolveBonusValuesForSession, let cachedBonusValues {
            return cachedBonusValues
        }
        if !forceRefresh, let task = bonusValuesFetchTask {
            return try await task.value
        }

        let task: Task<ChoreBonusValues, Error> = Task { @MainActor [weak self] in
            guard let self else { throw CancellationError() }
            defer { self.bonusValuesFetchTask = nil }
            let fetchedValues = try await self.firestoreService.fetchBonusValues()
            if Task.isCancelled { throw CancellationError() }
            self.cachedBonusValues = fetchedValues
            self.choreBonusValues = fetchedValues
            self.didResolveBonusValuesForSession = true
            return fetchedValues
        }
        bonusValuesFetchTask = task
        do {
            return try await task.value
        } catch {
            if let cachedBonusValues {
                choreBonusValues = cachedBonusValues
                return cachedBonusValues
            }
            didResolveBonusValuesForSession = false
            choreBonusValues = .empty
            throw error
        }
    }

    func fetchGiftCardCatalog(forceRefresh: Bool = false) async -> [GiftCardCatalogItem] {
        guard let walletCurrencyCode = GiftCardCatalog.supportedCurrencyCode(from: familyWallet.currencyCode) else {
            return []
        }
        if !forceRefresh, didResolveGiftCardCatalogCurrencies.contains(walletCurrencyCode) {
            return cachedGiftCardCatalogByCurrency[walletCurrencyCode] ?? []
        }
        if !forceRefresh, let task = giftCardCatalogFetchTasksByCurrency[walletCurrencyCode] {
            return await task.value
        }

        let task: Task<[GiftCardCatalogItem], Never> = Task { @MainActor [weak self] in
            guard let self else { return [] }
            defer { self.giftCardCatalogFetchTasksByCurrency.removeValue(forKey: walletCurrencyCode) }
            do {
                let fetchedItems = try await self.firestoreService.fetchGiftCardCatalog(currencyCode: walletCurrencyCode)
                if Task.isCancelled { return [] }
                self.cachedGiftCardCatalogByCurrency[walletCurrencyCode] = fetchedItems
                self.didResolveGiftCardCatalogCurrencies.insert(walletCurrencyCode)
                self.giftCardCatalogLoadErrorMessage = nil
                return fetchedItems
            } catch {
                if Task.isCancelled { return [] }
                self.didResolveGiftCardCatalogCurrencies.insert(walletCurrencyCode)
                if let cachedItems = self.cachedGiftCardCatalogByCurrency[walletCurrencyCode] {
                    self.giftCardCatalogLoadErrorMessage = nil
                    return cachedItems
                }
                self.cachedGiftCardCatalogByCurrency[walletCurrencyCode] = []
                self.giftCardCatalogLoadErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                return []
            }
        }
        giftCardCatalogFetchTasksByCurrency[walletCurrencyCode] = task
        return await task.value
    }

    func ensureParentConfigLoaded() async {
        guard profile?.role == .parent, profile?.familyId != nil else { return }
        _ = await fetchPredefinedChores()
        _ = await fetchGiftCardCatalog()
        await preloadBonusValues()
    }

    func approveSubmission(_ sub: Submission, giftCardFulfillment: GiftCardFulfillment? = nil) async -> Bool {
        guard let familyId = self.profile?.familyId else { return false }
        await setProcessing(true)
        var success = false
        do {
            try await firestoreService.updateSubmissionStatus(
                familyId: familyId,
                submissionId: sub.id,
                status: .approved,
                rejectionReason: nil,
                giftCardFulfillment: giftCardFulfillment
            )
            await loadFamilyData(familyId: familyId)
            success = true
        } catch {
            handle(error)
        }
        await setProcessing(false)
        return success
    }

    func rejectSubmission(_ sub: Submission, reason: String? = "Not sufficient evidence") async {
        guard let familyId = self.profile?.familyId else { return }
        await setProcessing(true)
        do {
            try await firestoreService.updateSubmissionStatus(
                familyId: familyId,
                submissionId: sub.id,
                status: .rejected,
                rejectionReason: reason,
                giftCardFulfillment: nil
            )
            await loadFamilyData(familyId: familyId)
        } catch {
            handle(error)
        }
        await setProcessing(false)
    }

    func adjustFamilyWallet(amountMinor: Int, note: String?) async -> Bool {
        guard let profile = self.profile, profile.role == .parent, let familyId = profile.familyId else { return false }
        guard amountMinor != 0 else { return false }
        await setProcessing(true)
        var success = false
        do {
            let wallet = try await firestoreService.adjustFamilyWallet(familyId: familyId, amountMinor: amountMinor, note: note)
            await loadFamilyData(familyId: familyId)
            success = true
            await MainActor.run {
                let amountText = CurrencyFormatter.string(fromMinor: amountMinor, currencyCode: wallet.currencyCode)
                self.infoMessage = amountMinor > 0 ? "Added \(amountText) to the family wallet" : "Adjusted wallet by \(amountText)"
            }
        } catch {
            handle(error)
        }
        await setProcessing(false)
        return success
    }

    func createWalletPaymentMethodsSession() async throws -> WalletPaymentMethodsSession {
        guard let profile = self.profile, profile.role == .parent, let familyId = profile.familyId else {
            throw NSError(domain: "AppSessionViewModel", code: 403, userInfo: [NSLocalizedDescriptionKey: "Only parents can manage wallet payment methods."])
        }
        return try await firestoreService.createWalletPaymentMethodsSession(
            familyId: familyId,
            parentUid: profile.id
        )
    }

    func createWalletPaymentMethodSetupIntent() async throws -> WalletPaymentMethodSetupIntentSession {
        guard let profile = self.profile, profile.role == .parent, let familyId = profile.familyId else {
            throw NSError(domain: "AppSessionViewModel", code: 403, userInfo: [NSLocalizedDescriptionKey: "Only parents can add payment methods."])
        }
        return try await firestoreService.createWalletPaymentMethodSetupIntent(
            familyId: familyId,
            parentUid: profile.id
        )
    }

    func createWalletTopUpCheckoutSession(amountMinor: Int) async throws -> WalletTopUpCheckoutSession {
        guard let profile = self.profile, profile.role == .parent, let familyId = profile.familyId else {
            throw NSError(domain: "AppSessionViewModel", code: 403, userInfo: [NSLocalizedDescriptionKey: "Only parents can fund the family wallet."])
        }
        return try await firestoreService.createWalletTopUpCheckoutSession(
            familyId: familyId,
            parentUid: profile.id,
            amountMinor: amountMinor
        )
    }

    func awaitWalletTopUpCompletion(topUpId: String) async -> WalletTopUpRecord? {
        guard let familyId = self.profile?.familyId else { return nil }

        for attempt in 0..<12 {
            do {
                if let record = try await firestoreService.fetchWalletTopUpRecord(familyId: familyId, topUpId: topUpId) {
                    if record.status == .succeeded {
                        await loadFamilyData(familyId: familyId)
                        let amountText = CurrencyFormatter.string(
                            fromMinor: record.amountMinor,
                            currencyCode: record.currencyCode
                        )
                        await MainActor.run {
                            self.infoMessage = "Added \(amountText) to the family wallet"
                        }
                        return record
                    }

                    if record.status.isTerminal {
                        await MainActor.run {
                            self.errorMessage = record.failureMessage ?? "Wallet top-up did not complete."
                        }
                        return record
                    }
                }
            } catch {
                if attempt == 11 {
                    await MainActor.run {
                        self.infoMessage = "Payment submitted. Wallet activity may update in a few seconds."
                    }
                    return nil
                }
            }

            if attempt < 11 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }

        await MainActor.run {
            self.infoMessage = "Payment submitted. Wallet activity may update in a few seconds."
        }
        return nil
    }
    
    func cancelPendingReward(_ submission: Submission) async {
        guard let familyId = self.profile?.familyId, let uid = self.profile?.id else { return }
        guard submission.type == .reward, submission.status == .pending, submission.kidUid == uid else { return }
        await setProcessing(true)
        do {
            try await firestoreService.cancelPendingSubmission(familyId: familyId, submissionId: submission.id, requesterUid: uid)
            await MainActor.run { self.infoMessage = "Cancelled reward request" }
        } catch { handle(error) }
        await setProcessing(false)
    }
    
    var allChoresPaused: Bool {
        let list = choresViewModel.chores
        return !list.isEmpty && list.allSatisfy { $0.paused }
    }

    func setAllChoresPaused(_ paused: Bool) {
        guard profile?.role == .parent else { return }
        var updated = choresViewModel.chores
        for i in updated.indices { updated[i].paused = paused }
        choresViewModel.replace(chores: updated)
    }

    // MARK: - Notification permission

    /// Whether to show the notification explanation now. Waits until the user is in their
    /// family and any parent onboarding is finished, so it never interrupts setup.
    var shouldShowNotificationPrimer: Bool {
        guard isNotificationPrimerPending, !isParentOnboardingActive else { return false }
        switch state {
        case .parent, .kid:
            return true
        default:
            return false
        }
    }

    /// "Turn On Notifications": now show the iOS permission prompt.
    func acceptNotificationPrimer() {
        isNotificationPrimerPending = false
        requestNotificationPermission()
    }

    /// "Not Now": don't show the iOS prompt, so the user can still say yes later.
    /// The explanation is offered again after a while.
    func declineNotificationPrimer() {
        guard isNotificationPrimerPending else { return }
        isNotificationPrimerPending = false
        UserDefaults.standard.set(Date(), forKey: Self.notificationPrimerDeclinedAtKey)
    }

    /// Shows the iOS permission prompt if it hasn't been answered, then registers.
    /// Used by the explanation screen and by the Notifications row in Settings.
    func requestNotificationPermission() {
        pushService.requestPermissionAndRegister { [weak self] _ in
            Task { await self?.refreshNotificationPermission() }
        }
    }

    func refreshNotificationPermission() async {
        notificationPermission = await pushService.currentPermission()
        if notificationPermission != .notDetermined {
            isNotificationPrimerPending = false
        }
    }
}

private extension AppSessionViewModel {
    func persistProfile(_ updatedProfile: UserProfile) async throws {
        try await firestoreService.saveUserProfile(updatedProfile)
        applyProfile(updatedProfile)
    }

    func persistParentOnboarding(_ onboarding: ParentOnboardingState) async throws {
        guard var profile else { return }
        profile.parentOnboarding = onboarding
        try await persistProfile(profile)
    }

    func applyProfile(_ updatedProfile: UserProfile) {
        self.profile = updatedProfile
        switch state {
        case .parent:
            state = .parent(updatedProfile)
        case .kid:
            state = .kid(updatedProfile)
        case .choosingRole:
            state = .choosingRole(updatedProfile)
        case .loading, .unauthenticated, .profileSetup, .loadFailed:
            break
        }
    }

    func defaultStarterGiftCardValueMinor(for item: GiftCardCatalogItem) -> Int? {
        let configuredOptions = (item.allowedValuesMinor ?? [])
            .filter { $0 >= item.minValueMinor && $0 <= item.maxValueMinor }
            .sorted()
        return configuredOptions.first
    }

    func starterGiftCardRewardCost(forMinor valueMinor: Int) -> Int {
        max(1, valueMinor / 10)
    }

    func setUpSync() {
        // Kids sync
        familyViewModel.$kids
            .receive(on: DispatchQueue.main)
            .dropFirst()
            .debounce(for: .milliseconds(400), scheduler: DispatchQueue.main)
            .sink { [weak self] kids in
                guard let self else { return }
                guard !self.isSyncSuspended else { return }
                guard let profile = self.profile, profile.role == .parent, let familyId = profile.familyId else { return }
                Task { [kids] in
                    do { try await self.firestoreService.saveKids(kids, familyId: familyId) } catch { self.handle(error) }
                }
            }
            .store(in: &cancellables)

        // Chores sync
        choresViewModel.$chores
            .receive(on: DispatchQueue.main)
            .dropFirst()
            .debounce(for: .milliseconds(400), scheduler: DispatchQueue.main)
            .sink { [weak self] chores in
                guard let self else { return }
                guard !self.isSyncSuspended else { return }
                guard let profile = self.profile, profile.role == .parent, let familyId = profile.familyId else { return }
                Task { [chores] in
                    do {
                        try await self.firestoreService.saveChores(chores, familyId: familyId)
                    } catch {
                        self.handle(error)
                    }
                }
            }
            .store(in: &cancellables)

        // Rewards sync
        rewardsViewModel.$rewards
            .receive(on: DispatchQueue.main)
            .dropFirst()
            .debounce(for: .milliseconds(400), scheduler: DispatchQueue.main)
            .sink { [weak self] rewards in
                guard let self else { return }
                guard !self.isSyncSuspended else { return }
                guard let profile = self.profile, profile.role == .parent, let familyId = profile.familyId else { return }
                Task { [rewards] in
                    do { try await self.firestoreService.saveRewards(rewards, familyId: familyId) } catch { self.handle(error) }
                }
            }
            .store(in: &cancellables)
    }

    func authenticate(using operation: @escaping () async throws -> AuthenticatedUser) async {
        await setProcessing(true)
        do {
            let user = try await operation()
            clearError()
            await loadSession(for: user)
        } catch {
            if isAuthenticationCancellation(error) {
                errorMessage = Self.signInCancelledMessage
            } else {
                handle(error)
            }
            state = .unauthenticated
        }
        await setProcessing(false)
    }

    static let sessionLoadFailedMessage = "We couldn't load your family right now. Check your connection and try again."

    /// Shows a retryable error without changing any data on the server.
    private func presentSessionLoadFailure(_ error: Error?) {
        clearFamilyData()
        currentFamily = nil
        state = .loadFailed(Self.sessionLoadFailedMessage)
        if let error {
            NSLog("Session load failed: %@", String(describing: error))
        }
    }

    func loadSession(for user: AuthenticatedUser) async {
        do {
            if let existingProfile = try await firestoreService.fetchUserProfile(uid: user.id) {
                if existingProfile.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    state = .profileSetup(user)
                    return
                }
                profile = existingProfile

                if let familyId = existingProfile.familyId {
                    // Verify membership still exists before proceeding
                    do {
                        let roleOnServer = try await firestoreService.fetchUserRoleInFamily(familyId: familyId, userId: existingProfile.id)
                        if roleOnServer == nil {
                            // Not a member anymore: clear local/server profile fields and route to setup
                            var fixedProfile = existingProfile
                            fixedProfile.familyId = nil
                            fixedProfile.role = nil
                            fixedProfile.stars = 0
                            try await firestoreService.saveUserProfile(fixedProfile)
                            await MainActor.run {
                                self.profile = fixedProfile
                                self.clearFamilyData()
                                self.currentFamily = nil
                                self.state = .choosingRole(fixedProfile)
                            }
                            return
                        }
                    } catch {
                        // A failed membership check (offline, timeout, transient backend error)
                        // is not proof the user left the family. Never persist a reset here;
                        // show a retryable error instead so family links and stars are not wiped.
                        presentSessionLoadFailure(error)
                        return
                    }

                    // Membership verified; proceed to load data
                    await loadFamilyData(familyId: familyId)

                    // If loading failed and no current family is set, route to setup defensively
                    if self.currentFamily == nil {
                        // Loading failed after membership was confirmed: treat as transient.
                        presentSessionLoadFailure(nil)
                        return
                    }

                    if existingProfile.role == .kid {
                        await refreshKidLoginStreakIfNeeded()
                    }

                    let resolvedProfile = self.profile ?? existingProfile
                    switch resolvedProfile.role {
                    case .parent:
                        state = .parent(resolvedProfile)
                        scheduleParentConfigPreloadIfNeeded()
                    case .kid:
                        state = .kid(resolvedProfile)
                    case .none:
                        state = .choosingRole(resolvedProfile)
                    }
                    switch state {
                    case .parent(_), .kid(_):
                        registerPushNotificationsIfNeeded()
                    default:
                        break
                    }
                } else {
                    clearFamilyData()
                    state = .choosingRole(existingProfile)
                }
            } else {
                state = .profileSetup(user)
            }
        } catch {
            handle(error)
            state = .unauthenticated
        }
    }

    @discardableResult
    func loadFamilyData(
        familyId: String,
        preserveCurrentStateOnFailure: Bool = false,
        skipAutomaticOverdueProcessing: Bool = false
    ) async -> Bool {
        let previousSyncSuspended = self.isSyncSuspended
        self.isSyncSuspended = true
        if self.shouldProcessOverdueChoresAutomatically && !skipAutomaticOverdueProcessing {
            _ = await self.reconcileOverdueChores(reportErrors: false)
        }
        do {
            let snapshot = try await firestoreService.fetchFamilySnapshot(familyId: familyId)
            let predefinedChores = cachedPredefinedChores ?? []
            let walletSnapshot: FamilyWalletSnapshot
            if profile?.role == .parent {
                walletSnapshot = try await firestoreService.fetchFamilyWalletSnapshot(familyId: familyId)
            } else {
                walletSnapshot = FamilyWalletSnapshot()
            }
            let giftCards: [GiftCardVaultItem]
            if let currentProfile = profile, let role = currentProfile.role {
                giftCards = try await firestoreService.fetchGiftCardVaultItems(
                    familyId: familyId,
                    userId: currentProfile.id,
                    role: role
                )
            } else {
                giftCards = []
            }
            await MainActor.run {
                self.currentFamily = snapshot.family
                self.familyViewModel.replaceKids(snapshot.kids)
                self.familyViewModel.replaceParents(snapshot.parents)
                self.choresViewModel.replace(chores: snapshot.chores)
                self.choresViewModel.replaceAvailableKids(with: snapshot.kids)
                self.choresViewModel.replacePredefinedChores(with: predefinedChores)
                self.rewardsViewModel.replace(rewards: snapshot.rewards)
                self.familyWallet = walletSnapshot.wallet
                self.walletLedger = walletSnapshot.ledger
                self.giftCardVaultItems = giftCards
                if let profile = self.profile, profile.role == .kid,
                   let kid = snapshot.kids.first(where: { $0.id == profile.id }) {
                    var updated = profile
                    updated.displayName = kid.name
                    updated.colorHex = kid.colorHex
                    updated.stars = kid.stars
                    updated.lifetimeStars = kid.lifetimeStars
                    if updated != profile {
                        self.profile = updated
                    }
                }
                self.isSyncSuspended = false
            }
            return true
        } catch {
            handle(error)
            await MainActor.run {
                if preserveCurrentStateOnFailure {
                    self.isSyncSuspended = previousSyncSuspended
                } else {
                    self.currentFamily = nil
                    self.clearFamilyData()
                    // Keep sync suspended after a failed load to avoid pushing empty arrays and deleting server data.
                    self.isSyncSuspended = true
                }
            }
            return false
        }
    }

    func clearFamilyData() {
        isSyncSuspended = true
        familyViewModel.replaceKids([])
        familyViewModel.replaceParents([])
        choresViewModel.replace(chores: [])
        choresViewModel.replaceAvailableKids(with: [])
        choresViewModel.replacePredefinedChores(with: [])
        rewardsViewModel.replace(rewards: [])
        familyWallet = .empty
        walletLedger = []
        giftCardVaultItems = []
        cachedPredefinedChores = nil
        cachedBonusValues = nil
        cachedGiftCardCatalogByCurrency = [:]
        didResolvePredefinedChoresForSession = false
        didResolveBonusValuesForSession = false
        didResolveGiftCardCatalogCurrencies = []
        didScheduleParentConfigPreload = false
        predefinedChoresLoadErrorMessage = nil
        giftCardCatalogLoadErrorMessage = nil
        choreBonusValues = .empty
        predefinedChoresFetchTask?.cancel()
        predefinedChoresFetchTask = nil
        bonusValuesFetchTask?.cancel()
        bonusValuesFetchTask = nil
        giftCardCatalogFetchTasksByCurrency.values.forEach { $0.cancel() }
        giftCardCatalogFetchTasksByCurrency.removeAll()
    }

    func resetSessionForDeletedAccount() {
        resetStripeCustomerCache()
        clearFamilyData()
        profile = nil
        currentFamily = nil
        state = .unauthenticated
    }

    func deleteStoredSubmissionAssets(for profile: UserProfile) async {
        guard let familyId = profile.familyId else { return }
        let submissions: [Submission]
        do {
            submissions = try await firestoreService.fetchSubmissions(familyId: familyId)
        } catch {
            return
        }

        let targetSubmissions = submissions.filter { $0.kidUid == profile.id }

        for submission in targetSubmissions {
            guard let path = submission.storagePath, !path.isEmpty else { continue }
            try? await storageService.delete(path: path)
        }
    }

    func handle(_ error: Error) {
        errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    func clearError() {
        errorMessage = nil
    }

    private func isAuthenticationCancellation(_ error: Error) -> Bool {
        if let authError = error as? AuthError, authError == .cancelled {
            return true
        }

        #if canImport(AuthenticationServices)
        if let authorizationError = error as? ASAuthorizationError,
           authorizationError.code == .canceled {
            return true
        }
        #endif

        #if canImport(GoogleSignIn)
        let nsError = error as NSError
        if nsError.domain == kGIDSignInErrorDomain,
           nsError.code == GIDSignInError.canceled.rawValue {
            return true
        }
        #endif

        return false
    }

    func setProcessing(_ value: Bool) async {
        await MainActor.run { self.isProcessing = value }
    }

    private func scheduleParentConfigPreloadIfNeeded() {
        guard profile?.role == .parent, profile?.familyId != nil else { return }
        guard !didScheduleParentConfigPreload else { return }
        didScheduleParentConfigPreload = true
        Task { @MainActor in
            await self.ensureParentConfigLoaded()
        }
    }

    @MainActor
    private func reopenChoreIfNeeded(for entry: HistoryEntry) {
        guard entry.type == .choreCompleted, let choreId = entry.choreId else { return }
        guard var chore = choresViewModel.chores.first(where: { $0.id == choreId }) else { return }

        switch chore.frequency {
        case .once:
            if !chore.isAssigned(to: entry.kidId) {
                chore.addAssignee(entry.kidId, dueDate: entry.assignmentDueDate ?? chore.dueDate)
            }
            chore.paused = false
            choresViewModel.update(chore)
        case .daily:
            let restoredDueDate = entry.assignmentDueDate
                ?? chore.dueDate(for: entry.kidId).map { previousDueDate(for: .daily, from: $0) }
                ?? previousDueDate(for: .daily, from: chore.dueDate)
            if chore.isAssigned(to: entry.kidId) {
                chore.setDueDate(restoredDueDate, for: entry.kidId)
            } else {
                chore.addAssignee(entry.kidId, dueDate: restoredDueDate)
            }
            choresViewModel.update(chore)
        case .weekly:
            let restoredDueDate = entry.assignmentDueDate
                ?? chore.dueDate(for: entry.kidId).map { previousDueDate(for: .weekly, from: $0) }
                ?? previousDueDate(for: .weekly, from: chore.dueDate)
            if chore.isAssigned(to: entry.kidId) {
                chore.setDueDate(restoredDueDate, for: entry.kidId)
            } else {
                chore.addAssignee(entry.kidId, dueDate: restoredDueDate)
            }
            choresViewModel.update(chore)
        case .monthly:
            let restoredDueDate = entry.assignmentDueDate
                ?? chore.dueDate(for: entry.kidId).map { previousDueDate(for: .monthly, from: $0) }
                ?? previousDueDate(for: .monthly, from: chore.dueDate)
            if chore.isAssigned(to: entry.kidId) {
                chore.setDueDate(restoredDueDate, for: entry.kidId)
            } else {
                chore.addAssignee(entry.kidId, dueDate: restoredDueDate)
            }
            choresViewModel.update(chore)
        }
    }

    private func previousDueDate(for frequency: Chore.Frequency, from current: Date) -> Date {
        let calendar = Calendar.current
        switch frequency {
        case .daily:
            return calendar.date(byAdding: .day, value: -1, to: current) ?? current
        case .weekly:
            return calendar.date(byAdding: .day, value: -7, to: current) ?? current
        case .monthly:
            return calendar.date(byAdding: .month, value: -1, to: current) ?? current
        case .once:
            return current
        }
    }

    /// Registers for push notifications if the user already allowed them. If iOS hasn't asked
    /// yet, shows NotificationPrimerView first instead of the system prompt, because iOS only
    /// ever shows that prompt once. Never prompts on its own.
    private func registerPushNotificationsIfNeeded() {
        #if canImport(UIKit)
        Task {
            let permission = await pushService.currentPermission()
            notificationPermission = permission
            switch permission {
            case .allowed:
                pushService.requestPermissionAndRegister()
            case .denied:
                isNotificationPrimerPending = false
            case .notDetermined:
                isNotificationPrimerPending = !wasNotificationPrimerDeclinedRecently
            }
        }
        #endif
    }

    private static let notificationPrimerDeclinedAtKey = "NotificationPrimer.declinedAt"
    private static let notificationPrimerRetryInterval: TimeInterval = 14 * 24 * 60 * 60

    private var wasNotificationPrimerDeclinedRecently: Bool {
        guard let declinedAt = UserDefaults.standard.object(forKey: Self.notificationPrimerDeclinedAtKey) as? Date else {
            return false
        }
        return Date().timeIntervalSince(declinedAt) < Self.notificationPrimerRetryInterval
    }

    private func reconcileOverdueChores(reportErrors: Bool) async -> OverdueChoreProcessingSummary {
        guard let profile = self.profile,
              let familyId = profile.familyId,
              let processingScope = overdueProcessingScope(for: profile) else { return .empty }
        if isProcessingOverdue { return .empty }
        isProcessingOverdue = true
        defer { isProcessingOverdue = false }
        do {
            return try await self.firestoreService.processOverdueChores(
                familyId: familyId,
                scope: processingScope
            )
        } catch {
            if reportErrors {
                handle(error)
            }
            return .empty
        }
    }

    func processOverdueChores() async {
        guard let familyId = profile?.familyId else { return }
        let summary = await reconcileOverdueChores(reportErrors: true)
        guard summary.didProcessAny else { return }

        _ = await loadFamilyData(
            familyId: familyId,
            preserveCurrentStateOnFailure: true,
            skipAutomaticOverdueProcessing: true
        )
    }

    private func overdueProcessingScope(for profile: UserProfile) -> OverdueProcessingScope? {
        switch profile.role {
        case .parent:
            return .family
        case .kid:
            return .kid(profile.id)
        case .none:
            return nil
        }
    }

    private func prepareChoreForSubmission(
        chore: Chore,
        kidId: String,
        submittedAt: Date
    ) async throws -> (chore: Chore, dueDate: Date) {
        let originalDueDate = chore.dueDate(for: kidId)
        guard await refreshFamilyFromServer(preserveCurrentStateOnFailure: true) else {
            throw NSError(
                domain: "AppSessionViewModel",
                code: 503,
                userInfo: [NSLocalizedDescriptionKey: ChoreSubmissionMessages.refreshFailed]
            )
        }
        if !shouldProcessOverdueChoresAutomatically {
            await processOverdueChores()
        }

        guard let refreshedChore = choresViewModel.chores.first(where: { $0.id == chore.id }),
              let refreshedDueDate = refreshedChore.dueDate(for: kidId) else {
            throw NSError(
                domain: "AppSessionViewModel",
                code: 409,
                userInfo: [NSLocalizedDescriptionKey: ChoreSubmissionMessages.noLongerAssigned]
            )
        }

        guard originalDueDate == refreshedDueDate,
              refreshedChore.isSubmissionOpen(for: refreshedDueDate, on: submittedAt) else {
            throw NSError(
                domain: "AppSessionViewModel",
                code: 409,
                userInfo: [NSLocalizedDescriptionKey: ChoreSubmissionMessages.overdueMoved]
            )
        }

        return (refreshedChore, refreshedDueDate)
    }

}

extension AppSessionViewModel {
    static func presentingController() -> UIViewController? {
        #if canImport(UIKit)
        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }?
            .rootViewController?.topPresentedController()
        #else
        return nil
        #endif
    }

    func resetStripeCustomerCache() {
#if canImport(StripePaymentSheet)
        PaymentSheet.resetCustomer()
#endif
    }
}

#if canImport(UIKit)
private extension UIViewController {
    func topPresentedController() -> UIViewController {
        if let presented = presentedViewController {
            return presented.topPresentedController()
        }
        if let navigation = self as? UINavigationController {
            return navigation.visibleViewController?.topPresentedController() ?? navigation
        }
        if let tab = self as? UITabBarController {
            return tab.selectedViewController?.topPresentedController() ?? tab
        }
        return self
    }
}
#endif


#if DEBUG
extension AppSessionViewModel {
    static func previewParentSession(familyName: String = "Williams") -> AppSessionViewModel {
        let familyVM = FamilyViewModel()
        let choresVM = ChoresViewModel()
        let rewardsVM = RewardsViewModel()
        let user = AuthenticatedUser(id: "parent-preview", displayName: "Pat Parent", email: "parent@example.com")
        let auth = PreviewAuthService(currentUser: user)
        let session = AppSessionViewModel(
            authService: auth,
            firestoreService: MockFirestoreService.shared,
            storageService: MockStorageService(),
            familyViewModel: familyVM,
            choresViewModel: choresVM,
            rewardsViewModel: rewardsVM,
            pushService: PushNotificationService(authService: auth, firestoreService: MockFirestoreService.shared),
            shouldBootstrapOnInit: false,
            shouldProcessOverdueChoresAutomatically: false
        )
        let family = Family(id: "fam-preview", name: familyName, ownerId: user.id, inviteCode: "PREVIEW", createdAt: Date())
        let profile = UserProfile(id: user.id, displayName: user.displayName ?? "Parent", role: .parent, familyId: family.id, createdAt: Date())
        // Ensure our preview state wins over bootstrap's unauthenticated setup.
        Task { @MainActor in
            session.currentFamily = family
            session.profile = profile
            session.cachedPredefinedChores = PredefinedChoreTemplate.fallbackItems
            session.cachedBonusValues = .default
            session.cachedGiftCardCatalogByCurrency[GiftCardCatalog.defaultCurrencyCode] = GiftCardCatalog.previewItems
            session.didResolvePredefinedChoresForSession = true
            session.didResolveBonusValuesForSession = true
            session.didResolveGiftCardCatalogCurrencies = [GiftCardCatalog.defaultCurrencyCode]
            session.choreBonusValues = .default
            session.choresViewModel.replacePredefinedChores(with: PredefinedChoreTemplate.fallbackItems)
            session.familyWallet = FamilyWallet(currencyCode: GiftCardCatalog.defaultCurrencyCode, availableMinor: 0)
            session.state = .parent(profile)
        }
        return session
    }

    static func previewKidSession(familyName: String = "Williams") -> AppSessionViewModel {
        let familyVM = FamilyViewModel()
        let choresVM = ChoresViewModel()
        let rewardsVM = RewardsViewModel()
        let user = AuthenticatedUser(id: "kid-preview", displayName: "Kenny Kid", email: "kid@example.com")
        let auth = PreviewAuthService(currentUser: user)
        let session = AppSessionViewModel(
            authService: auth,
            firestoreService: MockFirestoreService.shared,
            storageService: MockStorageService(),
            familyViewModel: familyVM,
            choresViewModel: choresVM,
            rewardsViewModel: rewardsVM,
            pushService: PushNotificationService(authService: auth, firestoreService: MockFirestoreService.shared),
            shouldBootstrapOnInit: false,
            shouldProcessOverdueChoresAutomatically: false
        )
        // For kid preview, reuse the same family id to mirror a shared family.
        let family = Family(id: "fam-preview", name: familyName, ownerId: "parent-preview", inviteCode: "PREVIEW", createdAt: Date())
        let profile = UserProfile(id: user.id, displayName: user.displayName ?? "Kid", role: .kid, familyId: family.id, createdAt: Date())
        Task { @MainActor in
            session.currentFamily = family
            session.profile = profile
            session.cachedBonusValues = .default
            session.didResolveBonusValuesForSession = true
            session.choreBonusValues = .default
            session.state = .kid(profile)
        }
        return session
    }

    func loadSessionForTesting(_ user: AuthenticatedUser) async {
        await loadSession(for: user)
    }

    func reloadFamilyDataForTesting(familyId: String) async {
        await loadFamilyData(familyId: familyId)
    }

    func processOverdueChoresForTesting() async {
        await processOverdueChores()
    }

    func installParentSessionForTesting(profile: UserProfile, snapshot: FamilyDataSnapshot) {
        self.isSyncSuspended = true
        self.profile = profile
        self.currentFamily = snapshot.family
        self.familyViewModel.replaceKids(snapshot.kids)
        self.familyViewModel.replaceParents(snapshot.parents)
        self.choresViewModel.replace(chores: snapshot.chores)
        self.choresViewModel.replaceAvailableKids(with: snapshot.kids)
        self.choresViewModel.replacePredefinedChores(with: cachedPredefinedChores ?? [])
        self.rewardsViewModel.replace(rewards: snapshot.rewards)
        self.state = .parent(profile)
        scheduleParentConfigPreloadIfNeeded()
    }
}

final class PreviewAuthService: AuthService {
    let currentUser: AuthenticatedUser?

    init(currentUser: AuthenticatedUser?) {
        self.currentUser = currentUser
    }

    func signInWithApple() async throws -> AuthenticatedUser { throw AuthError.notConfigured }
    func signInWithGoogle(presentingController: UIViewController?) async throws -> AuthenticatedUser { throw AuthError.notConfigured }
    func signInWithEmail(_ email: String, password: String) async throws -> AuthenticatedUser { throw AuthError.notConfigured }
    func signUpWithEmail(_ email: String, password: String) async throws -> AuthenticatedUser { throw AuthError.notConfigured }
    func signOut() throws {}
    func deleteCurrentUser() async throws {}
}
#endif
