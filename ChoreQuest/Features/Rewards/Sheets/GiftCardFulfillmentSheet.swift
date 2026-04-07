import SwiftUI

struct GiftCardFulfillmentSheet: View {
    let submission: Submission
    let onApprove: (GiftCardFulfillment) async -> Bool

    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var draft = GiftCardFulfillment()
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                summarySection
                deliverySection
                noteSection
            }
            .navigationTitle("Deliver Gift Card")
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
                    .disabled(isSubmitting || !canApprove)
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

private extension GiftCardFulfillmentSheet {
    var canApprove: Bool {
        draft.sanitized.hasUsableDelivery
    }

    var summarySection: some View {
        Section("Reward") {
            LabeledContent("Name", value: submission.rewardName ?? submission.displayTitle)
            if let giftCardConfig = submission.giftCardConfig {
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

    var deliverySection: some View {
        Section {
            TextField("Claim URL", text: $draft.claimURL)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .autocorrectionDisabled()
            TextField("Gift card code", text: $draft.code)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("PIN (optional)", text: $draft.pin)
        } header: {
            Text("Delivery")
        } footer: {
            Text("Enter a claim URL, a gift card code, or both. At least one is required.")
        }
    }

    var noteSection: some View {
        Section("Note") {
            TextField("Optional note for the family", text: $draft.note, axis: .vertical)
                .lineLimit(2...4)
        }
    }

    func approve() async {
        await MainActor.run {
            isSubmitting = true
        }
        let payload = draft.sanitized
        let success = await onApprove(payload)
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
#Preview("Gift Card Fulfillment Sheet") {
    GiftCardFulfillmentSheet(
        submission: Submission(
            type: .reward,
            kidUid: "kid-preview",
            rewardName: "Tim Hortons",
            rewardKind: .giftCard,
            giftCardConfig: GiftCardConfig(
                brandName: "Tim Hortons",
                displayValueMinor: 500,
                currencyCode: GiftCardCatalog.defaultCurrencyCode
            ),
            rewardCost: 120
        ),
        onApprove: { _ in true }
    )
}
#endif
