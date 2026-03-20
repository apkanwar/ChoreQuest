import SwiftUI

struct EditRewardSheet: View {
    @ObservedObject var viewModel: RewardsViewModel
    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var draft: Reward
    @State private var loadedGiftCardItems: [GiftCardCatalogItem] = []
    @State private var selectedGiftCardBrandId: String
    @State private var giftCardValueText: String
    @State private var isLoadingGiftCardCatalog = false
    @FocusState private var emojiFieldFocused: Bool
    @FocusState private var giftCardValueFieldFocused: Bool

    private let icons = ["🎁", "🎮", "🍦", "🎟️", "📺", "📚", "🎧", "🍿"]

    init(reward: Reward, viewModel: RewardsViewModel) {
        _draft = State(initialValue: reward)
        _selectedGiftCardBrandId = State(
            initialValue: GiftCardCatalog.item(
                named: reward.giftCardConfig?.brandName ?? "",
                brandCode: reward.giftCardConfig?.brandCode
            )?.id ?? reward.giftCardConfig?.brandCode ?? reward.giftCardConfig?.brandName.lowercased().replacingOccurrences(of: " ", with: "-") ?? ""
        )
        _giftCardValueText = State(initialValue: String(max(1, (reward.giftCardConfig?.displayValueMinor ?? 500) / 100)))
        self.viewModel = viewModel
    }

    var body: some View {
        NavigationStack {
            Form {
                if draft.kind == .giftCard {
                    giftCardSection
                } else {
                    detailsSection
                }
                costSection
                deleteSection
            }
            .navigationTitle("Edit Reward")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
        }
        .onChange(of: selectedGiftCardBrandId) {
            if let selectedGiftCardItem, giftCardValueText.isEmpty {
                giftCardValueText = defaultGiftCardValueText(for: selectedGiftCardItem)
            }
        }
        .onChange(of: draft.cost) {
            draft.cost = min(max(draft.cost, 0), 500)
        }
        .onChange(of: giftCardValueText) { _, newValue in
            let sanitized = sanitizedIntegerText(newValue)
            if sanitized != newValue {
                giftCardValueText = sanitized
            }
        }
        .task(id: draft.kind) {
            guard draft.kind == .giftCard else { return }
            await loadGiftCardCatalog()
        }
    }
}

private extension EditRewardSheet {
    var detailsSection: some View {
        Section("Details") {
            TextField("Reward name", text: $draft.name)
            TextField("Describe the reward", text: $draft.details, axis: .vertical)
                .lineLimit(2...5)
            iconPicker
        }
    }

    var giftCardSection: some View {
        Section {
            if let selectedGiftCardItem {
                GiftCardBrandSelector(
                    title: "Brand",
                    items: giftCardItems,
                    selectedBrandId: $selectedGiftCardBrandId,
                    isLoading: isLoadingGiftCardCatalog
                )

                LabeledContent("Value") {
                    HStack(spacing: 8) {
                        TextField("0", text: $giftCardValueText)
                            .multilineTextAlignment(.trailing)
#if os(iOS)
                            .keyboardType(.numberPad)
#endif
                            .focused($giftCardValueFieldFocused)
                            .frame(width: 64)
                        Text(selectedGiftCardItem.currencyCode)
                            .foregroundStyle(.secondary)
                    }
                }

                if let valueMinor = validatedGiftCardValueMinor(for: selectedGiftCardItem) {
                    Text(
                        CurrencyFormatter.string(
                            fromMinor: valueMinor,
                            currencyCode: selectedGiftCardItem.currencyCode
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Text(giftCardValueValidationMessage(for: selectedGiftCardItem))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if let allowedValuesMinor = selectedGiftCardItem.allowedValuesMinor,
                   !allowedValuesMinor.isEmpty {
                    Text("Available values: \(formattedAllowedValues(for: selectedGiftCardItem))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("No enabled gift card brands are available yet.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Gift Card")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Gift cards use the family wallet balance.")
                Text("A \(GiftCardPricing.serviceFeeDescriptionText) service fee is applied to all gift card rewards.")
            }
        }
    }

    var costSection: some View {
        Section("Cost") {
            LabeledContent("Cost") {
                HStack(spacing: 8) {
                    TextField("0", value: $draft.cost, format: .number)
                        .multilineTextAlignment(.trailing)
#if os(iOS)
                        .keyboardType(.numberPad)
#endif
                        .frame(width: 64)
                    Text("stars")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    var deleteSection: some View {
        Section {
            Button(role: .destructive) {
                viewModel.remove(draft)
                dismiss()
            } label: {
                Label("Delete Reward", systemImage: "trash")
            }
        }
    }

    var iconPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Icon")
                Spacer()
                TextField("Emoji", text: $draft.icon)
                    .focused($emojiFieldFocused)
                    .disableAutocorrection(true)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .multilineTextAlignment(.trailing)
                    .frame(width: 60)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Button {
                        emojiFieldFocused = true
                    } label: {
                        Image(systemName: "face.smiling")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Choose any emoji")
                    ForEach(icons, id: \.self) { emoji in
                        Button(emoji) { draft.icon = emoji }
                            .buttonStyle(.bordered)
                    }
                }
            }
        }
        .onChange(of: draft.icon) {
            if let first = draft.icon.first { draft.icon = String(first) } else { draft.icon = "" }
        }
    }

    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
                viewModel.update(updatedDraft)
                dismiss()
            }
            .disabled(updatedDraft.kind == .standard ? updatedDraft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : !canSaveGiftCard)
        }
    }

    var giftCardItems: [GiftCardCatalogItem] {
        var items = loadedGiftCardItems.isEmpty ? fallbackGiftCardItems : loadedGiftCardItems
        if let fallbackSelectedGiftCardItem,
           !items.contains(where: { $0.id == fallbackSelectedGiftCardItem.id }) {
            items.insert(fallbackSelectedGiftCardItem, at: 0)
        }
        return items
    }

    var fallbackGiftCardItems: [GiftCardCatalogItem] {
        guard let walletCurrencyCode = GiftCardCatalog.supportedCurrencyCode(from: session.familyWallet.currencyCode) else {
            return []
        }
        return GiftCardCatalog.fallbackItems(for: walletCurrencyCode)
    }

    var fallbackSelectedGiftCardItem: GiftCardCatalogItem? {
        guard let config = draft.giftCardConfig else { return nil }
        guard !config.brandName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return GiftCardCatalog.fallbackItem(
            provider: config.provider,
            brandCode: config.brandCode,
            brandImageURL: config.brandImageURL,
            brandName: config.brandName,
            currencyCode: config.currencyCode
        )
    }

    var selectedGiftCardItem: GiftCardCatalogItem? {
        if let selected = giftCardItems.first(where: { $0.id == selectedGiftCardBrandId }) {
            return selected
        }
        return fallbackSelectedGiftCardItem ?? giftCardItems.first
    }

    var giftCardDollarRange: ClosedRange<Int> {
        guard let selectedGiftCardItem else { return 1...500 }
        let minimum = max(1, selectedGiftCardItem.minValueMinor / 100)
        let maximum = max(minimum, selectedGiftCardItem.maxValueMinor / 100)
        return minimum...maximum
    }

    var parsedGiftCardValueDollars: Int {
        Int(giftCardValueText) ?? 0
    }

    var canSaveGiftCard: Bool {
        guard let selectedGiftCardItem else { return false }
        return validatedGiftCardValueMinor(for: selectedGiftCardItem) != nil
    }

    var updatedDraft: Reward {
        var updated = draft
        if draft.kind == .giftCard, let selectedGiftCardItem {
            let valueMinor = validatedGiftCardValueMinor(for: selectedGiftCardItem) ?? (draft.giftCardConfig?.displayValueMinor ?? selectedGiftCardItem.minValueMinor)
            updated.name = selectedGiftCardItem.rewardName
            updated.details = selectedGiftCardItem.rewardDetails(valueMinor: valueMinor)
            updated.icon = selectedGiftCardItem.fallbackRewardIcon
            updated.giftCardConfig = GiftCardConfig(
                provider: selectedGiftCardItem.provider,
                brandCode: selectedGiftCardItem.brandCode,
                brandImageURL: selectedGiftCardItem.brandImageURL,
                brandName: selectedGiftCardItem.displayName,
                displayValueMinor: valueMinor,
                currencyCode: selectedGiftCardItem.currencyCode
            )
        } else {
            updated.giftCardConfig = nil
        }
        return updated
    }

    func defaultGiftCardValueText(for item: GiftCardCatalogItem) -> String {
        String(max(1, item.minValueMinor / 100))
    }

    func validatedGiftCardValueMinor(for item: GiftCardCatalogItem) -> Int? {
        guard parsedGiftCardValueDollars > 0 else { return nil }
        let valueMinor = parsedGiftCardValueDollars * 100
        guard valueMinor >= item.minValueMinor, valueMinor <= item.maxValueMinor else {
            return nil
        }
        if let allowedValuesMinor = item.allowedValuesMinor,
           !allowedValuesMinor.isEmpty,
           !allowedValuesMinor.contains(valueMinor) {
            return nil
        }
        return valueMinor
    }

    func giftCardValueValidationMessage(for item: GiftCardCatalogItem) -> String {
        if let allowedValuesMinor = item.allowedValuesMinor,
           !allowedValuesMinor.isEmpty {
            return "Choose one of the available values."
        }
        let minimum = CurrencyFormatter.string(fromMinor: item.minValueMinor, currencyCode: item.currencyCode)
        let maximum = CurrencyFormatter.string(fromMinor: item.maxValueMinor, currencyCode: item.currencyCode)
        return "Enter a value between \(minimum) and \(maximum)."
    }

    func sanitizedIntegerText(_ value: String) -> String {
        String(value.filter(\.isNumber).prefix(4))
    }

    func formattedAllowedValues(for item: GiftCardCatalogItem) -> String {
        (item.allowedValuesMinor ?? [])
            .sorted()
            .map { CurrencyFormatter.string(fromMinor: $0, currencyCode: item.currencyCode) }
            .joined(separator: ", ")
    }

    @MainActor
    func loadGiftCardCatalog() async {
        guard !isLoadingGiftCardCatalog else { return }
        isLoadingGiftCardCatalog = true
        defer { isLoadingGiftCardCatalog = false }

        let fetchedItems = await session.fetchGiftCardCatalog()
        loadedGiftCardItems = fetchedItems
        if !giftCardItems.contains(where: { $0.id == selectedGiftCardBrandId }) {
            selectedGiftCardBrandId = fallbackSelectedGiftCardItem?.id ?? giftCardItems.first?.id ?? ""
        }
        if let selectedGiftCardItem, giftCardValueText.isEmpty {
            giftCardValueText = defaultGiftCardValueText(for: selectedGiftCardItem)
        }
    }
}

#if DEBUG
#Preview("Edit Reward") {
    EditRewardSheet(reward: .preview, viewModel: RewardsViewModel())
        .environmentObject(AppSessionViewModel.previewParentSession())
}
#endif
