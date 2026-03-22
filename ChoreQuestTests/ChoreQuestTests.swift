import Foundation
import Testing
@testable import ChoreQuest

@Suite(.serialized)
struct ChoreQuestTests {
    @Test
    func stripeWalletTopUpsCreditOnceAndDirectPositiveAdjustmentsAreRejected() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Test Family", owner: parent)

        do {
            _ = try await service.adjustFamilyWallet(
                familyId: family.id,
                amountMinor: 1_500,
                note: "Initial top up"
            )
            Issue.record("Expected direct positive wallet adjustment to throw.")
        } catch {
            let nsError = error as NSError
            #expect(nsError.code == 403)
        }

        do {
            _ = try await service.createWalletTopUpCheckoutSession(
                familyId: family.id,
                parentUid: parent.id,
                amountMinor: 999
            )
            Issue.record("Expected invalid wallet top-up amount to throw.")
        } catch {
            let nsError = error as NSError
            #expect(nsError.code == 422)
        }

        let checkout = try await service.createWalletTopUpCheckoutSession(
            familyId: family.id,
            parentUid: parent.id,
            amountMinor: 1_500
        )
        let pendingRecord = try await service.fetchWalletTopUpRecord(
            familyId: family.id,
            topUpId: checkout.topUpId
        )
        #expect(pendingRecord?.status == .pending)
        #expect(pendingRecord?.amountMinor == 1_500)

        let toppedUp = try await service.resolveWalletTopUp(
            familyId: family.id,
            topUpId: checkout.topUpId,
            status: .succeeded,
            stripePaymentIntentId: "pi_test_topup"
        )
        #expect(toppedUp.status == .succeeded)

        let walletAfterTopUp = try await service.fetchFamilyWalletSnapshot(familyId: family.id)
        #expect(walletAfterTopUp.wallet.availableMinor == 1_500)
        #expect(walletAfterTopUp.ledger.count == 1)
        #expect(walletAfterTopUp.ledger[0].type == .topUp)
        #expect(walletAfterTopUp.ledger[0].topUpId == checkout.topUpId)
        #expect(walletAfterTopUp.ledger[0].stripePaymentIntentId == "pi_test_topup")
        #expect(walletAfterTopUp.ledger[0].amountMinor == 1_500)

        _ = try await service.resolveWalletTopUp(
            familyId: family.id,
            topUpId: checkout.topUpId,
            status: .succeeded,
            stripePaymentIntentId: "pi_test_topup"
        )

        let snapshotAfterDuplicateWebhook = try await service.fetchFamilyWalletSnapshot(familyId: family.id)
        #expect(snapshotAfterDuplicateWebhook.wallet.availableMinor == 1_500)
        #expect(snapshotAfterDuplicateWebhook.ledger.count == 1)

        let adjusted = try await service.adjustFamilyWallet(
            familyId: family.id,
            amountMinor: -500,
            note: "Manual correction"
        )
        #expect(adjusted.availableMinor == 1_000)

        let snapshot = try await service.fetchFamilyWalletSnapshot(familyId: family.id)
        #expect(snapshot.wallet.availableMinor == 1_000)
        #expect(snapshot.ledger.count == 2)
        #expect(snapshot.ledger[0].type == .adjustment)
        #expect(snapshot.ledger[0].amountMinor == -500)
        #expect(snapshot.ledger[0].balanceAfterMinor == 1_000)
        #expect(snapshot.ledger[0].note == "Manual correction")
        #expect(snapshot.ledger[1].type == .topUp)
        #expect(snapshot.ledger[1].amountMinor == 1_500)

        do {
            _ = try await service.adjustFamilyWallet(
                familyId: family.id,
                amountMinor: -2_000,
                note: "Overdraft"
            )
            Issue.record("Expected overdraft adjustment to throw.")
        } catch {
            let nsError = error as NSError
            #expect(nsError.code == 409)
        }

        let finalSnapshot = try await service.fetchFamilyWalletSnapshot(familyId: family.id)
        #expect(finalSnapshot.wallet.availableMinor == 1_000)
        #expect(finalSnapshot.ledger.count == 2)
    }

    @Test
    func approvingProviderBackedGiftCardSubmissionDebitsWalletCreatesVaultAndHistoryAndRemovesSubmission() async throws {
        let fixture = try await GiftCardFixture.make()

        try await fixture.service.updateSubmissionStatus(
            familyId: fixture.family.id,
            submissionId: fixture.submission.id,
            status: .approved,
            rejectionReason: nil,
            giftCardFulfillment: nil
        )

        let kidProfile = try await fixture.service.fetchUserProfile(uid: fixture.kid.id)
        #expect(kidProfile?.stars == 80)

        let walletSnapshot = try await fixture.service.fetchFamilyWalletSnapshot(familyId: fixture.family.id)
        #expect(walletSnapshot.wallet.availableMinor == 350)
        #expect(fixture.service.mockGiftBitAvailableFunds() == 24_500)

        guard let debit = walletSnapshot.ledger.first(where: { $0.type == .giftCardDebit }) else {
            Issue.record("Expected a gift card debit ledger entry.")
            return
        }
        #expect(debit.amountMinor == -650)
        #expect(debit.balanceAfterMinor == 350)
        #expect(debit.provider == .giftbit)
        #expect(debit.brandName == "Tim Hortons")
        #expect(debit.faceValueMinor == 500)
        #expect(debit.serviceFeeMinor == 150)
        #expect(debit.walletChargeMinor == 650)
        #expect(debit.submissionId == fixture.submission.id)
        #expect(debit.rewardId == fixture.reward.id)
        #expect(debit.kidId == fixture.kid.id)
        #expect(debit.rewardName == fixture.reward.name)
        #expect(debit.note == "Ordered through GiftBit")

        let vaultItems = try await fixture.service.fetchGiftCardVaultItems(
            familyId: fixture.family.id,
            userId: fixture.kid.id,
            role: .kid
        )
        #expect(vaultItems.count == 1)

        guard let deliveredCard = vaultItems.first else {
            Issue.record("Expected a delivered gift card in the kid vault.")
            return
        }
        #expect(deliveredCard.brandName == "Tim Hortons")
        #expect(deliveredCard.rewardName == fixture.reward.name)
        #expect(deliveredCard.submissionId == fixture.submission.id)
        #expect(deliveredCard.provider == .giftbit)
        #expect(deliveredCard.brandCode == "TIMHORTONS")
        #expect(deliveredCard.valueMinor == 500)
        #expect(deliveredCard.serviceFeeMinor == 150)
        #expect(deliveredCard.walletChargeMinor == 650)
        #expect(deliveredCard.claimURL == "https://testbed.giftbit.com/direct/\(fixture.submission.id.uuidString.lowercased())")
        #expect(deliveredCard.code == nil)
        #expect(deliveredCard.pin == nil)
        #expect(deliveredCard.maskedCode == nil)
        #expect(deliveredCard.providerMetadata?["provider"] == "giftbit")
        #expect(deliveredCard.providerMetadata?["brandCode"] == "TIMHORTONS")

        let submissions = try await fixture.service.fetchSubmissions(familyId: fixture.family.id)
        #expect(submissions.isEmpty)

        let history = try await fixture.service.fetchHistory(familyId: fixture.family.id)
        #expect(history.count == 1)
        #expect(history[0].type == .rewardRedeemed)
        #expect(history[0].amount == -120)
        #expect(history[0].result == .approved)
        #expect(history[0].note == "Ordered through GiftBit")
        #expect(history[0].submissionId == fixture.submission.id)
    }

    @Test
    func providerBackedGiftCardUsesExistingGiftBitFundsAboveThresholdWithoutRefilling() async throws {
        let fixture = try await GiftCardFixture.make()
        fixture.service.configureMockGiftBit(availableFundsMinor: 12_000)

        try await fixture.service.updateSubmissionStatus(
            familyId: fixture.family.id,
            submissionId: fixture.submission.id,
            status: .approved,
            rejectionReason: nil,
            giftCardFulfillment: nil
        )

        #expect(fixture.service.mockGiftBitAvailableFunds() == 11_500)
    }

    @Test
    func providerBackedGiftCardDoesNotRefillWhenPendingAndAvailableFundsAlreadyMeetThreshold() async throws {
        let fixture = try await GiftCardFixture.make()
        fixture.service.configureMockGiftBit(availableFundsMinor: 0, pendingFundsMinor: 12_000)

        try await fixture.service.updateSubmissionStatus(
            familyId: fixture.family.id,
            submissionId: fixture.submission.id,
            status: .approved,
            rejectionReason: nil,
            giftCardFulfillment: nil
        )

        #expect(fixture.service.mockGiftBitAvailableFunds() == 11_500)
        #expect(fixture.service.mockGiftBitPendingFunds() == 0)
    }

    @Test
    func rejectingGiftCardSubmissionDoesNotCreateVaultOrDebitWallet() async throws {
        let fixture = try await GiftCardFixture.make()

        try await fixture.service.updateSubmissionStatus(
            familyId: fixture.family.id,
            submissionId: fixture.submission.id,
            status: .rejected,
            rejectionReason: "Not this week",
            giftCardFulfillment: nil
        )

        let kidProfile = try await fixture.service.fetchUserProfile(uid: fixture.kid.id)
        #expect(kidProfile?.stars == 200)

        let walletSnapshot = try await fixture.service.fetchFamilyWalletSnapshot(familyId: fixture.family.id)
        #expect(walletSnapshot.wallet.availableMinor == 1_000)
        #expect(walletSnapshot.ledger.count == 1)
        #expect(walletSnapshot.ledger[0].type == .topUp)

        let vaultItems = try await fixture.service.fetchGiftCardVaultItems(
            familyId: fixture.family.id,
            userId: fixture.kid.id,
            role: .kid
        )
        #expect(vaultItems.isEmpty)

        let submissions = try await fixture.service.fetchSubmissions(familyId: fixture.family.id)
        #expect(submissions.isEmpty)

        let history = try await fixture.service.fetchHistory(familyId: fixture.family.id)
        #expect(history.count == 1)
        #expect(history[0].result == .rejected)
        #expect(history[0].amount == 0)
        #expect(history[0].note == "Not this week")
    }

    @Test
    func approvingManualGiftCardWithoutFulfillmentLeavesSubmissionPending() async throws {
        let fixture = try await GiftCardFixture.make(provider: .manual)

        do {
            try await fixture.service.updateSubmissionStatus(
                familyId: fixture.family.id,
                submissionId: fixture.submission.id,
                status: .approved,
                rejectionReason: nil,
                giftCardFulfillment: nil
            )
            Issue.record("Expected approval without fulfillment to throw.")
        } catch {
            let nsError = error as NSError
            #expect(nsError.code == 422)
        }

        let kidProfile = try await fixture.service.fetchUserProfile(uid: fixture.kid.id)
        #expect(kidProfile?.stars == 200)

        let walletSnapshot = try await fixture.service.fetchFamilyWalletSnapshot(familyId: fixture.family.id)
        #expect(walletSnapshot.wallet.availableMinor == 1_000)
        #expect(walletSnapshot.ledger.count == 1)
        #expect(walletSnapshot.ledger[0].type == .topUp)

        let vaultItems = try await fixture.service.fetchGiftCardVaultItems(
            familyId: fixture.family.id,
            userId: fixture.kid.id,
            role: .kid
        )
        #expect(vaultItems.isEmpty)

        let submissions = try await fixture.service.fetchSubmissions(familyId: fixture.family.id)
        #expect(submissions.count == 1)
        #expect(submissions[0].id == fixture.submission.id)

        let history = try await fixture.service.fetchHistory(familyId: fixture.family.id)
        #expect(history.isEmpty)
    }

    @Test
    func providerGiftCardOrderFailureLeavesSubmissionPendingAndWalletUnchanged() async throws {
        let fixture = try await GiftCardFixture.make()
        fixture.service.configureMockGiftBit(orderShouldFail: true)

        do {
            try await fixture.service.updateSubmissionStatus(
                familyId: fixture.family.id,
                submissionId: fixture.submission.id,
                status: .approved,
                rejectionReason: nil,
                giftCardFulfillment: nil
            )
            Issue.record("Expected GiftBit order failure to throw.")
        } catch {
            let nsError = error as NSError
            #expect(nsError.code == 502)
        }

        let kidProfile = try await fixture.service.fetchUserProfile(uid: fixture.kid.id)
        #expect(kidProfile?.stars == 200)

        let walletSnapshot = try await fixture.service.fetchFamilyWalletSnapshot(familyId: fixture.family.id)
        #expect(walletSnapshot.wallet.availableMinor == 1_000)
        #expect(walletSnapshot.ledger.count == 1)
        #expect(walletSnapshot.ledger[0].type == .topUp)

        let vaultItems = try await fixture.service.fetchGiftCardVaultItems(
            familyId: fixture.family.id,
            userId: fixture.kid.id,
            role: .kid
        )
        #expect(vaultItems.isEmpty)

        let submissions = try await fixture.service.fetchSubmissions(familyId: fixture.family.id)
        #expect(submissions.count == 1)
        #expect(submissions[0].id == fixture.submission.id)

        let history = try await fixture.service.fetchHistory(familyId: fixture.family.id)
        #expect(history.isEmpty)
    }

    @Test
    func failedWalletTopUpLeavesWalletUnchanged() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Test Family", owner: parent)

        let checkout = try await service.createWalletTopUpCheckoutSession(
            familyId: family.id,
            parentUid: parent.id,
            amountMinor: 2_000
        )
        let failed = try await service.resolveWalletTopUp(
            familyId: family.id,
            topUpId: checkout.topUpId,
            status: .failed,
            stripePaymentIntentId: "pi_test_failed",
            failureMessage: "Card declined"
        )

        #expect(failed.status == .failed)
        #expect(failed.failureMessage == "Card declined")

        let snapshot = try await service.fetchFamilyWalletSnapshot(familyId: family.id)
        #expect(snapshot.wallet.availableMinor == 0)
        #expect(snapshot.ledger.isEmpty)
    }

    @Test
    func approvingMonthlyChoreSubmissionAdvancesDueDateAndRemovesSubmission() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Recurring Test", owner: parent)
        let kidInvite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: kidInvite.code, user: kid)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let dueDateBase = try #require(calendar.date(byAdding: .day, value: 2, to: today))
        let dueDate = try #require(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: dueDateBase))
        let expectedNextDueDate = try #require(calendar.date(byAdding: .month, value: 1, to: dueDate))

        let chore = Chore(
            name: "Clean Room",
            assignedTo: [kid.id],
            dueDate: dueDate,
            rewardStars: 15,
            punishmentStars: 5,
            frequency: .monthly,
            icon: "🧼"
        )
        try await service.saveChores([chore], familyId: family.id)

        let submission = Submission(
            type: .chore,
            kidUid: kid.id,
            choreId: chore.id,
            choreName: chore.name,
            rewardStars: chore.rewardStars
        )
        try await service.createSubmission(submission, familyId: family.id)

        try await service.updateSubmissionStatus(
            familyId: family.id,
            submissionId: submission.id,
            status: .approved,
            rejectionReason: nil,
            giftCardFulfillment: nil
        )

        let snapshot = try await service.fetchFamilySnapshot(familyId: family.id)
        guard let updatedChore = snapshot.chores.first(where: { $0.id == chore.id }) else {
            Issue.record("Expected approved chore to remain in the family snapshot.")
            return
        }

        #expect(updatedChore.frequency == .monthly)
        #expect(updatedChore.paused == false)
        #expect(updatedChore.dueDate == expectedNextDueDate)

        let submissions = try await service.fetchSubmissions(familyId: family.id)
        #expect(submissions.isEmpty)

        let kidProfile = try await service.fetchUserProfile(uid: kid.id)
        #expect(kidProfile?.stars == 15)

        let history = try await service.fetchHistory(familyId: family.id)
        #expect(history.count == 1)
        #expect(history[0].type == .choreCompleted)
        #expect(history[0].submissionId == submission.id)
    }

    @Test
    func approvingOnceChoreSubmissionRemovesKidFromAssignmentsWithoutPausingChore() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "One Time Test", owner: parent)
        let kidInvite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 2
        )
        let approvedKid = UserProfile(
            id: "kid-a-\(UUID().uuidString)",
            displayName: "Kid A"
        )
        let remainingKid = UserProfile(
            id: "kid-b-\(UUID().uuidString)",
            displayName: "Kid B"
        )
        _ = try await service.joinFamily(withInviteCode: kidInvite.code, user: approvedKid)
        _ = try await service.joinFamily(withInviteCode: kidInvite.code, user: remainingKid)

        let chore = Chore(
            name: "Special Errand",
            assignedTo: [approvedKid.id, remainingKid.id],
            dueDate: Date(),
            rewardStars: 20,
            punishmentStars: 5,
            frequency: .once,
            icon: "📦"
        )
        try await service.saveChores([chore], familyId: family.id)

        let submission = Submission(
            type: .chore,
            kidUid: approvedKid.id,
            choreId: chore.id,
            choreName: chore.name,
            rewardStars: chore.rewardStars
        )
        try await service.createSubmission(submission, familyId: family.id)

        try await service.updateSubmissionStatus(
            familyId: family.id,
            submissionId: submission.id,
            status: .approved,
            rejectionReason: nil,
            giftCardFulfillment: nil
        )

        let snapshot = try await service.fetchFamilySnapshot(familyId: family.id)
        guard let updatedChore = snapshot.chores.first(where: { $0.id == chore.id }) else {
            Issue.record("Expected once chore to remain after approval.")
            return
        }

        #expect(updatedChore.frequency == .once)
        #expect(updatedChore.paused == false)
        #expect(updatedChore.assignedTo == [remainingKid.id])

        let approvedKidProfile = try await service.fetchUserProfile(uid: approvedKid.id)
        #expect(approvedKidProfile?.stars == 20)

        let submissions = try await service.fetchSubmissions(familyId: family.id)
        #expect(submissions.isEmpty)
    }

    @Test
    func deletingLastParentDeletesFamilyAndDetachesRemainingMembers() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Archive Test", owner: parent)
        let kidInvite = try await service.createInvite(familyId: family.id, role: .kid, maxUses: 1)
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: kidInvite.code, user: kid)

        let checkout = try await service.createWalletTopUpCheckoutSession(
            familyId: family.id,
            parentUid: parent.id,
            amountMinor: 2_000
        )
        _ = try await service.resolveWalletTopUp(
            familyId: family.id,
            topUpId: checkout.topUpId,
            status: .succeeded,
            stripePaymentIntentId: "pi_archive_family"
        )

        guard let storedParent = try await service.fetchUserProfile(uid: parent.id) else {
            Issue.record("Expected stored parent profile to exist before deletion.")
            return
        }

        try await service.deleteAccountData(user: storedParent)

        let topUpRecord = try await service.fetchWalletTopUpRecord(
            familyId: family.id,
            topUpId: checkout.topUpId
        )
        #expect(topUpRecord == nil)

        do {
            _ = try await service.fetchFamilySnapshot(familyId: family.id)
            Issue.record("Expected deleted family snapshots to be unavailable.")
        } catch {
            let nsError = error as NSError
            #expect(nsError.code == 404)
        }

        let deletedParent = try await service.fetchUserProfile(uid: parent.id)
        #expect(deletedParent == nil)

        let detachedKid = try await service.fetchUserProfile(uid: kid.id)
        #expect(detachedKid?.familyId == nil)
        #expect(detachedKid?.role == nil)
    }

    @Test
    func savedPaymentCustomersRemainScopedPerParent() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parentA = UserProfile(
            id: "parent-a-\(UUID().uuidString)",
            displayName: "Parent A"
        )
        let family = try await service.createFamily(named: "Test Family", owner: parentA)

        let parentInvite = try await service.createInvite(
            familyId: family.id,
            role: .parent,
            maxUses: 1
        )
        let parentB = UserProfile(
            id: "parent-b-\(UUID().uuidString)",
            displayName: "Parent B"
        )
        _ = try await service.joinFamily(withInviteCode: parentInvite.code, user: parentB)

        let sessionA = try await service.createWalletPaymentMethodsSession(
            familyId: family.id,
            parentUid: parentA.id
        )
        let sessionB = try await service.createWalletPaymentMethodsSession(
            familyId: family.id,
            parentUid: parentB.id
        )

        #expect(!sessionA.customerId.isEmpty)
        #expect(!sessionB.customerId.isEmpty)
        #expect(sessionA.customerId != sessionB.customerId)
    }
}

private struct GiftCardFixture {
    let service: MockFirestoreService
    let family: Family
    let kid: UserProfile
    let reward: Reward
    let submission: Submission

    static func make(
        provider: GiftCardProvider = .giftbit,
        initialStars: Int = 200,
        walletMinor: Int = 1_000
    ) async throws -> GiftCardFixture {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "The Tests", owner: parent)
        let kidInvite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )

        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Avery Kid"
        )
        _ = try await service.joinFamily(withInviteCode: kidInvite.code, user: kid)
        _ = try await service.updateKidStars(
            kidId: kid.id,
            delta: initialStars,
            familyId: family.id
        )

        if walletMinor != 0 {
            let checkout = try await service.createWalletTopUpCheckoutSession(
                familyId: family.id,
                parentUid: parent.id,
                amountMinor: walletMinor
            )
            _ = try await service.resolveWalletTopUp(
                familyId: family.id,
                topUpId: checkout.topUpId,
                status: .succeeded,
                stripePaymentIntentId: "pi_seed_\(UUID().uuidString)"
            )
        }

        let reward = Reward(
            name: "Tim Hortons Gift Card",
            cost: 120,
            details: "Redeem for a $5 Tim Hortons gift card.",
            icon: "☕",
            kind: .giftCard,
            giftCardConfig: GiftCardConfig(
                provider: provider,
                brandCode: provider == .giftbit ? "TIMHORTONS" : nil,
                brandName: "Tim Hortons",
                displayValueMinor: 500,
                currencyCode: GiftCardCatalog.defaultCurrencyCode
            )
        )
        try await service.saveRewards([reward], familyId: family.id)

        let submission = Submission(
            type: .reward,
            kidUid: kid.id,
            rewardId: reward.id,
            rewardName: reward.name,
            rewardKind: reward.kind,
            giftCardConfig: reward.giftCardConfig,
            rewardCost: reward.cost
        )
        try await service.createSubmission(submission, familyId: family.id)

        return GiftCardFixture(
            service: service,
            family: family,
            kid: kid,
            reward: reward,
            submission: submission
        )
    }
}
