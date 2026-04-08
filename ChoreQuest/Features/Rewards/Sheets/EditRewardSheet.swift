import SwiftUI

struct EditRewardSheet: View {
    @ObservedObject var viewModel: RewardsViewModel
    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var draft: Reward
    @State private var loadedGiftCardItems: [GiftCardCatalogItem] = []
    @State private var selectedGiftCardBrandId: String
    @State private var selectedGiftCardValueMinor: Int?
    @State private var isLoadingGiftCardCatalog = false
    @FocusState private var emojiFieldFocused: Bool

    private let icons = ["🎁", "🎮", "🍦", "🎟️", "📺", "📚", "🎧", "🍿"]

    init(reward: Reward, viewModel: RewardsViewModel) {
        _draft = State(initialValue: reward)
        let normalizedBrandCode = reward.giftCardConfig?.brandCode?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        _selectedGiftCardBrandId = State(
            initialValue: normalizedBrandCode.map { "\(reward.giftCardConfig?.provider.rawValue ?? GiftCardProvider.manual.rawValue)-\($0)" } ?? ""
        )
        _selectedGiftCardValueMinor = State(initialValue: reward.giftCardConfig?.displayValueMinor)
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
            if let selectedGiftCardItem {
                selectedGiftCardValueMinor = resolvedGiftCardValueSelection(
                    for: selectedGiftCardItem,
                    currentValueMinor: selectedGiftCardValueMinor
                )
            }
        }
        .onChange(of: draft.cost) {
            draft.cost = min(max(draft.cost, 0), 500)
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

                let valueOptions = giftCardValueOptions(for: selectedGiftCardItem)
                if valueOptions.isEmpty {
                    Text(giftCardValueValidationMessage(for: selectedGiftCardItem))
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    GiftCardValueTilePicker(
                        title: "Value",
                        valuesMinor: valueOptions,
                        currencyCode: selectedGiftCardItem.currencyCode,
                        selectedValueMinor: $selectedGiftCardValueMinor
                    )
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
                if let errorMessage = session.giftCardCatalogLoadErrorMessage,
                   loadedGiftCardItems.isEmpty {
                    Text(errorMessage)
                        .foregroundStyle(.orange)
                }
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
            Button(action: dismiss.callAsFunction) {
                ToolbarDismissXmark()
            }
            .accessibilityLabel("Cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
            Button {
                viewModel.update(updatedDraft)
                dismiss()
            } label: {
                ToolbarConfirmationCheckmark()
            }
            .disabled(updatedDraft.kind == .standard ? updatedDraft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : !canSaveGiftCard)
            .tint(Color.blue)
            .buttonStyle(.glassProminent)
            .accessibilityLabel("Save")
        }
    }

    var giftCardItems: [GiftCardCatalogItem] {
        var items = loadedGiftCardItems
        if let fallbackSelectedGiftCardItem,
           !items.contains(where: { $0.id == fallbackSelectedGiftCardItem.id }) {
            items.insert(fallbackSelectedGiftCardItem, at: 0)
        }
        return items
    }

    var fallbackSelectedGiftCardItem: GiftCardCatalogItem? {
        guard let config = draft.giftCardConfig else { return nil }
        guard !config.brandName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let trimmedBrandCode = config.brandCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBrandCode = (trimmedBrandCode?.isEmpty == false ? trimmedBrandCode : nil)
            ?? config.brandName.lowercased().replacingOccurrences(of: " ", with: "-")
        let resolvedValueMinor = max(1, config.displayValueMinor)
        return GiftCardCatalogItem(
            provider: config.provider,
            brandCode: normalizedBrandCode,
            displayName: config.brandName,
            brandImageURL: config.brandImageURL,
            fallbackIcon: GiftCardCatalog.fallbackIcon(for: config.brandName, brandCode: config.brandCode),
            countryCode: GiftCardCatalog.countryCode(for: config.currencyCode),
            currencyCode: config.currencyCode,
            minValueMinor: resolvedValueMinor,
            maxValueMinor: resolvedValueMinor,
            allowedValuesMinor: [resolvedValueMinor]
        )
    }

    var selectedGiftCardItem: GiftCardCatalogItem? {
        if let selected = giftCardItems.first(where: { $0.id == selectedGiftCardBrandId }) {
            return selected
        }
        return fallbackSelectedGiftCardItem ?? giftCardItems.first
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

    func giftCardValueOptions(for item: GiftCardCatalogItem) -> [Int] {
        let configuredOptions = item.allowedValuesMinor ?? []
        return configuredOptions
            .filter { $0 >= item.minValueMinor && $0 <= item.maxValueMinor }
            .sorted()
    }

    func defaultGiftCardValueMinor(for item: GiftCardCatalogItem) -> Int? {
        giftCardValueOptions(for: item).first
    }

    func resolvedGiftCardValueSelection(for item: GiftCardCatalogItem, currentValueMinor: Int?) -> Int? {
        let options = giftCardValueOptions(for: item)
        guard !options.isEmpty else { return nil }
        if let currentValueMinor, options.contains(currentValueMinor) {
            return currentValueMinor
        }
        return options.first
    }

    func validatedGiftCardValueMinor(for item: GiftCardCatalogItem) -> Int? {
        guard let valueMinor = selectedGiftCardValueMinor else { return nil }
        let valueOptions = giftCardValueOptions(for: item)
        guard valueMinor >= item.minValueMinor, valueMinor <= item.maxValueMinor else {
            return nil
        }
        return valueOptions.contains(valueMinor) ? valueMinor : nil
    }

    func giftCardValueValidationMessage(for item: GiftCardCatalogItem) -> String {
        if giftCardValueOptions(for: item).isEmpty {
            return "No configured gift card amounts are available for this brand."
        }
        return "Choose one of the available values."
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
        if let selectedGiftCardItem {
            selectedGiftCardValueMinor = resolvedGiftCardValueSelection(
                for: selectedGiftCardItem,
                currentValueMinor: selectedGiftCardValueMinor
            )
        }
    }
}

#if DEBUG
#Preview("Edit Reward") {
    EditRewardSheet(reward: .preview, viewModel: RewardsViewModel())
        .environmentObject(AppSessionViewModel.previewParentSession())
}
#endif
