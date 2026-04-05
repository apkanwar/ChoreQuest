import SwiftUI
#if canImport(StripePaymentSheet)
import StripePaymentSheet
#endif

private struct OnboardingInvitePresentation: Identifiable {
    let role: UserRole
    let code: String

    var id: String { "\(role.rawValue)-\(code)" }
}

struct ParentOnboardingFlowView: View {
    @EnvironmentObject private var session: AppSessionViewModel

    @State private var currentStep: ParentOnboardingStep?

    @State private var activeInvite: OnboardingInvitePresentation?
    @State private var isCreatingInvite = false
    @State private var inviteErrorMessage: String?

    @State private var predefinedChores: [PredefinedChoreTemplate] = []
    @State private var isLoadingPredefinedChores = false
    @State private var selectedPredefinedChores = Set<PredefinedChoreTemplate>()
    @State private var isSubmittingStarterChores = false

    @State private var giftCardItems: [GiftCardCatalogItem] = []
    @State private var isLoadingGiftCardItems = false
    @State private var selectedGiftCardItemIds = Set<String>()
    @State private var isSubmittingStarterRewards = false

    @State private var selectedWalletAmountMinor = 2_000
    @State private var isPresentingWalletCheckout = false
    @State private var isFinalizingWalletTopUp = false
#if canImport(StripePaymentSheet)
    @State private var walletPaymentSheet: PaymentSheet?
    @State private var isShowingWalletPaymentSheet = false
    @State private var pendingWalletTopUpId: String?
#endif

    @State private var onboardingErrorMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                AppColors.background
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    header

                    if let currentStep {
                        content(for: currentStep)
                    } else {
                        VStack(spacing: 16) {
                            ProgressView()
                            Text("Loading Onboarding…")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }

                if isCreatingInvite || activeInvite != nil {
                    inviteOverlay
                }
            }
            .interactiveDismissDisabled()
        }
        .task {
            if currentStep == nil {
                currentStep = session.currentParentOnboardingStep
            }
        }
        .task(id: currentStep) {
            guard let currentStep else { return }
            switch currentStep {
            case .invite, .wallet:
                break
            case .chores:
                await loadPredefinedChoresIfNeeded()
            case .rewards:
                await loadGiftCardItemsIfNeeded()
            }
        }
        .alert(
            "Unable to Continue",
            isPresented: Binding(
                get: { onboardingErrorMessage != nil || inviteErrorMessage != nil },
                set: { if !$0 { onboardingErrorMessage = nil; inviteErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(onboardingErrorMessage ?? inviteErrorMessage ?? "Unknown error")
        }
#if canImport(StripePaymentSheet)
        .background(walletPaymentSheetPresentationHost)
#endif
    }
}

private extension ParentOnboardingFlowView {
    var orderedSteps: [ParentOnboardingStep] {
        ParentOnboardingStep.allCases
    }

    var currentStepIndex: Int {
        guard let currentStep, let index = orderedSteps.firstIndex(of: currentStep) else {
            return 0
        }
        return index
    }

    var isBusy: Bool {
        isCreatingInvite || isSubmittingStarterChores || isSubmittingStarterRewards || isPresentingWalletCheckout || isFinalizingWalletTopUp
    }

    var header: some View {
        VStack(spacing: 48) {
            HStack(spacing: 8) {
                ForEach(Array(orderedSteps.enumerated()), id: \.element) { index, step in
                    Capsule()
                        .fill(progressColor(for: step, index: index))
                        .frame(height: 8)
                }
            }

            HStack {
                Spacer()

                Button("Skip") {
                    Task { await skipCurrentStep() }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .disabled(currentStep == nil || isBusy)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .frame(height: 178)
        .background {
            LinearGradient(
                colors: [.blue, .indigo],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea(edges: .top)
        }
        .shadow(color: Color.black.opacity(0.15), radius: 20, y: 10)
    }

    func progressColor(for step: ParentOnboardingStep, index: Int) -> Color {
        if index <= currentStepIndex {
            return .white
        }
        _ = step
        return Color.white.opacity(0.3)
    }

    @ViewBuilder
    func content(for step: ParentOnboardingStep) -> some View {
        switch step {
        case .invite:
            ParentOnboardingInviteStepView(
                isCreatingInvite: isCreatingInvite,
                isFinished: session.isParentOnboardingStepFinished(.invite),
                onCreateKidInvite: { Task { await createInvite(for: .kid) } },
                onCreateParentInvite: { Task { await createInvite(for: .parent) } },
                onContinue: moveToNextStep
            )
        case .chores:
            ParentOnboardingChoresStepView(
                predefinedChores: predefinedChores,
                isLoading: isLoadingPredefinedChores,
                loadErrorMessage: session.predefinedChoresLoadErrorMessage,
                selectedPredefinedChores: selectedPredefinedChores,
                isFinished: session.isParentOnboardingStepFinished(.chores),
                isSubmitting: isSubmittingStarterChores,
                onToggleTemplate: { template in
                    if selectedPredefinedChores.contains(template) {
                        selectedPredefinedChores.remove(template)
                    } else {
                        selectedPredefinedChores.insert(template)
                    }
                },
                onSubmit: { Task { await submitStarterChores() } }
            )
        case .rewards:
            ParentOnboardingRewardsStepView(
                giftCardItems: giftCardItems,
                isLoading: isLoadingGiftCardItems,
                loadErrorMessage: session.giftCardCatalogLoadErrorMessage,
                selectedGiftCardItemIds: selectedGiftCardItemIds,
                isFinished: session.isParentOnboardingStepFinished(.rewards),
                isSubmitting: isSubmittingStarterRewards,
                onToggleGiftCard: { item in
                    if selectedGiftCardItemIds.contains(item.id) {
                        selectedGiftCardItemIds.remove(item.id)
                    } else {
                        selectedGiftCardItemIds.insert(item.id)
                    }
                },
                onSubmit: { Task { await submitStarterRewards() } },
                starterValueMinor: starterGiftCardValue(for:),
                starterRewardCost: starterRewardCost(forMinor:)
            )
        case .wallet:
            ParentOnboardingWalletStepView(
                currencyCode: session.familyWallet.currencyCode,
                currentBalanceMinor: session.familyWallet.availableMinor,
                selectedAmountMinor: selectedWalletAmountMinor,
                isPresentingCheckout: isPresentingWalletCheckout,
                isFinalizingTopUp: isFinalizingWalletTopUp,
                onSelectAmount: { selectedWalletAmountMinor = $0 },
                onPurchase: { Task { await purchaseWalletTopUp() } }
            )
        }
    }

    @ViewBuilder
    var inviteOverlay: some View {
        ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()

            if isCreatingInvite {
                ProgressView("Generating invite...")
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(.thinMaterial)
                    )
            } else if let invite = activeInvite {
                FamilyInviteModal(
                    role: invite.role,
                    code: invite.code,
                    onClose: {
                        activeInvite = nil
                    }
                )
            }
        }
    }

    func moveToNextStep() {
        let nextIndex = currentStepIndex + 1
        guard orderedSteps.indices.contains(nextIndex) else { return }
        currentStep = orderedSteps[nextIndex]
    }

    func skipCurrentStep() async {
        guard let currentStep else { return }
        do {
            try await session.skipParentOnboardingStep(currentStep)
            if session.isParentOnboardingActive {
                moveToNextStep()
            }
        } catch {
            onboardingErrorMessage = error.localizedDescription
        }
    }

    @MainActor
    func createInvite(for role: UserRole) async {
        guard let familyId = session.currentFamily?.id else { return }
        activeInvite = nil
        inviteErrorMessage = nil
        isCreatingInvite = true

        do {
            let invite = try await sessionCreateInviteProxy(familyId: familyId, role: role)
            activeInvite = OnboardingInvitePresentation(role: role, code: invite.code)
            isCreatingInvite = false
            if !session.isParentOnboardingStepFinished(.invite) {
                try await session.completeParentOnboardingStep(.invite)
            }
        } catch {
            isCreatingInvite = false
            inviteErrorMessage = error.localizedDescription
        }
    }

    func loadPredefinedChoresIfNeeded() async {
        guard predefinedChores.isEmpty else { return }
        guard !isLoadingPredefinedChores else { return }
        isLoadingPredefinedChores = true
        defer { isLoadingPredefinedChores = false }
        predefinedChores = await session.fetchPredefinedChores()
    }

    func loadGiftCardItemsIfNeeded() async {
        guard giftCardItems.isEmpty else { return }
        guard !isLoadingGiftCardItems else { return }
        isLoadingGiftCardItems = true
        defer { isLoadingGiftCardItems = false }
        giftCardItems = await session.fetchGiftCardCatalog()
    }

    func submitStarterChores() async {
        if session.isParentOnboardingStepFinished(.chores) {
            moveToNextStep()
            return
        }
        let selected = predefinedChores.filter { selectedPredefinedChores.contains($0) }
        guard !selected.isEmpty else { return }

        isSubmittingStarterChores = true
        defer { isSubmittingStarterChores = false }

        do {
            try await session.addStarterChores(from: selected)
            try await session.completeParentOnboardingStep(.chores)
            selectedPredefinedChores.removeAll()
            moveToNextStep()
        } catch {
            onboardingErrorMessage = error.localizedDescription
        }
    }

    func submitStarterRewards() async {
        if session.isParentOnboardingStepFinished(.rewards) {
            moveToNextStep()
            return
        }
        let selectedItems = giftCardItems.filter { selectedGiftCardItemIds.contains($0.id) }
        guard !selectedItems.isEmpty else { return }

        isSubmittingStarterRewards = true
        defer { isSubmittingStarterRewards = false }

        do {
            try await session.addStarterGiftCardRewards(from: selectedItems)
            try await session.completeParentOnboardingStep(.rewards)
            selectedGiftCardItemIds.removeAll()
            moveToNextStep()
        } catch {
            onboardingErrorMessage = error.localizedDescription
        }
    }

    func starterGiftCardValue(for item: GiftCardCatalogItem) -> Int? {
        let values = (item.allowedValuesMinor ?? [])
            .filter { $0 >= item.minValueMinor && $0 <= item.maxValueMinor }
            .sorted()
        return values.first
    }

    func starterRewardCost(forMinor valueMinor: Int) -> Int {
        max(1, valueMinor / 10)
    }

    @MainActor
    func purchaseWalletTopUp() async {
#if canImport(StripePaymentSheet)
        guard !isPresentingWalletCheckout, !isFinalizingWalletTopUp else { return }
        isPresentingWalletCheckout = true

        do {
            let checkoutSession = try await session.createWalletTopUpCheckoutSession(amountMinor: selectedWalletAmountMinor)
            STPAPIClient.shared.publishableKey = checkoutSession.publishableKey

            var configuration = PaymentSheet.Configuration()
            configuration.merchantDisplayName = session.currentFamily?.name ?? "ChoreQuest"
            configuration.defaultBillingDetails.name = session.profile?.displayName
            configuration.defaultBillingDetails.email = session.userEmail
            configuration.returnURL = "chorequest://stripe-redirect"
            configuration.allowsDelayedPaymentMethods = false
            configuration.link = .init(display: .never)
            configuration.customer = .init(
                id: checkoutSession.customerId,
                customerSessionClientSecret: checkoutSession.customerSessionClientSecret
            )

            walletPaymentSheet = PaymentSheet(
                paymentIntentClientSecret: checkoutSession.paymentIntentClientSecret,
                configuration: configuration
            )
            pendingWalletTopUpId = checkoutSession.topUpId
            isPresentingWalletCheckout = false
            isShowingWalletPaymentSheet = false

            Task { @MainActor in
                isShowingWalletPaymentSheet = true
            }
        } catch {
            onboardingErrorMessage = error.localizedDescription
            isPresentingWalletCheckout = false
        }
#else
        onboardingErrorMessage = "Stripe PaymentSheet is not installed in this build."
#endif
    }

#if canImport(StripePaymentSheet)
    @ViewBuilder
    var walletPaymentSheetPresentationHost: some View {
        if let walletPaymentSheet {
            Color.clear
                .frame(width: 0, height: 0)
                .paymentSheet(
                    isPresented: $isShowingWalletPaymentSheet,
                    paymentSheet: walletPaymentSheet,
                    onCompletion: handleWalletPaymentSheetCompletion
                )
        }
    }

    @MainActor
    func handleWalletPaymentSheetCompletion(_ result: PaymentSheetResult) {
        guard let topUpId = pendingWalletTopUpId else {
            onboardingErrorMessage = "Unable to finalize wallet top-up."
            isShowingWalletPaymentSheet = false
            isPresentingWalletCheckout = false
            isFinalizingWalletTopUp = false
            walletPaymentSheet = nil
            return
        }

        Task {
            await handleWalletPaymentSheetResult(result, topUpId: topUpId)
            await MainActor.run {
                pendingWalletTopUpId = nil
                walletPaymentSheet = nil
                isShowingWalletPaymentSheet = false
            }
        }
    }

    @MainActor
    func handleWalletPaymentSheetResult(_ result: PaymentSheetResult, topUpId: String) async {
        switch result {
        case .completed:
            isFinalizingWalletTopUp = true
            let record = await session.awaitWalletTopUpCompletion(topUpId: topUpId)
            isFinalizingWalletTopUp = false
            isPresentingWalletCheckout = false
            if record?.status == .succeeded {
                do {
                    try await session.completeParentOnboardingStep(.wallet)
                } catch {
                    onboardingErrorMessage = error.localizedDescription
                }
            }
        case .canceled:
            isPresentingWalletCheckout = false
            isFinalizingWalletTopUp = false
            walletPaymentSheet = nil
            pendingWalletTopUpId = nil
        case .failed(let error):
            onboardingErrorMessage = error.localizedDescription
            isPresentingWalletCheckout = false
            isFinalizingWalletTopUp = false
            walletPaymentSheet = nil
            pendingWalletTopUpId = nil
        }
    }
#endif

}
