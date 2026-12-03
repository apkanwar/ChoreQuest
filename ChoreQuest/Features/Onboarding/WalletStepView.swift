import SwiftUI

struct ParentOnboardingWalletStepView: View {
    /// 32 pt at the default text size; follows the user's text size setting.
    @ScaledMetric(relativeTo: .largeTitle) var balanceFontSize: CGFloat = 32

    let currencyCode: String
    let currentBalanceMinor: Int
    let selectedAmountMinor: Int
    let isPresentingCheckout: Bool
    let isFinalizingTopUp: Bool
    let onSelectAmount: (Int) -> Void
    let onPurchase: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ParentOnboardingStepIntro(
                        title: "Fund Your Family Wallet",
                        message: ""
                    )

                    walletSummaryCard
                    walletOptionCard

                    if isFinalizingTopUp {
                        ProgressView("Finalizing Wallet Top-Up...")
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 8)
                    }
                }
                .padding(AppSpacing.screenPadding)
            }

            ParentOnboardingFooterButton(
                title: "Purchase \(WalletCurrencyDisplay.string(fromMinor: selectedAmountMinor, currencyCode: currencyCode))",
                disabled: false,
                isLoading: isPresentingCheckout,
                action: onPurchase
            )
        }
    }
}

private extension ParentOnboardingWalletStepView {
    var walletSummaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Current Balance")
                .font(.headline)
            Text(WalletCurrencyDisplay.string(fromMinor: currentBalanceMinor, currencyCode: currencyCode))
                .font(.system(size: balanceFontSize, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .appCardStyle()
    }

    var walletOptionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            GiftCardValueTilePicker(
                title: "Choose Amount",
                valuesMinor: [1_000, 2_000, 5_000],
                currencyCode: currencyCode,
                selectedValueMinor: selectedAmountBinding
            )

            Text("The payment sheet opens immediately after you tap Purchase.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .appCardStyle()
    }

    var selectedAmountBinding: Binding<Int?> {
        Binding<Int?>(
            get: { selectedAmountMinor },
            set: { newValue in
                guard let newValue else { return }
                onSelectAmount(newValue)
            }
        )
    }
}
