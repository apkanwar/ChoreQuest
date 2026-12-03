import SwiftUI
import OSLog
#if canImport(StripePaymentSheet)
import StripePaymentSheet
#endif

private let walletLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "ChoreQuest",
    category: "WalletTopUp"
)

enum WalletCurrencyDisplay {
    static func string(fromMinor amountMinor: Int, currencyCode: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currencyCode
        formatter.currencySymbol = ["USD", "CAD"].contains(currencyCode) ? "$" : formatter.currencySymbol
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 2

        let amount = NSDecimalNumber(value: amountMinor).dividing(by: NSDecimalNumber(value: 100))
        return formatter.string(from: amount) ?? CurrencyFormatter.string(fromMinor: amountMinor, currencyCode: currencyCode)
    }

    static func symbol(for currencyCode: String) -> String {
        if ["USD", "CAD"].contains(currencyCode) {
            return "$"
        }

        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currencyCode
        return formatter.currencySymbol
    }
}

private enum WalletActivityItem: Identifiable {
    case ledger(WalletLedgerEntry)
    case giftCard(GiftCardVaultItem)

    var id: String {
        switch self {
        case .ledger(let entry):
            return "ledger-\(entry.id.uuidString)"
        case .giftCard(let item):
            return "giftcard-\(item.id.uuidString)"
        }
    }

    var occurredAt: Date {
        switch self {
        case .ledger(let entry):
            return entry.createdAt
        case .giftCard(let item):
            return item.deliveredAt
        }
    }
}

struct ParentWalletView: View {
    /// 34 pt at the default text size; follows the user's text size setting.
    @ScaledMetric(relativeTo: .largeTitle) var balanceFontSize: CGFloat = 34

    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.dismiss) private var dismiss

    let showsDismissButton: Bool

    @State private var isPresentingTopUp = false
    @State private var isLoadingPaymentMethods = false
#if canImport(StripePaymentSheet)
    @State private var customerSheet: CustomerSheet?
#endif

    init(showsDismissButton: Bool = false) {
        self.showsDismissButton = showsDismissButton
    }

    var body: some View {
        NavigationStack {
            Form {
                summarySection
                paymentMethodsSection
                activitySection
            }
            .navigationTitle("Family Wallet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDismissButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(action: dismiss.callAsFunction) {
                            ToolbarDismissXmark()
                        }
                        .accessibilityLabel("Close")
                    }
                }
            }
            .task {
                await session.refreshFamilyFromServer()
            }
            .refreshable {
                await session.refreshFamilyFromServer()
            }
            .sheet(isPresented: $isPresentingTopUp) {
                WalletTopUpSheet()
                    .environmentObject(session)
            }
        }
    }
}

private extension ParentWalletView {
    var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(walletAmountString(fromMinor: session.familyWallet.availableMinor, currencyCode: session.familyWallet.currencyCode)) \(session.familyWallet.currencyCode)")
                    .font(.system(size: balanceFontSize, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Button {
                    isPresentingTopUp = true
                } label: {
                    Text("Add Funds")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 8)
            }
            .padding(.vertical, 4)
        }
    }

    var paymentMethodsSection: some View {
        Section {
            Button {
                Task {
                    await presentPaymentMethods()
                }
            } label: {
                HStack {
                    Label("Payment Methods", systemImage: "creditcard")
                    Spacer()
                    if isLoadingPaymentMethods {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(isLoadingPaymentMethods)
        }
    }

    var activitySection: some View {
        Section("Activity") {
            if activityItems.isEmpty {
                Text("No activity yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(activityItems) { item in
                    activityRow(for: item)
                }
            }
        }
    }

    var activityItems: [WalletActivityItem] {
        let ledgerItems = session.walletLedger
            .filter { $0.type != .giftCardDebit }
            .map(WalletActivityItem.ledger)
        let giftCardItems = session.giftCardVaultItems.map(WalletActivityItem.giftCard)

        return (ledgerItems + giftCardItems).sorted { $0.occurredAt > $1.occurredAt }
    }

    @ViewBuilder
    func activityRow(for item: WalletActivityItem) -> some View {
        switch item {
        case .ledger(let entry):
            ledgerRow(entry)
        case .giftCard(let item):
            giftCardRow(item)
        }
    }

    func ledgerRow(_ entry: WalletLedgerEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(ledgerTitle(for: entry))
                    .font(.headline)
                Spacer()
                Text(walletAmountString(fromMinor: entry.amountMinor, currencyCode: entry.currencyCode))
                    .foregroundStyle(entry.amountMinor >= 0 ? Color.green : Color.red)
            }

            if let subtitle = ledgerSubtitle(for: entry) {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }

    func giftCardRow(_ item: GiftCardVaultItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(giftCardTitle(for: item))
                    .font(.headline)
                Spacer()
                Text("-\(walletAmountString(fromMinor: item.walletChargeMinor, currencyCode: item.currencyCode))")
                    .foregroundStyle(.red)
            }

            if let subtitle = giftCardSubtitle(for: item) {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Text(item.deliveredAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }

    func ledgerTitle(for entry: WalletLedgerEntry) -> String {
        switch entry.type {
        case .topUp:
            return "Funds Added"
        case .adjustment:
            return entry.amountMinor >= 0 ? "Wallet Adjustment" : "Wallet Deduction"
        case .giftCardDebit:
            return entry.rewardName ?? "Gift Card"
        }
    }

    func ledgerSubtitle(for entry: WalletLedgerEntry) -> String? {
        joinedDetails(entry.rewardName, entry.note)
    }

    func giftCardTitle(for item: GiftCardVaultItem) -> String {
        "Gift Card Redeemed"
    }

    func giftCardSubtitle(for item: GiftCardVaultItem) -> String? {
        let faceValue = CurrencyFormatter.string(fromMinor: item.valueMinor, currencyCode: item.currencyCode)
        return joinedDetails("\(item.brandName) - \(faceValue)", item.note)
    }

    func joinedDetails(_ values: String?...) -> String? {
        let items = values.compactMap { value -> String? in
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return items.isEmpty ? nil : items.joined(separator: " • ")
    }

    func walletAmountString(fromMinor amountMinor: Int, currencyCode: String) -> String {
        WalletCurrencyDisplay.string(fromMinor: amountMinor, currencyCode: currencyCode)
    }

    @MainActor
    func presentPaymentMethods() async {
#if canImport(StripePaymentSheet)
        walletLogger.notice("Payment methods tapped currency=\(self.session.familyWallet.currencyCode, privacy: .public)")
        guard let controller = AppSessionViewModel.presentingController() else {
            walletLogger.error("Payment methods aborted: missing presenting controller")
            session.errorMessage = "Unable to open payment methods right now."
            return
        }

        isLoadingPaymentMethods = true
        defer { isLoadingPaymentMethods = false }

        do {
            walletLogger.notice("Requesting payment methods session")
            let paymentMethodsSession = try await session.createWalletPaymentMethodsSession()
            walletLogger.notice(
                "Payment methods session received customerSuffix=\(String(paymentMethodsSession.customerId.suffix(6)), privacy: .public) hasCustomerSessionSecret=\(!paymentMethodsSession.customerSessionClientSecret.isEmpty) hasPublishableKey=\(!paymentMethodsSession.publishableKey.isEmpty)"
            )
            STPAPIClient.shared.publishableKey = paymentMethodsSession.publishableKey
            walletLogger.notice("Stripe publishable key configured for CustomerSheet")

            var configuration = CustomerSheet.Configuration()
            configuration.headerTextForSelectionScreen = "Manage your saved cards"
            configuration.defaultBillingDetails.name = session.profile?.displayName
            configuration.defaultBillingDetails.email = session.userEmail
            configuration.returnURL = WalletStripeConfiguration.returnURL

            let intentConfiguration = CustomerSheet.IntentConfiguration(
                setupIntentClientSecretProvider: {
                    walletLogger.notice("Requesting payment method setup intent")
                    do {
                        let setupIntentSession = try await session.createWalletPaymentMethodSetupIntent()
                        walletLogger.notice("Payment method setup intent received hasClientSecret=\(!setupIntentSession.setupIntentClientSecret.isEmpty)")
                        return setupIntentSession.setupIntentClientSecret
                    } catch {
                        walletLogger.error("Payment method setup intent request failed error=\(error.localizedDescription, privacy: .public)")
                        throw error
                    }
                }
            )

            walletLogger.notice("Creating Stripe CustomerSheet")
            let preparedCustomerSheet = CustomerSheet(
                configuration: configuration,
                intentConfiguration: intentConfiguration,
                customerSessionClientSecretProvider: {
                    .init(
                        customerId: paymentMethodsSession.customerId,
                        clientSecret: paymentMethodsSession.customerSessionClientSecret
                    )
                }
            )
            walletLogger.notice("Stripe CustomerSheet created")

            customerSheet = preparedCustomerSheet
            walletLogger.notice("Presenting Stripe CustomerSheet")
            preparedCustomerSheet.present(from: controller) { result in
                switch result {
                case .selected:
                    walletLogger.notice("Stripe CustomerSheet result: selected")
                    Task { @MainActor in
                        session.infoMessage = "Updated wallet payment methods"
                    }
                case .canceled:
                    walletLogger.notice("Stripe CustomerSheet result: canceled")
                    break
                case .error(let error):
                    walletLogger.error("Stripe CustomerSheet result: error=\(error.localizedDescription, privacy: .public)")
                    Task { @MainActor in
                        session.errorMessage = error.localizedDescription
                    }
                }
            }
        } catch {
            walletLogger.error("Payment methods flow failed before CustomerSheet presentation error=\(error.localizedDescription, privacy: .public)")
            session.errorMessage = error.localizedDescription
        }
#else
        walletLogger.error("Payment methods aborted: Stripe PaymentSheet unavailable in build")
        session.errorMessage = "Stripe PaymentSheet is not installed in this build."
#endif
    }
}

private enum WalletStripeConfiguration {
    static let returnURL = "chorequest://stripe-redirect"
}

struct WalletTopUpSheet: View {
    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var amountText: String
    @State private var isPresentingCheckout = false
    @State private var isFinalizingTopUp = false
#if canImport(StripePaymentSheet)
    @State private var paymentSheet: PaymentSheet?
    @State private var isShowingPaymentSheet = false
    @State private var pendingTopUpId: String?
#endif

    private let minimumTopUpMinor = 1_000
    private let onSuccessfulTopUp: (() -> Void)?

    init(initialAmountText: String = "10.00", onSuccessfulTopUp: (() -> Void)? = nil) {
        _amountText = State(initialValue: initialAmountText)
        self.onSuccessfulTopUp = onSuccessfulTopUp
    }

    var body: some View {
        NavigationStack {
            Form {
                amountSection

                if isFinalizingTopUp {
                    Section {
                        ProgressView("Finalizing wallet top-up...")
                    }
                }
            }
            .navigationTitle("Add Funds")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: dismiss.callAsFunction) {
                        ToolbarDismissXmark()
                    }
                    .accessibilityLabel("Cancel")
                    .disabled(isPresentingCheckout || isFinalizingTopUp)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button(actionButtonTitle) {
                    Task {
                        await purchase()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .background(.ultraThinMaterial)
                .disabled(isPresentingCheckout || isFinalizingTopUp || !canPurchase)
            }
#if canImport(StripePaymentSheet)
            .background(paymentSheetPresentationHost)
#endif
        }
    }

    private var amountSection: some View {
        Section {
            LabeledContent("Top-Up") {
                HStack(spacing: 8) {
                    Text(WalletCurrencyDisplay.symbol(for: session.familyWallet.currencyCode))
                        .foregroundStyle(.secondary)
                    TextField("10.00", text: $amountText)
                        .multilineTextAlignment(.trailing)
#if os(iOS)
                        .keyboardType(.decimalPad)
#endif
                        .frame(width: 96)
                }
            }
            if let validationMessage {
                Text(validationMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Amount")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Minimum top-up is \(WalletCurrencyDisplay.string(fromMinor: minimumTopUpMinor, currencyCode: session.familyWallet.currencyCode)) \(session.familyWallet.currencyCode).")
                Text(WalletDisclosure.text)
            }
        }
    }

    @MainActor
    private func purchase() async {
#if canImport(StripePaymentSheet)
        walletLogger.notice(
            "Purchase tapped amountText=\(self.amountText, privacy: .public) currency=\(self.session.familyWallet.currencyCode, privacy: .public)"
        )
        guard let amountMinor = parsedAmountMinor else {
            walletLogger.error("Purchase aborted: invalid amount text=\(self.amountText, privacy: .public)")
            session.errorMessage = "Enter a valid amount."
            return
        }
        guard amountMinor >= minimumTopUpMinor else {
            walletLogger.error("Purchase aborted: amount below minimum amountMinor=\(amountMinor)")
            session.errorMessage = "Minimum wallet top-up is \(WalletCurrencyDisplay.string(fromMinor: minimumTopUpMinor, currencyCode: session.familyWallet.currencyCode))."
            return
        }
        walletLogger.notice("Purchase validated amountMinor=\(amountMinor)")

        await MainActor.run {
            isPresentingCheckout = true
        }

        do {
            walletLogger.notice("Requesting wallet top-up checkout session")
            let checkoutSession = try await session.createWalletTopUpCheckoutSession(amountMinor: amountMinor)
            walletLogger.notice(
                "Checkout session received topUpId=\(checkoutSession.topUpId, privacy: .public) customerSuffix=\(String(checkoutSession.customerId.suffix(6)), privacy: .public) hasPISecret=\(!checkoutSession.paymentIntentClientSecret.isEmpty) hasCustomerSessionSecret=\(!checkoutSession.customerSessionClientSecret.isEmpty)"
            )
            STPAPIClient.shared.publishableKey = checkoutSession.publishableKey
            walletLogger.notice("Stripe publishable key configured")

            var configuration = PaymentSheet.Configuration()
            configuration.merchantDisplayName = "QuestNest"
            configuration.defaultBillingDetails.name = session.profile?.displayName
            configuration.defaultBillingDetails.email = session.userEmail
            configuration.returnURL = WalletStripeConfiguration.returnURL
            configuration.allowsDelayedPaymentMethods = false
            configuration.link = .init(display: .never)
            configuration.customer = .init(
                id: checkoutSession.customerId,
                customerSessionClientSecret: checkoutSession.customerSessionClientSecret
            )
            walletLogger.notice("Creating Stripe PaymentSheet")

            let preparedSheet = PaymentSheet(
                paymentIntentClientSecret: checkoutSession.paymentIntentClientSecret,
                configuration: configuration
            )
            walletLogger.notice("Stripe PaymentSheet created")

            await MainActor.run {
                paymentSheet = preparedSheet
                pendingTopUpId = checkoutSession.topUpId
                isPresentingCheckout = false
                isShowingPaymentSheet = false
            }
            walletLogger.notice("Prepared SwiftUI PaymentSheet presentation host")
            Task { @MainActor in
                walletLogger.notice("Triggering SwiftUI PaymentSheet presentation")
                isShowingPaymentSheet = true
            }
        } catch {
            walletLogger.error("Purchase flow failed before PaymentSheet presentation error=\(error.localizedDescription, privacy: .public)")
            await MainActor.run {
                session.errorMessage = error.localizedDescription
                isPresentingCheckout = false
            }
        }
#else
        walletLogger.error("Purchase aborted: Stripe PaymentSheet unavailable in build")
        session.errorMessage = "Stripe PaymentSheet is not installed in this build."
#endif
    }

    #if canImport(StripePaymentSheet)
    @ViewBuilder
    private var paymentSheetPresentationHost: some View {
        if let paymentSheet {
            Color.clear
                .frame(width: 0, height: 0)
                .paymentSheet(
                    isPresented: $isShowingPaymentSheet,
                    paymentSheet: paymentSheet,
                    onCompletion: handlePaymentSheetCompletion
                )
        }
    }

    @MainActor
    private func handlePaymentSheetCompletion(_ result: PaymentSheetResult) {
        let topUpId = pendingTopUpId
        switch result {
        case .completed:
            walletLogger.notice("Stripe PaymentSheet result: completed topUpId=\(topUpId ?? "missing", privacy: .public)")
        case .canceled:
            walletLogger.notice("Stripe PaymentSheet result: canceled topUpId=\(topUpId ?? "missing", privacy: .public)")
        case .failed(let error):
            walletLogger.error("Stripe PaymentSheet result: failed topUpId=\(topUpId ?? "missing", privacy: .public) error=\(error.localizedDescription, privacy: .public)")
        }

        guard let topUpId else {
            walletLogger.error("Stripe PaymentSheet result arrived without pending topUpId")
            session.errorMessage = "Unable to finalize wallet top-up."
            isShowingPaymentSheet = false
            isPresentingCheckout = false
            isFinalizingTopUp = false
            paymentSheet = nil
            return
        }

        Task {
            await handlePaymentSheetResult(result, topUpId: topUpId)
            await MainActor.run {
                pendingTopUpId = nil
                paymentSheet = nil
                isShowingPaymentSheet = false
            }
        }
    }

    @MainActor
    private func handlePaymentSheetResult(_ result: PaymentSheetResult, topUpId: String) async {
        switch result {
        case .completed:
            await MainActor.run {
                isFinalizingTopUp = true
            }
            let record = await session.awaitWalletTopUpCompletion(topUpId: topUpId)
            await MainActor.run {
                isFinalizingTopUp = false
                if record?.status == .succeeded {
                    onSuccessfulTopUp?()
                }
                if record == nil || record?.status == .pending || record?.status == .succeeded {
                    dismiss()
                }
            }
        case .canceled:
            await MainActor.run {
                isPresentingCheckout = false
                isFinalizingTopUp = false
                paymentSheet = nil
                pendingTopUpId = nil
            }
        case .failed(let error):
            await MainActor.run {
                session.errorMessage = error.localizedDescription
                isPresentingCheckout = false
                isFinalizingTopUp = false
                paymentSheet = nil
                pendingTopUpId = nil
            }
        }
    }
    #endif

    private var parsedAmountMinor: Int? {
        parseAmountMinor(from: amountText)
    }

    private var canPurchase: Bool {
        guard let parsedAmountMinor else { return false }
        return parsedAmountMinor >= minimumTopUpMinor
    }

    private var validationMessage: String? {
        let trimmed = amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let parsedAmountMinor else {
            return "Enter a valid amount."
        }
        guard parsedAmountMinor >= minimumTopUpMinor else {
            return "Minimum top-up is \(WalletCurrencyDisplay.string(fromMinor: minimumTopUpMinor, currencyCode: session.familyWallet.currencyCode))."
        }
        return nil
    }

    private func parseAmountMinor(from value: String) -> Int? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let sanitized = trimmed
            .replacingOccurrences(of: ",", with: ".")
            .filter { $0.isNumber || $0 == "." }

        guard !sanitized.isEmpty,
              sanitized.filter({ $0 == "." }).count <= 1,
              let decimalAmount = Decimal(string: sanitized, locale: Locale(identifier: "en_US_POSIX")),
              decimalAmount > 0 else {
            return nil
        }

        var amountMinorDecimal = decimalAmount * 100
        var roundedMinor = Decimal()
        NSDecimalRound(&roundedMinor, &amountMinorDecimal, 0, .plain)
        guard roundedMinor == amountMinorDecimal else {
            return nil
        }

        let amountMinor = NSDecimalNumber(decimal: roundedMinor).intValue
        return amountMinor > 0 ? amountMinor : nil
    }

    private var actionButtonTitle: String {
        if isFinalizingTopUp {
            return "Processing..."
        }
        if isPresentingCheckout {
            return "Opening Checkout..."
        }
        guard let parsedAmountMinor else {
            return "Purchase"
        }
        return "Purchase \(WalletCurrencyDisplay.string(fromMinor: parsedAmountMinor, currencyCode: session.familyWallet.currencyCode))"
    }
}

#if DEBUG
#Preview("Parent Wallet") {
    ParentWalletView(showsDismissButton: true)
        .environmentObject(AppSessionViewModel.previewParentSession())
}
#endif

/// Shown wherever a parent adds money to the family wallet, before payment.
enum WalletDisclosure {
    static let text = "Top-ups are final and non-refundable. Payments are processed securely by Stripe. Wallet funds can only be used for gift card rewards in QuestNest, cannot be withdrawn as cash, and are lost if the family is deleted."
}
