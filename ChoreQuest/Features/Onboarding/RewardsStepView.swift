import SwiftUI

struct ParentOnboardingRewardsStepView: View {
    let giftCardItems: [GiftCardCatalogItem]
    let isLoading: Bool
    let loadErrorMessage: String?
    let selectedGiftCardItemIds: Set<String>
    let isFinished: Bool
    let isSubmitting: Bool
    let onToggleGiftCard: (GiftCardCatalogItem) -> Void
    let onSubmit: () -> Void
    let starterValueMinor: (GiftCardCatalogItem) -> Int?
    let starterRewardCost: (Int) -> Int

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ParentOnboardingStepIntro(
                        title: "Choose Rewards",
                        message: "Select the gift card brands you want ready for your family. You can always come back to edit or add more later."
                    )

                    if isLoading {
                        ProgressView("Loading gift card brands…")
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 24)
                    } else if giftCardItems.isEmpty {
                        ParentOnboardingEmptyStateCard(
                            title: "No gift card brands available",
                            message: loadErrorMessage ?? "Add gift card catalog entries in Firestore and they will show up here."
                        )
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(giftCardItems, id: \.id) { item in
                                selectableGiftCardRow(item)
                            }
                        }
                    }

                }
                .padding(AppSpacing.screenPadding)
            }

            ParentOnboardingFooterButton(
                title: isFinished ? "Continue" : "Add Selected",
                disabled: !isFinished && selectedGiftCardItemIds.isEmpty,
                isLoading: isSubmitting,
                action: onSubmit
            )
        }
    }
}

private extension ParentOnboardingRewardsStepView {
    func selectableGiftCardRow(_ item: GiftCardCatalogItem) -> some View {
        let defaultValueMinor = starterValueMinor(item)
        let isSelectable = defaultValueMinor != nil
        let isSelected = selectedGiftCardItemIds.contains(item.id)
        return Button {
            guard isSelectable else { return }
            onToggleGiftCard(item)
        } label: {
            HStack(spacing: 14) {
                giftCardBrandImage(for: item)

                VStack(alignment: .leading, spacing: 6) {
                    Text(item.displayName)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    if let defaultValueMinor {
                        Text(
                            "\(CurrencyFormatter.string(fromMinor: defaultValueMinor, currencyCode: item.currencyCode)) • \(starterRewardCost(defaultValueMinor)) stars"
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    } else {
                        Text("No configured value available")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                }

                Spacer()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(
                        isSelectable
                        ? (isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
                        : Color.secondary.opacity(0.25)
                    )
            }
            .opacity(isSelectable ? 1 : 0.65)
            .appCardStyle()
        }
        .buttonStyle(.plain)
        .disabled(!isSelectable)
    }

    @ViewBuilder
    func giftCardBrandImage(for item: GiftCardCatalogItem) -> some View {
        if let imageURL = item.brandImageURL,
           let url = URL(string: imageURL) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                default:
                    fallbackGiftCardBrandImage(for: item)
                }
            }
            .frame(width: 32, height: 32)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            fallbackGiftCardBrandImage(for: item)
        }
    }

    func fallbackGiftCardBrandImage(for item: GiftCardCatalogItem) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.14))
            Text(item.fallbackIcon)
        }
        .frame(width: 32, height: 32)
    }
}
