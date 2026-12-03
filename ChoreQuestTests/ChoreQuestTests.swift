import Foundation
import Testing
@testable import ChoreQuest

@MainActor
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
        #expect(walletSnapshot.wallet.availableMinor == 420)
        #expect(fixture.service.mockGiftBitAvailableFunds() == 24_500)

        guard let debit = walletSnapshot.ledger.first(where: { $0.type == .giftCardDebit }) else {
            Issue.record("Expected a gift card debit ledger entry.")
            return
        }
        #expect(debit.amountMinor == -580)
        #expect(debit.balanceAfterMinor == 420)
        #expect(debit.provider == .giftbit)
        #expect(debit.brandName == "Tim Hortons")
        #expect(debit.faceValueMinor == 500)
        #expect(debit.serviceFeeMinor == 80)
        #expect(debit.walletChargeMinor == 580)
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
        #expect(deliveredCard.serviceFeeMinor == 80)
        #expect(deliveredCard.walletChargeMinor == 580)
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
    func approvingPendingGiftCardAfterRewardEditUsesLatestCostAndValue() async throws {
        let fixture = try await GiftCardFixture.make(
            provider: .manual,
            initialStars: 300,
            walletMinor: 2_000
        )

        var updatedReward = fixture.reward
        updatedReward.name = "Tim Hortons Large Gift Card"
        updatedReward.cost = 140
        updatedReward.giftCardConfig = GiftCardConfig(
            provider: .manual,
            brandCode: nil,
            brandName: "Tim Hortons",
            displayValueMinor: 1_000,
            currencyCode: GiftCardCatalog.defaultCurrencyCode
        )
        try await fixture.service.saveRewards([updatedReward], familyId: fixture.family.id)

        try await fixture.service.updateSubmissionStatus(
            familyId: fixture.family.id,
            submissionId: fixture.submission.id,
            status: .approved,
            rejectionReason: nil,
            giftCardFulfillment: GiftCardFulfillment(
                claimURL: "https://example.com/redeem",
                note: "Delivered by parent"
            )
        )

        let kidProfile = try await fixture.service.fetchUserProfile(uid: fixture.kid.id)
        #expect(kidProfile?.stars == 160)

        let walletSnapshot = try await fixture.service.fetchFamilyWalletSnapshot(familyId: fixture.family.id)
        let expectedWalletChargeMinor = try #require(updatedReward.giftCardConfig?.walletChargeMinor)
        #expect(walletSnapshot.wallet.availableMinor == 2_000 - expectedWalletChargeMinor)

        let debit = try #require(walletSnapshot.ledger.first(where: { $0.type == .giftCardDebit }))
        #expect(debit.rewardName == updatedReward.name)
        #expect(debit.faceValueMinor == 1_000)
        #expect(debit.walletChargeMinor == expectedWalletChargeMinor)

        let vaultItems = try await fixture.service.fetchGiftCardVaultItems(
            familyId: fixture.family.id,
            userId: fixture.kid.id,
            role: .kid
        )
        let deliveredCard = try #require(vaultItems.first)
        #expect(deliveredCard.rewardName == updatedReward.name)
        #expect(deliveredCard.valueMinor == 1_000)
        #expect(deliveredCard.claimURL == "https://example.com/redeem")

        let history = try await fixture.service.fetchHistory(familyId: fixture.family.id)
        let historyEntry = try #require(history.first)
        #expect(historyEntry.title == updatedReward.name)
        #expect(historyEntry.amount == -140)
        #expect(historyEntry.note == "Delivered by parent")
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
        // Due later today, so the monthly submission window is open on any day of the month.
        let dueDate = try #require(calendar.date(bySettingHour: 23, minute: 0, second: 0, of: today))
        let expectedNextDueDate = try #require(calendar.date(byAdding: .month, value: 1, to: dueDate))

        let chore = Chore(
            name: "Clean Room",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: dueDate)],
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
            assignmentDueDate: dueDate,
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
    func choreBonusCalculatorUsesConfiguredBandsAndReturnsZeroForIneligibleOrLateSubmissions() throws {
        let bonusValues = ChoreBonusValues.default
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let submissionDate = calendar.startOfDay(for: Date())

        let dueInSixDays = try #require(calendar.date(byAdding: .day, value: 6, to: submissionDate))
        let dueInFourDays = try #require(calendar.date(byAdding: .day, value: 4, to: submissionDate))
        let dueInOneDay = try #require(calendar.date(byAdding: .day, value: 1, to: submissionDate))
        let dueToday = submissionDate
        let overdueDate = try #require(calendar.date(byAdding: .day, value: -1, to: submissionDate))

        #expect(bonusValues.bonusStars(for: .weekly, dueDate: dueInSixDays, submissionDate: submissionDate, calendar: calendar) == 3)
        #expect(bonusValues.bonusStars(for: .monthly, dueDate: dueInFourDays, submissionDate: submissionDate, calendar: calendar) == 2)
        #expect(bonusValues.bonusStars(for: .weekly, dueDate: dueInOneDay, submissionDate: submissionDate, calendar: calendar) == 1)
        #expect(bonusValues.bonusStars(for: .monthly, dueDate: dueToday, submissionDate: submissionDate, calendar: calendar) == 0)
        #expect(bonusValues.bonusStars(for: .monthly, dueDate: overdueDate, submissionDate: submissionDate, calendar: calendar) == 0)
        #expect(bonusValues.bonusStars(for: .daily, dueDate: dueInSixDays, submissionDate: submissionDate, calendar: calendar) == 0)
        #expect(bonusValues.bonusStars(for: .once, dueDate: dueInSixDays, submissionDate: submissionDate, calendar: calendar) == 0)
    }

    @Test
    @MainActor
    func submittingEarlyRecurringChoreStoresBonusStarsAndApprovalAwardsTotal() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()
        service.configureMockBonusValues(.default)

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Bonus Submission Test", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        // A weekly chore can only be submitted in its own Sunday–Saturday week, so
        // use the last day of this week; the bonus then depends on today's weekday.
        let weekStart = Chore.startOfWeekSunday(for: today, calendar: calendar)
        let dueDate = try #require(calendar.date(byAdding: .day, value: 6, to: weekStart))
        let expectedBonus = ChoreBonusValues.default.bonusStars(for: .weekly, dueDate: dueDate)

        let chore = Chore(
            name: "Garage Sweep",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: dueDate)],
            dueDate: dueDate,
            rewardStars: 10,
            punishmentStars: 3,
            frequency: .weekly,
            icon: "🧹"
        )
        try await service.saveChores([chore], familyId: family.id)

        let fixture = try await KidSessionFixture.make(kid: kid, service: service)
        await fixture.session.submitChoreEvidence(chore: chore, photoData: Data([0x01, 0x02, 0x03]))

        let submissions = try await service.fetchSubmissions(familyId: family.id)
        let storedSubmission = try #require(submissions.first)
        #expect(storedSubmission.assignmentDueDate == dueDate)
        #expect(storedSubmission.baseRewardStars == 10)
        #expect(storedSubmission.bonusStars == expectedBonus)
        #expect(storedSubmission.rewardStars == 10 + expectedBonus)

        try await service.updateSubmissionStatus(
            familyId: family.id,
            submissionId: storedSubmission.id,
            status: .approved,
            rejectionReason: nil,
            giftCardFulfillment: nil
        )

        let updatedKid = try await service.fetchUserProfile(uid: kid.id)
        #expect(updatedKid?.stars == 10 + expectedBonus)

        let history = try await service.fetchHistory(familyId: family.id)
        let historyEntry = try #require(history.first)
        #expect(historyEntry.amount == 10 + expectedBonus)
        #expect(historyEntry.assignmentDueDate == dueDate)
    }

    @Test
    @MainActor
    func approvingPendingChoreAfterRewardEditUsesLatestBaseStars() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()
        service.configureMockBonusValues(.default)

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Edited Chore Reward Test", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        // Weekly chores can only be submitted in their own Sunday–Saturday week.
        let weekStart = Chore.startOfWeekSunday(for: today, calendar: calendar)
        let dueDate = try #require(calendar.date(byAdding: .day, value: 6, to: weekStart))
        let expectedBonus = ChoreBonusValues.default.bonusStars(for: .weekly, dueDate: dueDate)

        var chore = Chore(
            name: "Garage Sweep",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: dueDate)],
            dueDate: dueDate,
            rewardStars: 10,
            punishmentStars: 3,
            frequency: .weekly,
            icon: "🧹"
        )
        try await service.saveChores([chore], familyId: family.id)

        let fixture = try await KidSessionFixture.make(kid: kid, service: service)
        await fixture.session.submitChoreEvidence(chore: chore, photoData: Data([0x01, 0x02, 0x03]))

        chore.rewardStars = 15
        try await service.saveChores([chore], familyId: family.id)

        let submissions = try await service.fetchSubmissions(familyId: family.id)
        let storedSubmission = try #require(submissions.first)
        #expect(storedSubmission.rewardStars == 10 + expectedBonus)
        #expect(storedSubmission.bonusStars == expectedBonus)

        try await service.updateSubmissionStatus(
            familyId: family.id,
            submissionId: storedSubmission.id,
            status: .approved,
            rejectionReason: nil,
            giftCardFulfillment: nil
        )

        let updatedKid = try await service.fetchUserProfile(uid: kid.id)
        #expect(updatedKid?.stars == 15 + expectedBonus)

        let history = try await service.fetchHistory(familyId: family.id)
        let historyEntry = try #require(history.first)
        #expect(historyEntry.title == chore.name)
        #expect(historyEntry.amount == 15 + expectedBonus)
        #expect(historyEntry.assignmentDueDate == dueDate)
    }

    @Test
    func assigneesInitializerPreservesPerAssigneeDueDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let dueDate = try #require(calendar.date(byAdding: .day, value: 3, to: today))

        let chore = Chore(
            name: "Unload Dishwasher",
            assignees: [
                ChoreAssignee(userId: "kid-a", dueDate: dueDate),
                ChoreAssignee(userId: "kid-b", dueDate: dueDate),
            ],
            dueDate: dueDate,
            rewardStars: 10,
            punishmentStars: 3,
            frequency: .weekly,
            icon: "🍽️"
        )

        #expect(chore.assignees.count == 2)
        #expect(chore.assignees.map(\.userId) == ["kid-a", "kid-b"])
        #expect(chore.dueDate(for: "kid-a") == dueDate)
        #expect(chore.dueDate(for: "kid-b") == dueDate)
        #expect(chore.dueDate == dueDate)
    }

    @Test
    @MainActor
    func loadFamilyDataLoadsConfiguredPredefinedChoresIntoChoresViewModel() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let configuredTemplates = [
            PredefinedChoreTemplate(name: "Sweep Floor", icon: "🧹"),
            PredefinedChoreTemplate(name: "Feed Pet", icon: "🐶"),
        ]
        service.configureMockPredefinedChores(configuredTemplates)

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Template Test", owner: parent)
        let fixture = try await ParentSessionFixture.make(parent: parent, service: service)

        await fixture.session.reloadFamilyDataForTesting(familyId: family.id)
        await fixture.session.ensureParentConfigLoaded()

        #expect(fixture.choresViewModel.predefinedChores == configuredTemplates)
    }

    @Test
    @MainActor
    func predefinedChoreFetchUsesCacheAndReturnsEmptyWhenBackendTemplatesBecomeEmpty() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let configuredTemplates = [
            PredefinedChoreTemplate(name: "Feed Pet", icon: "🐶"),
            PredefinedChoreTemplate(name: "Water Plants", icon: "🪴"),
        ]
        service.configureMockPredefinedChores(configuredTemplates)

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        _ = try await service.createFamily(named: "Template Cache Test", owner: parent)
        let fixture = try await ParentSessionFixture.make(parent: parent, service: service)

        let initialFetch = await fixture.session.fetchPredefinedChores(forceRefresh: true)
        #expect(initialFetch == configuredTemplates)

        service.configureMockPredefinedChores([])

        let cachedFetch = await fixture.session.fetchPredefinedChores()
        #expect(cachedFetch == configuredTemplates)

        let refreshedFetch = await fixture.session.fetchPredefinedChores(forceRefresh: true)
        #expect(refreshedFetch.isEmpty)
    }

    @Test
    @MainActor
    func parentConfigPreloadAndRepeatedFetchesOnlyReadEachConfigOncePerSession() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        service.configureMockPredefinedChores([
            PredefinedChoreTemplate(name: "Sweep Floor", icon: "🧹"),
            PredefinedChoreTemplate(name: "Feed Pet", icon: "🐶"),
        ])
        let configuredBonusValues = ChoreBonusValues(
            eligibleFrequencies: [.weekly, .monthly],
            items: [
                ChoreBonusRule(minimumDaysEarly: 7, bonusStars: 5),
                ChoreBonusRule(minimumDaysEarly: 0, bonusStars: 0),
            ]
        )
        service.configureMockBonusValues(configuredBonusValues)
        service.configureMockGiftBit(catalogItems: [
            GiftCardCatalogItem(
                provider: .giftbit,
                brandCode: "timhortonsca",
                displayName: "Tim Hortons",
                brandImageURL: nil,
                fallbackIcon: "☕",
                countryCode: "CA",
                currencyCode: "CAD",
                minValueMinor: 500,
                maxValueMinor: 10_000,
                allowedValuesMinor: [500, 1_000, 2_500]
            )
        ])

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Config Cache Test", owner: parent)
        let fixture = try await ParentSessionFixture.make(parent: parent, service: service)

        await fixture.session.reloadFamilyDataForTesting(familyId: family.id)
        await fixture.session.ensureParentConfigLoaded()
        _ = await fixture.session.fetchPredefinedChores()
        let fetchedBonusValues = try await fixture.session.fetchBonusValues()
        _ = await fixture.session.fetchGiftCardCatalog()
        await fixture.session.ensureParentConfigLoaded()

        #expect(service.mockPredefinedChoreFetches() == 1)
        #expect(service.mockBonusValuesFetches() == 1)
        #expect(service.mockGiftCardCatalogFetches() == 1)
        #expect(fetchedBonusValues == configuredBonusValues)
    }

    @Test
    @MainActor
    func bonusValuesFetchThrowsWhenBackendIsUnavailableOrInvalid() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        _ = try await service.createFamily(named: "Bonus Fallback Test", owner: parent)
        let fixture = try await ParentSessionFixture.make(parent: parent, service: service)

        do {
            _ = try await fixture.session.fetchBonusValues(forceRefresh: true)
            Issue.record("Expected unavailable bonus values config to throw.")
        } catch {
            #expect((error as NSError).localizedDescription == "The bonus values config is unavailable.")
        }
        #expect(fixture.session.choreBonusValues == .empty)

        service.configureMockBonusValuesFetchError("The bonus values config is invalid.")

        do {
            _ = try await fixture.session.fetchBonusValues(forceRefresh: true)
            Issue.record("Expected invalid bonus values config to throw.")
        } catch {
            #expect((error as NSError).localizedDescription == "The bonus values config is invalid.")
        }
        #expect(fixture.session.choreBonusValues == .empty)
    }

    @Test
    @MainActor
    func creatingFamilyStartsAndResumesParentOnboarding() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let authUser = AuthenticatedUser(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat",
            email: "parent@example.com"
        )
        try await service.saveUserProfile(
            UserProfile(id: authUser.id, displayName: "Parent Pat")
        )

        let session = try makeParentSession(authUser: authUser, service: service)
        await session.loadSessionForTesting(authUser)

        session.createFamily(named: "Onboarding Family")

        try await waitUntil("parent onboarding to start") {
            session.profile?.familyId != nil && session.isParentOnboardingActive
        }

        let familyId = try #require(session.profile?.familyId)
        #expect(session.currentParentOnboardingStep == .invite)

        let storedProfile = try #require(await service.fetchUserProfile(uid: authUser.id))
        #expect(storedProfile.parentOnboarding?.familyId == familyId)
        #expect(storedProfile.parentOnboarding?.completedAt == nil)

        let resumedSession = try makeParentSession(authUser: authUser, service: service)
        await resumedSession.loadSessionForTesting(authUser)

        #expect(resumedSession.isParentOnboardingActive)
        #expect(resumedSession.currentParentOnboardingStep == .invite)
    }

    @Test
    @MainActor
    func joiningFamilyAsParentDoesNotStartOnboarding() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let owner = UserProfile(
            id: "owner-\(UUID().uuidString)",
            displayName: "Owner Parent"
        )
        let family = try await service.createFamily(named: "Existing Family", owner: owner)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .parent,
            maxUses: 1
        )

        let authUser = AuthenticatedUser(
            id: "joiner-\(UUID().uuidString)",
            displayName: "Joining Parent",
            email: "joiner@example.com"
        )
        try await service.saveUserProfile(
            UserProfile(id: authUser.id, displayName: "Joining Parent")
        )

        let session = try makeParentSession(authUser: authUser, service: service)
        await session.loadSessionForTesting(authUser)

        session.joinFamily(withCode: invite.code)

        try await waitUntil("parent join flow to finish") {
            session.profile?.familyId == family.id && session.currentFamily?.id == family.id
        }

        #expect(session.isParentOnboardingActive == false)
        let storedProfile = try #require(await service.fetchUserProfile(uid: authUser.id))
        #expect(storedProfile.parentOnboarding == nil)
    }

    @Test
    @MainActor
    func starterChoresUseFixedOnboardingDefaults() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Starter Chores", owner: parent)
        let fixture = try await ParentSessionFixture.make(parent: parent, service: service)

        let templates = [
            PredefinedChoreTemplate(name: "Make Bed", icon: "🛏️"),
            PredefinedChoreTemplate(name: "Laundry", icon: "🧺"),
        ]
        try await fixture.session.addStarterChores(from: templates)

        let snapshot = try await service.fetchFamilySnapshot(familyId: family.id)
        let expectedDueDate = Calendar.current.startOfDay(for: Date())

        #expect(snapshot.chores.count == 2)
        #expect(snapshot.chores.map(\.name) == ["Make Bed", "Laundry"])
        #expect(snapshot.chores.map(\.icon) == ["🛏️", "🧺"])
        #expect(snapshot.chores.allSatisfy { $0.assignees.isEmpty })
        #expect(snapshot.chores.allSatisfy { $0.frequency == .daily })
        #expect(snapshot.chores.allSatisfy { $0.rewardStars == 10 })
        #expect(snapshot.chores.allSatisfy { $0.punishmentStars == 5 })
        #expect(snapshot.chores.allSatisfy { Calendar.current.isDate($0.dueDate, inSameDayAs: expectedDueDate) })
    }

    @Test
    @MainActor
    func starterGiftCardRewardsUseMinimumAllowedValueAndDerivedStarCost() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let giftCardItems = [
            GiftCardCatalogItem(
                provider: .giftbit,
                brandCode: "subwayca",
                displayName: "Subway",
                brandImageURL: nil,
                fallbackIcon: "🥪",
                countryCode: "CA",
                currencyCode: "CAD",
                minValueMinor: 500,
                maxValueMinor: 10_000,
                allowedValuesMinor: [500, 1_000, 2_500]
            ),
            GiftCardCatalogItem(
                provider: .manual,
                brandCode: "roblox-manual",
                displayName: "Roblox",
                brandImageURL: nil,
                fallbackIcon: "🎮",
                countryCode: "CA",
                currencyCode: "CAD",
                minValueMinor: 2_500,
                maxValueMinor: 10_000,
                allowedValuesMinor: [2_500, 4_000, 5_000]
            ),
        ]
        service.configureMockGiftBit(catalogItems: giftCardItems)

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Starter Rewards", owner: parent)
        let fixture = try await ParentSessionFixture.make(parent: parent, service: service)

        try await fixture.session.addStarterGiftCardRewards(from: giftCardItems)

        let snapshot = try await service.fetchFamilySnapshot(familyId: family.id)
        #expect(snapshot.rewards.count == 2)
        #expect(snapshot.rewards.map(\.name) == ["Subway", "Roblox"])
        #expect(snapshot.rewards.allSatisfy { $0.details.isEmpty })
        #expect(snapshot.rewards.map(\.icon) == ["🥪", "🎮"])
        #expect(snapshot.rewards.map(\.cost) == [50, 250])
        #expect(snapshot.rewards[0].giftCardConfig?.displayValueMinor == 500)
        #expect(snapshot.rewards[1].giftCardConfig?.displayValueMinor == 2_500)
    }

    @Test
    @MainActor
    func parentOnboardingProgressAdvancesAndCompletesAfterFinalStep() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Onboarding Progress", owner: parent)

        var storedParent = try #require(await service.fetchUserProfile(uid: parent.id))
        storedParent.parentOnboarding = ParentOnboardingState.started(for: family.id)
        try await service.saveUserProfile(storedParent)

        let fixture = try await ParentSessionFixture.make(parent: parent, service: service)

        try await fixture.session.completeParentOnboardingStep(.invite)
        #expect(fixture.session.currentParentOnboardingStep == .chores)

        try await fixture.session.skipParentOnboardingStep(.chores)
        #expect(fixture.session.currentParentOnboardingStep == .rewards)

        try await fixture.session.completeParentOnboardingStep(.rewards)
        #expect(fixture.session.currentParentOnboardingStep == .wallet)

        try await fixture.session.completeParentOnboardingStep(.wallet)

        #expect(fixture.session.isParentOnboardingActive == false)

        let completedProfile = try #require(await service.fetchUserProfile(uid: parent.id))
        #expect(completedProfile.parentOnboarding?.completedAt != nil)
    }

    @Test
    func approvingRecurringChoreSubmissionOnlyAdvancesApprovedKidDueDate() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Shared Recurring Test", owner: parent)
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

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let base = try #require(calendar.date(byAdding: .day, value: 2, to: today))
        let dueDate = try #require(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: base))
        let expectedNextDueDate = try #require(calendar.date(byAdding: .month, value: 1, to: dueDate))

        let chore = Chore(
            name: "Shared Room Reset",
            assignees: [
                ChoreAssignee(userId: approvedKid.id, dueDate: dueDate),
                ChoreAssignee(userId: remainingKid.id, dueDate: dueDate),
            ],
            dueDate: dueDate,
            rewardStars: 12,
            punishmentStars: 4,
            frequency: .monthly,
            icon: "🧺"
        )
        try await service.saveChores([chore], familyId: family.id)

        let submission = Submission(
            type: .chore,
            kidUid: approvedKid.id,
            choreId: chore.id,
            choreName: chore.name,
            assignmentDueDate: dueDate,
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
            Issue.record("Expected recurring chore to remain after approval.")
            return
        }

        #expect(updatedChore.dueDate(for: approvedKid.id) == expectedNextDueDate)
        #expect(updatedChore.dueDate(for: remainingKid.id) == dueDate)
        #expect(updatedChore.assignees.map(\.userId) == [approvedKid.id, remainingKid.id])
        #expect(updatedChore.dueDate == dueDate)

        let history = try await service.fetchHistory(familyId: family.id)
        #expect(history.count == 1)
        #expect(history[0].assignmentDueDate == dueDate)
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

        let dueDate = Date()
        let chore = Chore(
            name: "Special Errand",
            assignees: [
                ChoreAssignee(userId: approvedKid.id, dueDate: dueDate),
                ChoreAssignee(userId: remainingKid.id, dueDate: dueDate),
            ],
            dueDate: dueDate,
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
            assignmentDueDate: chore.dueDate(for: approvedKid.id),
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
        #expect(updatedChore.assignees.map(\.userId) == [remainingKid.id])

        let approvedKidProfile = try await service.fetchUserProfile(uid: approvedKid.id)
        #expect(approvedKidProfile?.stars == 20)

        let submissions = try await service.fetchSubmissions(familyId: family.id)
        #expect(submissions.isEmpty)
    }

    @Test
    @MainActor
    func kidPendingChoreRefreshReloadsApprovedRecurringChoreDueDate() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()
        service.configureMockBonusValues(.default)

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Kid Refresh Recurring", owner: parent)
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
        let base = try #require(calendar.date(byAdding: .day, value: 2, to: today))
        let dueDate = try #require(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: base))
        let expectedNextDueDate = try #require(calendar.date(byAdding: .day, value: 7, to: dueDate))

        let chore = Chore(
            name: "Bathroom Reset",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: dueDate)],
            dueDate: dueDate,
            rewardStars: 10,
            punishmentStars: 3,
            frequency: .weekly,
            icon: "🧼"
        )
        try await service.saveChores([chore], familyId: family.id)

        let fixture = try await KidSessionFixture.make(kid: kid, service: service)
        let initialLocalChore = try #require(fixture.choresViewModel.chores.first(where: { $0.id == chore.id }))
        #expect(initialLocalChore.dueDate(for: kid.id) == dueDate)

        await fixture.session.submitChoreEvidence(chore: chore, photoData: Data([0x01, 0x02, 0x03]))
        let expectedCycle = ChoreSubmissionCycle(choreId: chore.id, dueDate: dueDate)
        let initialPendingChoreCycles = await fixture.session.refreshKidPendingChoreCycles(previousPendingChoreCycles: [])
        #expect(initialPendingChoreCycles == Set([expectedCycle]))

        let submissions = try await service.fetchSubmissions(familyId: family.id)
        let submission = try #require(submissions.first)
        try await service.updateSubmissionStatus(
            familyId: family.id,
            submissionId: submission.id,
            status: .approved,
            rejectionReason: nil,
            giftCardFulfillment: nil
        )

        let refreshedPendingChoreCycles = await fixture.session.refreshKidPendingChoreCycles(
            previousPendingChoreCycles: initialPendingChoreCycles
        )

        #expect(refreshedPendingChoreCycles.isEmpty)

        let updatedLocalChore = try #require(fixture.choresViewModel.chores.first(where: { $0.id == chore.id }))
        #expect(updatedLocalChore.dueDate(for: kid.id) == expectedNextDueDate)
    }

    @Test
    @MainActor
    func kidPendingChoreRefreshRemovesApprovedOnceChoreFromKidAssignments() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()
        service.configureMockBonusValues(.default)

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Kid Refresh Once", owner: parent)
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
        let dueDate = try #require(calendar.date(byAdding: .day, value: 1, to: today))

        let chore = Chore(
            name: "Take Out Recycling",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: dueDate)],
            dueDate: dueDate,
            rewardStars: 8,
            punishmentStars: 2,
            frequency: .once,
            icon: "♻️"
        )
        try await service.saveChores([chore], familyId: family.id)

        let fixture = try await KidSessionFixture.make(kid: kid, service: service)
        await fixture.session.submitChoreEvidence(chore: chore, photoData: Data([0x01, 0x02, 0x03]))
        let expectedCycle = ChoreSubmissionCycle(choreId: chore.id, dueDate: dueDate)
        let initialPendingChoreCycles = await fixture.session.refreshKidPendingChoreCycles(previousPendingChoreCycles: [])
        #expect(initialPendingChoreCycles == Set([expectedCycle]))

        let submissions = try await service.fetchSubmissions(familyId: family.id)
        let submission = try #require(submissions.first)
        try await service.updateSubmissionStatus(
            familyId: family.id,
            submissionId: submission.id,
            status: .approved,
            rejectionReason: nil,
            giftCardFulfillment: nil
        )

        let refreshedPendingChoreCycles = await fixture.session.refreshKidPendingChoreCycles(
            previousPendingChoreCycles: initialPendingChoreCycles
        )

        #expect(refreshedPendingChoreCycles.isEmpty)

        let updatedLocalChore = try #require(fixture.choresViewModel.chores.first(where: { $0.id == chore.id }))
        #expect(updatedLocalChore.dueDate(for: kid.id) == nil)
        #expect(updatedLocalChore.isAssigned(to: kid.id) == false)
    }

    @Test
    @MainActor
    func kidPendingChoreRefreshKeepsPendingStateWhenFamilyReloadFails() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()
        service.configureMockBonusValues(.default)

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Kid Refresh Failure", owner: parent)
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
        let dueDate = try #require(calendar.date(byAdding: .day, value: 2, to: today))

        let chore = Chore(
            name: "Desk Cleanup",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: dueDate)],
            dueDate: dueDate,
            rewardStars: 9,
            punishmentStars: 3,
            frequency: .weekly,
            icon: "🧽"
        )
        try await service.saveChores([chore], familyId: family.id)

        let fixture = try await KidSessionFixture.make(kid: kid, service: service)
        await fixture.session.submitChoreEvidence(chore: chore, photoData: Data([0x01, 0x02, 0x03]))
        let expectedCycle = ChoreSubmissionCycle(choreId: chore.id, dueDate: dueDate)
        let initialPendingChoreCycles = await fixture.session.refreshKidPendingChoreCycles(previousPendingChoreCycles: [])
        #expect(initialPendingChoreCycles == Set([expectedCycle]))

        let submissions = try await service.fetchSubmissions(familyId: family.id)
        let submission = try #require(submissions.first)
        try await service.updateSubmissionStatus(
            familyId: family.id,
            submissionId: submission.id,
            status: .approved,
            rejectionReason: nil,
            giftCardFulfillment: nil
        )
        service.configureMockFamilySnapshotFetchError("Unable to refresh family snapshot.")

        let refreshedPendingChoreCycles = await fixture.session.refreshKidPendingChoreCycles(
            previousPendingChoreCycles: initialPendingChoreCycles
        )

        #expect(refreshedPendingChoreCycles == initialPendingChoreCycles)
        let unchangedLocalChore = try #require(fixture.choresViewModel.chores.first(where: { $0.id == chore.id }))
        #expect(unchangedLocalChore.dueDate(for: kid.id) == dueDate)
    }

    @Test
    @MainActor
    func reversingApprovedRecurringChoreRestoresOnlyApprovedKidsDueDate() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat",
            role: .parent
        )
        let family = try await service.createFamily(named: "Reverse Shared Recurring", owner: parent)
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

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let base = try #require(calendar.date(byAdding: .day, value: 2, to: today))
        let dueDate = try #require(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: base))
        let nextDueDate = try #require(calendar.date(byAdding: .month, value: 1, to: dueDate))

        let chore = Chore(
            name: "Closet Reset",
            assignees: [
                ChoreAssignee(userId: approvedKid.id, dueDate: dueDate),
                ChoreAssignee(userId: remainingKid.id, dueDate: dueDate),
            ],
            dueDate: dueDate,
            rewardStars: 10,
            punishmentStars: 4,
            frequency: .monthly,
            icon: "🧥"
        )
        try await service.saveChores([chore], familyId: family.id)

        let submission = Submission(
            type: .chore,
            kidUid: approvedKid.id,
            choreId: chore.id,
            choreName: chore.name,
            assignmentDueDate: dueDate,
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

        let sessionFixture = try await ParentSessionFixture.make(parent: parent, service: service)
        #expect(sessionFixture.session.profile?.familyId == family.id)
        #expect(sessionFixture.choresViewModel.chores.count == 1)
        let history = try await service.fetchHistory(familyId: family.id)
        let entry = try #require(history.first)
        let reversed = await sessionFixture.session.reverseHistoryEntry(entry)

        #expect(
            (
                reversed,
                sessionFixture.session.errorMessage,
                sessionFixture.session.profile?.familyId,
                sessionFixture.choresViewModel.chores.map(\.id)
            ) == (true, nil, family.id, [chore.id])
        )

        let updatedChore = try #require(sessionFixture.choresViewModel.chores.first(where: { $0.id == chore.id }))
        #expect(updatedChore.dueDate(for: approvedKid.id) == dueDate)
        #expect(updatedChore.dueDate(for: remainingKid.id) == dueDate)
        #expect(updatedChore.dueDate(for: approvedKid.id) != nextDueDate)
    }

    @Test
    @MainActor
    func kidDailyOverdueProcessingRollsToCurrentDay() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Kid Daily Overdue", owner: parent)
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
        _ = try await service.updateKidStars(kidId: kid.id, delta: 7, familyId: family.id)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let overdueDate = try #require(calendar.date(byAdding: .day, value: -1, to: today))

        let chore = Chore(
            name: "Make Bed",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: overdueDate)],
            dueDate: overdueDate,
            rewardStars: 5,
            punishmentStars: 4,
            frequency: .daily,
            icon: "🛏️"
        )
        try await service.saveChores([chore], familyId: family.id)

        let fixture = try await KidSessionFixture.make(
            kid: kid,
            service: service,
            shouldProcessOverdueChoresAutomatically: true
        )

        let updatedLocalChore = try #require(fixture.choresViewModel.chores.first(where: { $0.id == chore.id }))
        #expect(updatedLocalChore.dueDate(for: kid.id) == today)
        #expect(fixture.familyViewModel.kids.first(where: { $0.id == kid.id })?.stars == 3)

        let history = try await service.fetchHistory(familyId: family.id)
        #expect(history.count == 1)
        #expect(history.first?.type == .choreMissed)
        #expect(history.first?.kidId == kid.id)
    }

    @Test
    @MainActor
    func kidSessionLoadProcessesOverdueChoreWithoutParentLogin() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Kid Overdue Load", owner: parent)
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
        _ = try await service.updateKidStars(kidId: kid.id, delta: 7, familyId: family.id)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let overdueDate = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        let expectedNextDueDate = try #require(calendar.date(byAdding: .day, value: 7, to: overdueDate))

        let chore = Chore(
            name: "Entryway Sweep",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: overdueDate)],
            dueDate: overdueDate,
            rewardStars: 5,
            punishmentStars: 4,
            frequency: .weekly,
            icon: "🧹"
        )
        try await service.saveChores([chore], familyId: family.id)

        let fixture = try await KidSessionFixture.make(
            kid: kid,
            service: service,
            shouldProcessOverdueChoresAutomatically: true
        )

        let updatedLocalChore = try #require(fixture.choresViewModel.chores.first(where: { $0.id == chore.id }))
        #expect(updatedLocalChore.dueDate(for: kid.id) == expectedNextDueDate)
        #expect(fixture.familyViewModel.kids.first(where: { $0.id == kid.id })?.stars == 3)

        let history = try await service.fetchHistory(familyId: family.id)
        #expect(history.count == 1)
        #expect(history.first?.type == .choreMissed)
        #expect(history.first?.kidId == kid.id)

        let updatedKid = try await service.fetchUserProfile(uid: kid.id)
        #expect(updatedKid?.stars == 3)
    }

    @Test
    @MainActor
    func kidOverdueProcessingOnlyTouchesCurrentKidAssignments() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Kid Scope Shared Chore", owner: parent)
        let kidInvite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 2
        )
        let kidA = UserProfile(
            id: "kid-a-\(UUID().uuidString)",
            displayName: "Kid A"
        )
        let kidB = UserProfile(
            id: "kid-b-\(UUID().uuidString)",
            displayName: "Kid B"
        )
        _ = try await service.joinFamily(withInviteCode: kidInvite.code, user: kidA)
        _ = try await service.joinFamily(withInviteCode: kidInvite.code, user: kidB)
        _ = try await service.updateKidStars(kidId: kidA.id, delta: 7, familyId: family.id)
        _ = try await service.updateKidStars(kidId: kidB.id, delta: 5, familyId: family.id)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let overdueDate = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        let expectedNextDueDate = try #require(calendar.date(byAdding: .day, value: 7, to: overdueDate))

        let chore = Chore(
            name: "Shared Bathroom Reset",
            assignees: [
                ChoreAssignee(userId: kidA.id, dueDate: overdueDate),
                ChoreAssignee(userId: kidB.id, dueDate: overdueDate),
            ],
            dueDate: overdueDate,
            rewardStars: 8,
            punishmentStars: 4,
            frequency: .weekly,
            icon: "🧼"
        )
        try await service.saveChores([chore], familyId: family.id)

        let fixture = try await KidSessionFixture.make(kid: kidA, service: service)
        await fixture.session.processOverdueChoresForTesting()

        let updatedSnapshot = try await service.fetchFamilySnapshot(familyId: family.id)
        let updatedChore = try #require(updatedSnapshot.chores.first(where: { $0.id == chore.id }))
        #expect(updatedChore.dueDate(for: kidA.id) == expectedNextDueDate)
        #expect(updatedChore.dueDate(for: kidB.id) == overdueDate)

        let history = try await service.fetchHistory(familyId: family.id)
        #expect(history.count == 1)
        #expect(history.first?.kidId == kidA.id)

        let updatedKidA = try await service.fetchUserProfile(uid: kidA.id)
        let updatedKidB = try await service.fetchUserProfile(uid: kidB.id)
        #expect(updatedKidA?.stars == 3)
        #expect(updatedKidB?.stars == 5)
    }

    @Test
    @MainActor
    func staleKidSubmitRefreshesOverdueChoreAndPreventsSubmission() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()
        service.configureMockBonusValues(.default)

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Kid Stale Submit", owner: parent)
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
        _ = try await service.updateKidStars(kidId: kid.id, delta: 6, familyId: family.id)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let overdueDate = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        let expectedNextDueDate = try #require(calendar.date(byAdding: .day, value: 7, to: overdueDate))

        let chore = Chore(
            name: "Laundry Fold",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: overdueDate)],
            dueDate: overdueDate,
            rewardStars: 10,
            punishmentStars: 4,
            frequency: .weekly,
            icon: "🧺"
        )
        try await service.saveChores([chore], familyId: family.id)

        let fixture = try await KidSessionFixture.make(kid: kid, service: service)
        let staleLocalChore = try #require(fixture.choresViewModel.chores.first(where: { $0.id == chore.id }))
        #expect(staleLocalChore.dueDate(for: kid.id) == overdueDate)

        let didSubmit = await fixture.session.submitChoreEvidence(
            chore: staleLocalChore,
            photoData: Data([0x01, 0x02, 0x03])
        )

        #expect(didSubmit == false)
        #expect(fixture.session.errorMessage == ChoreSubmissionMessages.overdueMoved)

        let submissions = try await service.fetchSubmissions(familyId: family.id)
        #expect(submissions.isEmpty)

        let updatedLocalChore = try #require(fixture.choresViewModel.chores.first(where: { $0.id == chore.id }))
        #expect(updatedLocalChore.dueDate(for: kid.id) == expectedNextDueDate)
        #expect(fixture.familyViewModel.kids.first(where: { $0.id == kid.id })?.stars == 2)

        let history = try await service.fetchHistory(familyId: family.id)
        #expect(history.count == 1)
        #expect(history.first?.type == .choreMissed)

        let updatedKid = try await service.fetchUserProfile(uid: kid.id)
        #expect(updatedKid?.stars == 2)
    }

    @Test
    @MainActor
    func pendingDailySubmissionAdvancesWithoutPenaltyAndAllowsNextCycleSubmission() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()
        service.configureMockBonusValues(.default)

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Pending Daily Catch Up", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)
        _ = try await service.updateKidStars(kidId: kid.id, delta: 7, familyId: family.id)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let overdueDate = try #require(calendar.date(byAdding: .day, value: -1, to: today))

        let chore = Chore(
            name: "Feed the Fish",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: overdueDate)],
            dueDate: overdueDate,
            rewardStars: 5,
            punishmentStars: 4,
            frequency: .daily,
            icon: "🐠"
        )
        try await service.saveChores([chore], familyId: family.id)
        try await service.createSubmission(
            Submission(
                type: .chore,
                kidUid: kid.id,
                createdAt: overdueDate,
                choreId: chore.id,
                choreName: chore.name,
                assignmentDueDate: overdueDate,
                rewardStars: chore.rewardStars
            ),
            familyId: family.id
        )

        let fixture = try await KidSessionFixture.make(
            kid: kid,
            service: service,
            shouldProcessOverdueChoresAutomatically: true
        )

        let updatedLocalChore = try #require(fixture.choresViewModel.chores.first(where: { $0.id == chore.id }))
        #expect(updatedLocalChore.dueDate(for: kid.id) == today)
        #expect(fixture.familyViewModel.kids.first(where: { $0.id == kid.id })?.stars == 7)

        let historyAfterRefresh = try await service.fetchHistory(familyId: family.id)
        #expect(historyAfterRefresh.isEmpty)

        let didSubmitNextCycle = await fixture.session.submitChoreEvidence(
            chore: updatedLocalChore,
            photoData: Data([0x01, 0x02, 0x03])
        )

        #expect(didSubmitNextCycle == true)

        let submissions = try await service.fetchSubmissions(familyId: family.id)
        #expect(submissions.count == 2)
        #expect(Set(submissions.compactMap(\.assignmentDueDate)) == Set([overdueDate, today]))
    }

    @Test
    @MainActor
    func staleKidSubmitIsRejectedBeforeUploadingProof() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()
        service.configureMockBonusValues(.default)

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Kid Stale Submit Cleanup", owner: parent)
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
        let weekday = calendar.component(.weekday, from: today)
        let daysUntilWeekClose = max(0, 7 - weekday)
        let dueDate = try #require(calendar.date(byAdding: .day, value: daysUntilWeekClose, to: today))

        let chore = Chore(
            name: "Kitchen Reset",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: dueDate)],
            dueDate: dueDate,
            rewardStars: 8,
            punishmentStars: 3,
            frequency: .weekly,
            icon: "🍽️"
        )
        try await service.saveChores([chore], familyId: family.id)

        let storageService = TrackingStorageService()
        let fixture = try await KidSessionFixture.make(
            kid: kid,
            service: service,
            storageService: storageService
        )
        let localChore = try #require(fixture.choresViewModel.chores.first(where: { $0.id == chore.id }))

        var updatedChore = chore
        let nextDueDate = try #require(calendar.date(byAdding: .day, value: 7, to: dueDate))
        updatedChore.setDueDate(nextDueDate, for: kid.id)
        try await service.saveChores([updatedChore], familyId: family.id)

        let didSubmit = await fixture.session.submitChoreEvidence(
            chore: localChore,
            photoData: Data([0x01, 0x02, 0x03])
        )

        #expect(didSubmit == false)
        let uploadedPaths = storageService.recordedUploadedPaths()
        let deletedPaths = storageService.recordedDeletedPaths()
        // The session refreshes the chore before uploading, so a stale submit is
        // rejected without uploading (or leaving behind) any proof.
        #expect(uploadedPaths.isEmpty)
        #expect(deletedPaths.isEmpty)

        let submissions = try await service.fetchSubmissions(familyId: family.id)
        #expect(submissions.isEmpty)
    }

    @Test
    func createSubmissionRejectsStaleAssignmentDueDate() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Stale Due Validation", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let weekday = calendar.component(.weekday, from: today)
        let daysUntilWeekClose = max(0, 7 - weekday)
        let currentDueDate = try #require(calendar.date(byAdding: .day, value: daysUntilWeekClose, to: today))
        let staleDueDate = try #require(calendar.date(byAdding: .day, value: -1, to: currentDueDate))

        let chore = Chore(
            name: "Counter Wipe",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: currentDueDate)],
            dueDate: currentDueDate,
            rewardStars: 6,
            punishmentStars: 2,
            frequency: .weekly,
            icon: "🧽"
        )
        try await service.saveChores([chore], familyId: family.id)

        let submission = Submission(
            type: .chore,
            kidUid: kid.id,
            choreId: chore.id,
            choreName: chore.name,
            assignmentDueDate: staleDueDate,
            rewardStars: chore.rewardStars
        )

        do {
            try await service.createSubmission(submission, familyId: family.id)
            Issue.record("Expected stale chore submission to be rejected.")
        } catch {
            let nsError = error as NSError
            #expect(nsError.code == 409)
            #expect(nsError.localizedDescription == ChoreSubmissionMessages.overdueMoved)
        }
    }

    @Test
    func createSubmissionRejectsClosedWindowOverdueChore() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Closed Window Validation", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let overdueDate = try #require(calendar.date(byAdding: .day, value: -1, to: today))

        let chore = Chore(
            name: "Backpack Check",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: overdueDate)],
            dueDate: overdueDate,
            rewardStars: 4,
            punishmentStars: 2,
            frequency: .weekly,
            icon: "🎒"
        )
        try await service.saveChores([chore], familyId: family.id)

        let submission = Submission(
            type: .chore,
            kidUid: kid.id,
            choreId: chore.id,
            choreName: chore.name,
            assignmentDueDate: overdueDate,
            rewardStars: chore.rewardStars
        )

        do {
            try await service.createSubmission(submission, familyId: family.id)
            Issue.record("Expected overdue chore submission to be rejected.")
        } catch {
            let nsError = error as NSError
            #expect(nsError.code == 409)
            #expect(nsError.localizedDescription == ChoreSubmissionMessages.overdueMoved)
        }
    }

    @Test
    func createSubmissionRejectsUnassignedKid() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Unassigned Validation", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 2
        )
        let assignedKid = UserProfile(
            id: "kid-a-\(UUID().uuidString)",
            displayName: "Kid A"
        )
        let otherKid = UserProfile(
            id: "kid-b-\(UUID().uuidString)",
            displayName: "Kid B"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: assignedKid)
        _ = try await service.joinFamily(withInviteCode: invite.code, user: otherKid)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let weekday = calendar.component(.weekday, from: today)
        let daysUntilWeekClose = max(0, 7 - weekday)
        let dueDate = try #require(calendar.date(byAdding: .day, value: daysUntilWeekClose, to: today))

        let chore = Chore(
            name: "Desk Organize",
            assignees: [ChoreAssignee(userId: assignedKid.id, dueDate: dueDate)],
            dueDate: dueDate,
            rewardStars: 5,
            punishmentStars: 2,
            frequency: .weekly,
            icon: "🪑"
        )
        try await service.saveChores([chore], familyId: family.id)

        let submission = Submission(
            type: .chore,
            kidUid: otherKid.id,
            choreId: chore.id,
            choreName: chore.name,
            assignmentDueDate: dueDate,
            rewardStars: chore.rewardStars
        )

        do {
            try await service.createSubmission(submission, familyId: family.id)
            Issue.record("Expected unassigned kid submission to be rejected.")
        } catch {
            let nsError = error as NSError
            #expect(nsError.code == 409)
            #expect(nsError.localizedDescription == ChoreSubmissionMessages.noLongerAssigned)
        }
    }

    @Test
    func createSubmissionRejectsDuplicatePendingChore() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Duplicate Pending Validation", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let weekday = calendar.component(.weekday, from: today)
        let daysUntilWeekClose = max(0, 7 - weekday)
        let dueDate = try #require(calendar.date(byAdding: .day, value: daysUntilWeekClose, to: today))

        let chore = Chore(
            name: "Shoe Rack",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: dueDate)],
            dueDate: dueDate,
            rewardStars: 6,
            punishmentStars: 2,
            frequency: .weekly,
            icon: "👟"
        )
        try await service.saveChores([chore], familyId: family.id)

        let firstSubmission = Submission(
            type: .chore,
            kidUid: kid.id,
            choreId: chore.id,
            choreName: chore.name,
            assignmentDueDate: dueDate,
            rewardStars: chore.rewardStars
        )
        try await service.createSubmission(firstSubmission, familyId: family.id)

        let secondSubmission = Submission(
            type: .chore,
            kidUid: kid.id,
            choreId: chore.id,
            choreName: chore.name,
            assignmentDueDate: dueDate,
            rewardStars: chore.rewardStars
        )

        do {
            try await service.createSubmission(secondSubmission, familyId: family.id)
            Issue.record("Expected duplicate pending submission to be rejected.")
        } catch {
            let nsError = error as NSError
            #expect(nsError.code == 409)
            #expect(nsError.localizedDescription == ChoreSubmissionMessages.duplicatePending)
        }
    }

    @Test
    func createSubmissionAllowsNextRecurringCycleWhilePreviousCycleIsPending() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Recurring Pending Validation", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let previousDueDate = try #require(calendar.date(byAdding: .day, value: -1, to: today))

        var chore = Chore(
            name: "Lunchbox Cleanup",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: previousDueDate)],
            dueDate: previousDueDate,
            rewardStars: 6,
            punishmentStars: 2,
            frequency: .daily,
            icon: "🥪"
        )
        try await service.saveChores([chore], familyId: family.id)

        try await service.createSubmission(
            Submission(
                type: .chore,
                kidUid: kid.id,
                createdAt: previousDueDate,
                choreId: chore.id,
                choreName: chore.name,
                assignmentDueDate: previousDueDate,
                rewardStars: chore.rewardStars
            ),
            familyId: family.id
        )

        chore.setDueDate(today, for: kid.id)
        try await service.saveChores([chore], familyId: family.id)

        try await service.createSubmission(
            Submission(
                type: .chore,
                kidUid: kid.id,
                choreId: chore.id,
                choreName: chore.name,
                assignmentDueDate: today,
                rewardStars: chore.rewardStars
            ),
            familyId: family.id
        )

        let submissions = try await service.fetchSubmissions(familyId: family.id)
        #expect(submissions.count == 2)
        #expect(Set(submissions.compactMap(\.assignmentDueDate)) == Set([previousDueDate, today]))
    }

    @Test
    func lateApprovalOfPendingRecurringSubmissionDoesNotDoubleAdvanceCurrentDueDate() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Late Approval Daily", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let overdueDate = try #require(calendar.date(byAdding: .day, value: -1, to: today))

        var chore = Chore(
            name: "Practice Piano",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: overdueDate)],
            dueDate: overdueDate,
            rewardStars: 5,
            punishmentStars: 4,
            frequency: .daily,
            icon: "🎹"
        )
        try await service.saveChores([chore], familyId: family.id)

        let submission = Submission(
            type: .chore,
            kidUid: kid.id,
            createdAt: overdueDate,
            choreId: chore.id,
            choreName: chore.name,
            assignmentDueDate: overdueDate,
            rewardStars: chore.rewardStars
        )
        try await service.createSubmission(submission, familyId: family.id)
        chore.setDueDate(today, for: kid.id)
        try await service.saveChores([chore], familyId: family.id)
        try await service.updateSubmissionStatus(
            familyId: family.id,
            submissionId: submission.id,
            status: .approved,
            rejectionReason: nil,
            giftCardFulfillment: nil
        )

        let snapshot = try await service.fetchFamilySnapshot(familyId: family.id)
        let updatedChore = try #require(snapshot.chores.first(where: { $0.id == chore.id }))
        #expect(updatedChore.dueDate(for: kid.id) == today)

        let history = try await service.fetchHistory(familyId: family.id)
        let approvalEntry = try #require(history.first(where: { $0.submissionId == submission.id }))
        #expect(approvalEntry.assignmentDueDate == overdueDate)

        let updatedKid = try await service.fetchUserProfile(uid: kid.id)
        #expect(updatedKid?.stars == chore.rewardStars)
    }

    @Test
    func lateRejectionOfPendingRecurringSubmissionAppliesSinglePenaltyWithoutMovingCurrentDueDate() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Late Rejection Daily", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)
        _ = try await service.updateKidStars(kidId: kid.id, delta: 7, familyId: family.id)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let overdueDate = try #require(calendar.date(byAdding: .day, value: -1, to: today))

        var chore = Chore(
            name: "Sweep Kitchen",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: overdueDate)],
            dueDate: overdueDate,
            rewardStars: 5,
            punishmentStars: 4,
            frequency: .daily,
            icon: "🧹"
        )
        try await service.saveChores([chore], familyId: family.id)

        let submission = Submission(
            type: .chore,
            kidUid: kid.id,
            createdAt: overdueDate,
            choreId: chore.id,
            choreName: chore.name,
            assignmentDueDate: overdueDate,
            rewardStars: chore.rewardStars
        )
        try await service.createSubmission(submission, familyId: family.id)
        chore.setDueDate(today, for: kid.id)
        try await service.saveChores([chore], familyId: family.id)
        try await service.updateSubmissionStatus(
            familyId: family.id,
            submissionId: submission.id,
            status: .rejected,
            rejectionReason: "Too blurry",
            giftCardFulfillment: nil
        )

        let snapshot = try await service.fetchFamilySnapshot(familyId: family.id)
        let updatedChore = try #require(snapshot.chores.first(where: { $0.id == chore.id }))
        #expect(updatedChore.dueDate(for: kid.id) == today)

        let updatedKid = try await service.fetchUserProfile(uid: kid.id)
        #expect(updatedKid?.stars == 3)

        let history = try await service.fetchHistory(familyId: family.id)
        let rejectionEntry = try #require(history.first(where: { $0.submissionId == submission.id && $0.result == .rejected }))
        #expect(rejectionEntry.type == .choreCompleted)
        let penaltyEntry = try #require(history.first(where: { $0.type == .choreMissed && $0.assignmentDueDate == overdueDate }))
        #expect(penaltyEntry.amount == -4)
        #expect(penaltyEntry.note == "Too blurry")
    }

    @Test
    @MainActor
    func overdueProcessingIsIdempotentAcrossStaleKidSessions() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Kid Overdue Idempotency", owner: parent)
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
        _ = try await service.updateKidStars(kidId: kid.id, delta: 7, familyId: family.id)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let overdueDate = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        let expectedNextDueDate = try #require(calendar.date(byAdding: .day, value: 7, to: overdueDate))

        let chore = Chore(
            name: "Closet Sweep",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: overdueDate)],
            dueDate: overdueDate,
            rewardStars: 5,
            punishmentStars: 4,
            frequency: .weekly,
            icon: "🧹"
        )
        try await service.saveChores([chore], familyId: family.id)

        let firstSession = try await KidSessionFixture.make(kid: kid, service: service)
        let secondSession = try await KidSessionFixture.make(kid: kid, service: service)

        await firstSession.session.processOverdueChoresForTesting()
        await secondSession.session.processOverdueChoresForTesting()

        let history = try await service.fetchHistory(familyId: family.id)
        #expect(history.count == 1)
        let historyEntry = try #require(history.first)
        #expect(historyEntry.type == .choreMissed)
        #expect(historyEntry.amount == -4)
        #expect(historyEntry.assignmentDueDate == overdueDate)

        let updatedKid = try await service.fetchUserProfile(uid: kid.id)
        #expect(updatedKid?.stars == 3)

        // The app refreshes from the server before acting on a chore, so the stale
        // session should see the new due date once it reloads.
        await secondSession.session.reloadFamilyDataForTesting(familyId: family.id)
        let secondLocalChore = try #require(secondSession.choresViewModel.chores.first(where: { $0.id == chore.id }))
        #expect(secondLocalChore.dueDate(for: kid.id) == expectedNextDueDate)
    }

    @Test
    @MainActor
    func overdueProcessingPenalizesAndReschedulesOnlyOverdueAssignees() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat",
            role: .parent
        )
        let family = try await service.createFamily(named: "Overdue Shared Recurring", owner: parent)
        let kidInvite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 2
        )
        let overdueKid = UserProfile(
            id: "kid-a-\(UUID().uuidString)",
            displayName: "Kid A"
        )
        let futureKid = UserProfile(
            id: "kid-b-\(UUID().uuidString)",
            displayName: "Kid B"
        )
        _ = try await service.joinFamily(withInviteCode: kidInvite.code, user: overdueKid)
        _ = try await service.joinFamily(withInviteCode: kidInvite.code, user: futureKid)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let overdueDate = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        let futureDate = try #require(calendar.date(byAdding: .day, value: 1, to: today))
        let expectedNextOverdueDate = try #require(calendar.date(byAdding: .month, value: 1, to: overdueDate))

        var chore = Chore(
            name: "Shared Sink Cleanup",
            assignees: [
                ChoreAssignee(userId: overdueKid.id, dueDate: overdueDate),
                ChoreAssignee(userId: futureKid.id, dueDate: overdueDate),
            ],
            dueDate: overdueDate,
            rewardStars: 7,
            punishmentStars: 3,
            frequency: .monthly,
            icon: "🧽"
        )
        chore.setDueDate(futureDate, for: futureKid.id)
        try await service.saveChores([chore], familyId: family.id)

        let sessionFixture = try await ParentSessionFixture.make(parent: parent, service: service)
        #expect(sessionFixture.session.profile?.familyId == family.id)
        #expect(sessionFixture.choresViewModel.chores.count == 1)
        await sessionFixture.session.processOverdueChoresForTesting()

        #expect(
            (
                sessionFixture.session.errorMessage,
                sessionFixture.session.profile?.familyId,
                sessionFixture.choresViewModel.chores.map(\.id)
            ) == (nil, family.id, [chore.id])
        )

        let updatedChore = try #require(sessionFixture.choresViewModel.chores.first(where: { $0.id == chore.id }))
        #expect(updatedChore.dueDate(for: overdueKid.id) == expectedNextOverdueDate)
        #expect(updatedChore.dueDate(for: futureKid.id) == futureDate)

        let history = try await service.fetchHistory(familyId: family.id)
        #expect(history.count == 1)
        let historyEntry = try #require(history.first)
        #expect(historyEntry.type == .choreMissed)
        #expect(historyEntry.kidId == overdueKid.id)

        let overdueKidProfile = try await service.fetchUserProfile(uid: overdueKid.id)
        let futureKidProfile = try await service.fetchUserProfile(uid: futureKid.id)
        #expect(overdueKidProfile?.stars == 0)
        #expect(futureKidProfile?.stars == 0)
    }

    @Test
    @MainActor
    func overdueProcessingIsIdempotentAcrossStaleParentSessions() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat",
            role: .parent
        )
        let family = try await service.createFamily(named: "Overdue Idempotency", owner: parent)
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
        _ = try await service.updateKidStars(kidId: kid.id, delta: 7, familyId: family.id)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let overdueDate = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        let expectedNextDueDate = try #require(calendar.date(byAdding: .day, value: 7, to: overdueDate))

        let chore = Chore(
            name: "Hallway Sweep",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: overdueDate)],
            dueDate: overdueDate,
            rewardStars: 5,
            punishmentStars: 4,
            frequency: .weekly,
            icon: "🧹"
        )
        try await service.saveChores([chore], familyId: family.id)

        let firstSession = try await ParentSessionFixture.make(parent: parent, service: service)
        let secondSession = try await ParentSessionFixture.make(parent: parent, service: service)

        await firstSession.session.processOverdueChoresForTesting()
        await secondSession.session.processOverdueChoresForTesting()

        let history = try await service.fetchHistory(familyId: family.id)
        #expect(history.count == 1)
        let historyEntry = try #require(history.first)
        #expect(historyEntry.type == .choreMissed)
        #expect(historyEntry.amount == -4)
        #expect(historyEntry.assignmentDueDate == overdueDate)

        let refreshedSnapshot = try await service.fetchFamilySnapshot(familyId: family.id)
        let updatedChore = try #require(refreshedSnapshot.chores.first(where: { $0.id == chore.id }))
        #expect(updatedChore.dueDate(for: kid.id) == expectedNextDueDate)

        let kidProfile = try await service.fetchUserProfile(uid: kid.id)
        #expect(kidProfile?.stars == 3)

        // The app refreshes from the server before acting on a chore, so the stale
        // session should see the new due date once it reloads.
        await secondSession.session.reloadFamilyDataForTesting(familyId: family.id)
        let secondLocalChore = try #require(secondSession.choresViewModel.chores.first(where: { $0.id == chore.id }))
        #expect(secondLocalChore.dueDate(for: kid.id) == expectedNextDueDate)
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

    @Test
    func kidProfilePersistenceRoundTripsLoginStreakFields() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let lastActiveDay = calendar.startOfDay(for: Date())

        let profile = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim",
            role: .kid,
            familyId: "family-1",
            loginStreak: 6,
            lastActiveDay: lastActiveDay
        )
        try await service.saveUserProfile(profile)

        let storedProfile = try #require(await service.fetchUserProfile(uid: profile.id))
        #expect(storedProfile.loginStreak == 6)
        #expect(storedProfile.lastActiveDay == lastActiveDay)
    }

    @Test
    @MainActor
    func kidSessionLoadInitializesLoginStreakToOne() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Kid Login Streak", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)

        let fixture = try await KidSessionFixture.make(kid: kid, service: service)
        let storedProfile = try #require(await service.fetchUserProfile(uid: kid.id))

        #expect(fixture.session.profile?.loginStreak == 1)
        #expect(fixture.session.profile?.lastActiveDay != nil)
        #expect(storedProfile.loginStreak == 1)
        #expect(storedProfile.lastActiveDay != nil)
    }

    @Test
    @MainActor
    func kidLoginStreakDoesNotIncrementTwiceOnSameDay() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Same Day Streak", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)

        let fixture = try await KidSessionFixture.make(kid: kid, service: service)
        let initialLastActiveDay = try #require(fixture.session.profile?.lastActiveDay)
        let laterToday = try #require(Calendar.current.date(byAdding: .hour, value: 8, to: initialLastActiveDay))

        await fixture.session.refreshKidLoginStreakIfNeeded(referenceDate: laterToday)

        let storedProfile = try #require(await service.fetchUserProfile(uid: kid.id))
        #expect(storedProfile.loginStreak == 1)
        #expect(storedProfile.lastActiveDay == initialLastActiveDay)
    }

    @Test
    @MainActor
    func kidLoginStreakIncrementsOnNextDay() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Next Day Streak", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)

        let fixture = try await KidSessionFixture.make(kid: kid, service: service)
        let initialLastActiveDay = try #require(fixture.session.profile?.lastActiveDay)
        let nextDay = try #require(Calendar.current.date(byAdding: .day, value: 1, to: initialLastActiveDay))

        await fixture.session.refreshKidLoginStreakIfNeeded(referenceDate: nextDay)

        let storedProfile = try #require(await service.fetchUserProfile(uid: kid.id))
        #expect(storedProfile.loginStreak == 2)
        #expect(storedProfile.lastActiveDay == Calendar.current.startOfDay(for: nextDay))
    }

    @Test
    @MainActor
    func kidLoginStreakResetsAfterGap() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto") ?? .current
        let today = calendar.startOfDay(for: Date())
        let oldLastActiveDay = try #require(calendar.date(byAdding: .day, value: -3, to: today))

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Gap Reset Streak", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)
        var storedKid = try #require(await service.fetchUserProfile(uid: kid.id))
        storedKid.loginStreak = 7
        storedKid.lastActiveDay = oldLastActiveDay
        try await service.saveUserProfile(storedKid)

        let fixture = try await KidSessionFixture.make(kid: kid, service: service)
        let referenceDate = try #require(calendar.date(byAdding: .day, value: 2, to: today))
        await fixture.session.refreshKidLoginStreakIfNeeded(referenceDate: referenceDate)

        let refreshedProfile = try #require(await service.fetchUserProfile(uid: kid.id))
        #expect(refreshedProfile.loginStreak == 1)
        #expect(refreshedProfile.lastActiveDay == calendar.startOfDay(for: referenceDate))
    }

    @Test
    @MainActor
    func parentSessionDoesNotCreateLoginStreakFields() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        _ = try await service.createFamily(named: "Parent Streak Guard", owner: parent)

        let fixture = try await ParentSessionFixture.make(parent: parent, service: service)
        await fixture.session.refreshKidLoginStreakIfNeeded(referenceDate: Date())

        let storedParent = try #require(await service.fetchUserProfile(uid: parent.id))
        #expect(storedParent.loginStreak == nil)
        #expect(storedParent.lastActiveDay == nil)
    }

    @Test
    func kidStatsSnapshotGroupsFavoriteGiftCardByBrand() {
        let kidId = "kid-1"
        let now = Date()
        let timsRewardId = UUID()
        let items = [
            GiftCardVaultItem(
                kidId: kidId,
                familyId: "family-1",
                rewardId: timsRewardId,
                submissionId: UUID(),
                rewardName: "Tim Hortons $5",
                brandName: "Tim Hortons",
                provider: .giftbit,
                brandCode: "TIMHORTONS",
                valueMinor: 500,
                deliveredAt: now
            ),
            GiftCardVaultItem(
                kidId: kidId,
                familyId: "family-1",
                rewardId: UUID(),
                submissionId: UUID(),
                rewardName: "Tim Hortons $10",
                brandName: "Tim Hortons",
                provider: .giftbit,
                brandCode: "TIMHORTONS",
                valueMinor: 1000,
                deliveredAt: now.addingTimeInterval(-100)
            ),
            GiftCardVaultItem(
                kidId: kidId,
                familyId: "family-1",
                rewardId: UUID(),
                submissionId: UUID(),
                rewardName: "Starbucks",
                brandName: "Starbucks",
                provider: .giftbit,
                brandCode: "STARBUCKS",
                valueMinor: 500,
                deliveredAt: now.addingTimeInterval(-200)
            ),
        ]

        let snapshot = KidProfileStatsSnapshot.make(
            profile: UserProfile(id: kidId, displayName: "Kid Kim", role: .kid, loginStreak: 3),
            history: [],
            giftCardVaultItems: items
        )

        #expect(snapshot.favoriteGiftCardName == "Tim Hortons")
    }

    @Test
    func kidStatsSnapshotBreaksFavoriteGiftCardTiesByMostRecentRedemption() {
        let kidId = "kid-1"
        let now = Date()
        let items = [
            GiftCardVaultItem(
                kidId: kidId,
                familyId: "family-1",
                submissionId: UUID(),
                rewardName: "Tim Hortons",
                brandName: "Tim Hortons",
                provider: .giftbit,
                brandCode: "TIMHORTONS",
                valueMinor: 500,
                deliveredAt: now.addingTimeInterval(-300)
            ),
            GiftCardVaultItem(
                kidId: kidId,
                familyId: "family-1",
                submissionId: UUID(),
                rewardName: "Tim Hortons",
                brandName: "Tim Hortons",
                provider: .giftbit,
                brandCode: "TIMHORTONS",
                valueMinor: 500,
                deliveredAt: now.addingTimeInterval(-200)
            ),
            GiftCardVaultItem(
                kidId: kidId,
                familyId: "family-1",
                submissionId: UUID(),
                rewardName: "Starbucks",
                brandName: "Starbucks",
                provider: .giftbit,
                brandCode: "STARBUCKS",
                valueMinor: 500,
                deliveredAt: now.addingTimeInterval(-100)
            ),
            GiftCardVaultItem(
                kidId: kidId,
                familyId: "family-1",
                submissionId: UUID(),
                rewardName: "Starbucks",
                brandName: "Starbucks",
                provider: .giftbit,
                brandCode: "STARBUCKS",
                valueMinor: 500,
                deliveredAt: now
            ),
        ]

        let snapshot = KidProfileStatsSnapshot.make(
            profile: UserProfile(id: kidId, displayName: "Kid Kim", role: .kid),
            history: [],
            giftCardVaultItems: items
        )

        #expect(snapshot.favoriteGiftCardName == "Starbucks")
    }

    @Test
    func kidStatsSnapshotUsesFallbackWhenNoGiftCardsExist() {
        let snapshot = KidProfileStatsSnapshot.make(
            profile: UserProfile(id: "kid-1", displayName: "Kid Kim", role: .kid),
            history: [],
            giftCardVaultItems: []
        )

        #expect(snapshot.favoriteGiftCardName == KidProfileStatsSnapshot.noGiftCardsText)
    }

    @Test
    func kidStatsSnapshotCountsOnlyApprovedCompletedChores() {
        let kidId = "kid-1"
        let history = [
            HistoryEntry(
                type: .choreCompleted,
                kidId: kidId,
                title: "Make Bed",
                amount: 10,
                result: .approved
            ),
            HistoryEntry(
                type: .choreCompleted,
                kidId: kidId,
                title: "Laundry",
                amount: 0,
                result: .rejected
            ),
            HistoryEntry(
                type: .rewardRedeemed,
                kidId: kidId,
                title: "Movie Night",
                amount: -50,
                result: .approved
            ),
        ]

        let snapshot = KidProfileStatsSnapshot.make(
            profile: UserProfile(id: kidId, displayName: "Kid Kim", role: .kid),
            history: history,
            giftCardVaultItems: []
        )

        #expect(snapshot.completedChoresCount == 1)
    }

    @Test
    @MainActor
    func kidStatsSnapshotRefreshReflectsApprovedGiftCardRedemption() async throws {
        let fixture = try await GiftCardFixture.make()
        let sessionFixture = try await KidSessionFixture.make(kid: fixture.kid, service: fixture.service)

        let initialHistory = await sessionFixture.session.fetchHistory()
        let initialSnapshot = KidProfileStatsSnapshot.make(
            profile: sessionFixture.session.profile,
            history: initialHistory,
            giftCardVaultItems: sessionFixture.session.giftCardVaultItems
        )
        #expect(initialSnapshot.favoriteGiftCardName == KidProfileStatsSnapshot.noGiftCardsText)

        try await fixture.service.updateSubmissionStatus(
            familyId: fixture.family.id,
            submissionId: fixture.submission.id,
            status: .approved,
            rejectionReason: nil,
            giftCardFulfillment: nil
        )

        await sessionFixture.session.refreshKidLoginStreakIfNeeded(referenceDate: Date())
        _ = await sessionFixture.session.refreshFamilyFromServer(preserveCurrentStateOnFailure: true)
        let refreshedHistory = await sessionFixture.session.fetchHistory()
        let refreshedSnapshot = KidProfileStatsSnapshot.make(
            profile: sessionFixture.session.profile,
            history: refreshedHistory,
            giftCardVaultItems: sessionFixture.session.giftCardVaultItems
        )

        #expect(refreshedSnapshot.favoriteGiftCardName == "Tim Hortons")
    }

    @Test
    @MainActor
    func kidStatsSnapshotRefreshReflectsApprovedChoreCompletion() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        let family = try await service.createFamily(named: "Stats Chore Refresh", owner: parent)
        let invite = try await service.createInvite(
            familyId: family.id,
            role: .kid,
            maxUses: 1
        )
        let kid = UserProfile(
            id: "kid-\(UUID().uuidString)",
            displayName: "Kid Kim"
        )
        _ = try await service.joinFamily(withInviteCode: invite.code, user: kid)

        let dueDate = Calendar.current.startOfDay(for: Date())
        let chore = Chore(
            name: "Make Bed",
            assignees: [ChoreAssignee(userId: kid.id, dueDate: dueDate)],
            dueDate: dueDate,
            rewardStars: 10,
            punishmentStars: 4,
            frequency: .daily,
            icon: "🛏️"
        )
        try await service.saveChores([chore], familyId: family.id)

        let sessionFixture = try await KidSessionFixture.make(kid: kid, service: service)
        let initialHistory = await sessionFixture.session.fetchHistory()
        let initialSnapshot = KidProfileStatsSnapshot.make(
            profile: sessionFixture.session.profile,
            history: initialHistory,
            giftCardVaultItems: sessionFixture.session.giftCardVaultItems
        )
        #expect(initialSnapshot.completedChoresCount == 0)

        let submission = Submission(
            type: .chore,
            kidUid: kid.id,
            choreId: chore.id,
            choreName: chore.name,
            assignmentDueDate: dueDate,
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

        await sessionFixture.session.refreshKidLoginStreakIfNeeded(referenceDate: Date())
        _ = await sessionFixture.session.refreshFamilyFromServer(preserveCurrentStateOnFailure: true)
        let refreshedHistory = await sessionFixture.session.fetchHistory()
        let refreshedSnapshot = KidProfileStatsSnapshot.make(
            profile: sessionFixture.session.profile,
            history: refreshedHistory,
            giftCardVaultItems: sessionFixture.session.giftCardVaultItems
        )

        #expect(refreshedSnapshot.completedChoresCount == 1)
    }

    @Test
    func mockFeedbackSubmissionsStoreUserMessageAndTimestamp() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let before = Date()
        try await service.submitFeedback(
            message: "Great app, but the feedback button needed to exist.",
            userId: "user-feedback"
        )

        let submissions = service.mockFeedbackSubmissions()
        let submission = try #require(submissions.first)
        #expect(submissions.count == 1)
        #expect(submission.userId == "user-feedback")
        #expect(submission.message == "Great app, but the feedback button needed to exist.")
        #expect(submission.createdAt >= before)
    }

    @Test
    @MainActor
    func submittingFeedbackTrimsAndStoresForCurrentProfile() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        _ = try await service.createFamily(named: "Feedback Family", owner: parent)

        let fixture = try await ParentSessionFixture.make(parent: parent, service: service)
        try await fixture.session.submitFeedback(message: "  Loving the app so far.  ")

        let submissions = service.mockFeedbackSubmissions()
        let submission = try #require(submissions.first)
        #expect(submissions.count == 1)
        #expect(submission.userId == parent.id)
        #expect(submission.message == "Loving the app so far.")
    }

    @Test
    @MainActor
    func submittingFeedbackRejectsWhitespaceOnlyMessage() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let parent = UserProfile(
            id: "parent-\(UUID().uuidString)",
            displayName: "Parent Pat"
        )
        _ = try await service.createFamily(named: "Feedback Family", owner: parent)

        let fixture = try await ParentSessionFixture.make(parent: parent, service: service)

        do {
            try await fixture.session.submitFeedback(message: "  \n\t  ")
            Issue.record("Expected whitespace-only feedback to be rejected.")
        } catch {
            #expect((error as? LocalizedError)?.errorDescription == "Enter feedback before sending.")
        }

        #expect(service.mockFeedbackSubmissions().isEmpty)
    }

    @Test
    @MainActor
    func submittingFeedbackRequiresCurrentProfile() async throws {
        let service = MockFirestoreService.shared
        service.resetForTesting()

        let authUser = AuthenticatedUser(
            id: "feedback-\(UUID().uuidString)",
            displayName: "Feedback User",
            email: "feedback@example.com"
        )
        let session = try makeParentSession(authUser: authUser, service: service)

        do {
            try await session.submitFeedback(message: "Need a better invite flow.")
            Issue.record("Expected feedback submission without a loaded profile to fail.")
        } catch {
            #expect((error as? LocalizedError)?.errorDescription == "Unable to identify the current user.")
        }

        #expect(service.mockFeedbackSubmissions().isEmpty)
    }
}

@MainActor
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

@MainActor
private struct ParentSessionFixture {
    let session: AppSessionViewModel
    let familyViewModel: FamilyViewModel
    let choresViewModel: ChoresViewModel

    static func make(parent: UserProfile, service: MockFirestoreService) async throws -> ParentSessionFixture {
        let familyViewModel = FamilyViewModel()
        let choresViewModel = ChoresViewModel()
        let rewardsViewModel = RewardsViewModel()
        let authUser = AuthenticatedUser(
            id: parent.id,
            displayName: parent.displayName,
            email: "\(parent.id)@example.com"
        )
        let authService = PreviewAuthService(currentUser: authUser)
        let pushDefaults = try #require(UserDefaults(suiteName: "ParentSessionFixture.\(UUID().uuidString)"))
        let session = AppSessionViewModel(
            authService: authService,
            firestoreService: service,
            storageService: MockStorageService(),
            familyViewModel: familyViewModel,
            choresViewModel: choresViewModel,
            rewardsViewModel: rewardsViewModel,
            pushService: PushNotificationService(
                authService: authService,
                firestoreService: service,
                userDefaults: pushDefaults
            ),
            shouldBootstrapOnInit: false,
            shouldProcessOverdueChoresAutomatically: false
        )
        let storedParent = try #require(await service.fetchUserProfile(uid: parent.id))
        let familyId = try #require(storedParent.familyId)
        let snapshot = try await service.fetchFamilySnapshot(familyId: familyId)
        session.installParentSessionForTesting(profile: storedParent, snapshot: snapshot)
        return ParentSessionFixture(
            session: session,
            familyViewModel: familyViewModel,
            choresViewModel: choresViewModel
        )
    }
}

@MainActor
private struct KidSessionFixture {
    let session: AppSessionViewModel
    let familyViewModel: FamilyViewModel
    let choresViewModel: ChoresViewModel

    static func make(
        kid: UserProfile,
        service: MockFirestoreService,
        storageService: StorageService? = nil,
        shouldProcessOverdueChoresAutomatically: Bool = false
    ) async throws -> KidSessionFixture {
        let familyViewModel = FamilyViewModel()
        let choresViewModel = ChoresViewModel()
        let rewardsViewModel = RewardsViewModel()
        let authUser = AuthenticatedUser(
            id: kid.id,
            displayName: kid.displayName,
            email: "\(kid.id)@example.com"
        )
        let authService = PreviewAuthService(currentUser: authUser)
        let pushDefaults = try #require(UserDefaults(suiteName: "KidSessionFixture.\(UUID().uuidString)"))
        let session = AppSessionViewModel(
            authService: authService,
            firestoreService: service,
            storageService: storageService ?? MockStorageService(),
            familyViewModel: familyViewModel,
            choresViewModel: choresViewModel,
            rewardsViewModel: rewardsViewModel,
            pushService: PushNotificationService(
                authService: authService,
                firestoreService: service,
                userDefaults: pushDefaults
            ),
            shouldBootstrapOnInit: false,
            shouldProcessOverdueChoresAutomatically: shouldProcessOverdueChoresAutomatically
        )
        await session.loadSessionForTesting(authUser)
        return KidSessionFixture(
            session: session,
            familyViewModel: familyViewModel,
            choresViewModel: choresViewModel
        )
    }
}

@MainActor
private final class TrackingStorageService: StorageService {
    private(set) var uploadedPaths: [String] = []
    private(set) var deletedPaths: [String] = []

    func upload(data: Data, to path: String, contentType: String?) async throws -> URL {
        uploadedPaths.append(path)
        return URL(fileURLWithPath: "/tmp/\(path)")
    }

    func delete(path: String) async throws {
        deletedPaths.append(path)
    }

    func recordedUploadedPaths() -> [String] {
        uploadedPaths
    }

    func recordedDeletedPaths() -> [String] {
        deletedPaths
    }
}

@MainActor
private func makeParentSession(
    authUser: AuthenticatedUser,
    service: MockFirestoreService
) throws -> AppSessionViewModel {
    let familyViewModel = FamilyViewModel()
    let choresViewModel = ChoresViewModel()
    let rewardsViewModel = RewardsViewModel()
    let authService = PreviewAuthService(currentUser: authUser)
    let pushDefaults = try #require(UserDefaults(suiteName: "ParentOnboardingSession.\(UUID().uuidString)"))
    return AppSessionViewModel(
        authService: authService,
        firestoreService: service,
        storageService: MockStorageService(),
        familyViewModel: familyViewModel,
        choresViewModel: choresViewModel,
        rewardsViewModel: rewardsViewModel,
        pushService: PushNotificationService(
            authService: authService,
            firestoreService: service,
            userDefaults: pushDefaults
        ),
        shouldBootstrapOnInit: false,
        shouldProcessOverdueChoresAutomatically: false
    )
}

@MainActor
private func waitUntil(
    _ description: String,
    timeoutNanoseconds: UInt64 = 3_000_000_000,
    pollNanoseconds: UInt64 = 50_000_000,
    condition: @escaping @MainActor () -> Bool
) async throws {
    let start = DispatchTime.now().uptimeNanoseconds
    while !condition() {
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        if elapsed >= timeoutNanoseconds {
            Issue.record("Timed out waiting for \(description).")
            return
        }
        try await Task.sleep(nanoseconds: pollNanoseconds)
    }
}
