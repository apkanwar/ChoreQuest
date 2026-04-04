import SwiftUI
#if canImport(StripePaymentSheet)
import StripePaymentSheet
#endif

private enum WalletCurrencyDisplay {
    static func string(fromMinor amountMinor: Int, currencyCode: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        let resolvedCurrencyCode = normalizedCurrencyCode(from: currencyCode)
        formatter.currencyCode = resolvedCurrencyCode
        if ["USD", "CAD"].contains(resolvedCurrencyCode) {
            formatter.currencySymbol = "$"
        }
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 2

        let amount = NSDecimalNumber(value: amountMinor).dividing(by: NSDecimalNumber(value: 100))
        return formatter.string(from: amount) ?? CurrencyFormatter.string(fromMinor: amountMinor, currencyCode: currencyCode)
    }

    static func symbol(for currencyCode: String) -> String {
        let resolvedCurrencyCode = normalizedCurrencyCode(from: currencyCode)
        if ["USD", "CAD"].contains(resolvedCurrencyCode) {
            return "$"
        }

        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = resolvedCurrencyCode
        return formatter.currencySymbol ?? resolvedCurrencyCode
    }

    private static func normalizedCurrencyCode(from currencyCode: String) -> String {
        let trimmed = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return trimmed.isEmpty ? GiftCardCatalog.defaultCurrencyCode : trimmed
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
                        Button("Close") { dismiss() }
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
                    .font(.system(size: 34, weight: .bold, design: .rounded))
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
        guard let controller = AppSessionViewModel.presentingController() else {
            session.errorMessage = "Unable to open payment methods right now."
            return
        }

        isLoadingPaymentMethods = true
        defer { isLoadingPaymentMethods = false }

        do {
            let paymentMethodsSession = try await session.createWalletPaymentMethodsSession()
            STPAPIClient.shared.publishableKey = paymentMethodsSession.publishableKey

            var configuration = CustomerSheet.Configuration()
            configuration.headerTextForSelectionScreen = "Manage your saved cards"
            configuration.defaultBillingDetails.name = session.profile?.displayName
            configuration.defaultBillingDetails.email = session.userEmail
            configuration.returnURL = WalletStripeConfiguration.returnURL

            let intentConfiguration = CustomerSheet.IntentConfiguration(
                setupIntentClientSecretProvider: {
                    let setupIntentSession = try await session.createWalletPaymentMethodSetupIntent()
                    return setupIntentSession.setupIntentClientSecret
                }
            )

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

            customerSheet = preparedCustomerSheet
            preparedCustomerSheet.present(from: controller) { result in
                switch result {
                case .selected:
                    Task { @MainActor in
                        session.infoMessage = "Updated wallet payment methods"
                    }
                case .canceled:
                    break
                case .error(let error):
                    Task { @MainActor in
                        session.errorMessage = error.localizedDescription
                    }
                }
            }
        } catch {
            session.errorMessage = error.localizedDescription
        }
#else
        session.errorMessage = "Stripe PaymentSheet is not installed in this build."
#endif
    }
}

private enum WalletStripeConfiguration {
    static let returnURL = "chorequest://stripe-redirect"
}

private struct WalletTopUpSheet: View {
    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var amountText = "25.00"
    @State private var isPresentingCheckout = false
    @State private var isFinalizingTopUp = false
#if canImport(StripePaymentSheet)
    @State private var paymentSheet: PaymentSheet?
#endif

    var body: some View {
        NavigationStack {
            Form {
                LabeledContent("Amount") {
                    HStack(spacing: 8) {
                        Text(WalletCurrencyDisplay.symbol(for: session.familyWallet.currencyCode))
                        TextField("0.00", text: $amountText)
#if os(iOS)
                            .keyboardType(.decimalPad)
#endif
                            .multilineTextAlignment(.trailing)
                            .onChange(of: amountText) { _, newValue in
                                let sanitized = sanitizeAmountText(newValue)
                                if sanitized != newValue {
                                    amountText = sanitized
                                }
                            }
                        Text(session.familyWallet.currencyCode)
                            .foregroundStyle(.secondary)
                    }
                }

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
                    Button("Cancel") { dismiss() }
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
                .disabled(isPresentingCheckout || isFinalizingTopUp || purchaseAmountMinor <= 0)
            }
        }
    }

    @MainActor
    private func purchase() async {
#if canImport(StripePaymentSheet)
        guard let controller = AppSessionViewModel.presentingController() else {
            session.errorMessage = "Unable to open Stripe checkout right now."
            return
        }

        await MainActor.run {
            isPresentingCheckout = true
        }

        do {
            let checkoutSession = try await session.createWalletTopUpCheckoutSession(amountMinor: purchaseAmountMinor)
            STPAPIClient.shared.publishableKey = checkoutSession.publishableKey

            var configuration = PaymentSheet.Configuration()
            configuration.merchantDisplayName = session.currentFamily?.name ?? "ChoreQuest"
            configuration.defaultBillingDetails.name = session.profile?.displayName
            configuration.defaultBillingDetails.email = session.userEmail
            configuration.returnURL = WalletStripeConfiguration.returnURL
            configuration.allowsDelayedPaymentMethods = false
            configuration.customer = .init(
                id: checkoutSession.customerId,
                customerSessionClientSecret: checkoutSession.customerSessionClientSecret
            )

            let preparedSheet = PaymentSheet(
                paymentIntentClientSecret: checkoutSession.paymentIntentClientSecret,
                configuration: configuration
            )

            await MainActor.run {
                paymentSheet = preparedSheet
                isPresentingCheckout = false
            }

            preparedSheet.present(from: controller) { result in
                Task {
                    await handlePaymentSheetResult(result, topUpId: checkoutSession.topUpId)
                }
            }
        } catch {
            await MainActor.run {
                session.errorMessage = error.localizedDescription
                isPresentingCheckout = false
            }
        }
#else
        session.errorMessage = "Stripe PaymentSheet is not installed in this build."
#endif
    }

    #if canImport(StripePaymentSheet)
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
                if record == nil || record?.status == .pending || record?.status == .succeeded {
                    dismiss()
                }
            }
        case .canceled:
            await MainActor.run {
                isPresentingCheckout = false
                isFinalizingTopUp = false
            }
        case .failed(let error):
            await MainActor.run {
                session.errorMessage = error.localizedDescription
                isPresentingCheckout = false
                isFinalizingTopUp = false
            }
        }
    }
    #endif

    private var purchaseAmountMinor: Int {
        let trimmed = amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }

        let normalized = trimmed.replacingOccurrences(of: ",", with: "")
        guard let value = Double(normalized), value > 0 else { return 0 }
        return Int((value * 100).rounded())
    }

    private func sanitizeAmountText(_ value: String) -> String {
        var result = ""
        var hasSeparator = false
        var fractionDigits = 0

        for character in value {
            if character.isNumber {
                if hasSeparator {
                    guard fractionDigits < 2 else { continue }
                    fractionDigits += 1
                }
                result.append(character)
                continue
            }

            if character == "." || character == "," {
                guard !hasSeparator else { continue }
                hasSeparator = true
                result = result.isEmpty ? "0." : result + "."
            }
        }

        return result
    }

    private var actionButtonTitle: String {
        if isFinalizingTopUp {
            return "Processing..."
        }
        if isPresentingCheckout {
            return "Opening Checkout..."
        }
        return "Purchase"
    }
}

#if DEBUG
#Preview("Parent Wallet") {
    ParentWalletView(showsDismissButton: true)
        .environmentObject(AppSessionViewModel.previewParentSession())
}
#endif
