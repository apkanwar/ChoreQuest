import SwiftUI

struct GiftCardApprovalSheet: View {
    let submission: Submission
    let onApprove: () async -> Bool

    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var isSubmitting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                summarySection
                pricingSection
                footerSection
            }
            .navigationTitle("Approve Gift Card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: dismiss.callAsFunction) {
                        ToolbarDismissXmark()
                    }
                    .accessibilityLabel("Cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSubmitting ? "Submitting..." : "Approve") {
                        Task {
                            await approve()
                        }
                    }
                    .disabled(isSubmitting)
                }
            }
            .alert("Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "Unknown error")
            }
        }
    }
}

private extension GiftCardApprovalSheet {
    var giftCardConfig: GiftCardConfig? {
        submission.giftCardConfig
    }

    var summarySection: some View {
        Section("Reward") {
            LabeledContent("Name", value: submission.rewardName ?? submission.displayTitle)
            if let giftCardConfig {
                LabeledContent("Brand", value: giftCardConfig.brandName)
                LabeledContent(
                    "Value",
                    value: CurrencyFormatter.string(
                        fromMinor: giftCardConfig.displayValueMinor,
                        currencyCode: giftCardConfig.currencyCode
                    )
                )
            }
            LabeledContent("Cost", value: "\(submission.rewardCost ?? 0) stars")
        }
    }

    var pricingSection: some View {
        Section("Wallet Charge") {
            if let giftCardConfig {
                LabeledContent(
                    "Card Value",
                    value: CurrencyFormatter.string(
                        fromMinor: giftCardConfig.displayValueMinor,
                        currencyCode: giftCardConfig.currencyCode
                    )
                )
                LabeledContent(
                    "\(GiftCardPricing.serviceFeeDescriptionText)",
                    value: CurrencyFormatter.string(
                        fromMinor: giftCardConfig.serviceFeeMinor,
                        currencyCode: giftCardConfig.currencyCode
                    )
                )
                LabeledContent(
                    "Total",
                    value: CurrencyFormatter.string(
                        fromMinor: giftCardConfig.walletChargeMinor,
                        currencyCode: giftCardConfig.currencyCode
                    )
                )
            }
        }
    }

    var footerSection: some View {
        Section {
            Text("GiftBit will place the order after approval. If the family wallet does not have enough balance for the full bundled charge, approval will fail and the submission will remain pending.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    func approve() async {
        await MainActor.run {
            isSubmitting = true
        }
        let success = await onApprove()
        await MainActor.run {
            isSubmitting = false
            if success {
                dismiss()
            } else if let sessionErrorMessage = session.errorMessage {
                errorMessage = sessionErrorMessage
                session.errorMessage = nil
            }
        }
    }
}

#if DEBUG
#Preview("Gift Card Approval Sheet") {
    GiftCardApprovalSheet(
        submission: Submission(
            type: .reward,
            kidUid: "kid-preview",
            rewardName: "Tim Hortons Gift Card",
            rewardKind: .giftCard,
            giftCardConfig: GiftCardConfig(
                provider: .giftbit,
                brandCode: "TIMHORTONS",
                brandName: "Tim Hortons",
                displayValueMinor: 500,
                currencyCode: GiftCardCatalog.defaultCurrencyCode
            ),
            rewardCost: 120
        ),
        onApprove: { true }
    )
}
#endif
