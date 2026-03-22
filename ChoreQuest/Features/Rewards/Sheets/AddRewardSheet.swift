import SwiftUI
#if os(macOS)
import AppKit
#endif

struct AddRewardSheet: View {
    @ObservedObject var viewModel: RewardsViewModel
    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.dismiss) private var dismiss

    let kind: RewardKind

    @State private var name: String = ""
    @State private var cost: Int = 50
    @State private var details: String = ""
    @State private var icon: String = "🎁"
    @State private var loadedGiftCardItems: [GiftCardCatalogItem] = []
    @State private var selectedGiftCardBrandId: String = GiftCardCatalog.previewItems.first?.id ?? ""
    @State private var selectedGiftCardValueMinor: Int? = GiftCardCatalog.defaultRewardAmountsMinor.first
    @State private var isLoadingGiftCardCatalog = false
    @FocusState private var emojiFieldFocused: Bool

    private let icons = ["🎁", "🎮", "🍦", "🎟️", "📺", "📚", "🎧", "🍿"]

    init(viewModel: RewardsViewModel, initialKind: RewardKind = .standard) {
        self.viewModel = viewModel
        self.kind = initialKind
    }

    var body: some View {
        NavigationStack {
            Form {
                if kind == .giftCard {
                    giftCardSection
                } else {
                    detailsSection
                }
                costSection
            }
            .navigationTitle(kind == .giftCard ? "Add Gift Card" : "Add Reward")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
        }
        .onChange(of: selectedGiftCardBrandId) {
            if let selectedGiftCardBrand {
                selectedGiftCardValueMinor = resolvedGiftCardValueSelection(
                    for: selectedGiftCardBrand,
                    currentValueMinor: selectedGiftCardValueMinor
                )
            }
        }
        .onChange(of: cost) {
            cost = min(max(cost, 0), 500)
        }
        .task(id: kind) {
            guard kind == .giftCard else { return }
            await loadGiftCardCatalog()
        }
    }
}

private extension AddRewardSheet {
    var detailsSection: some View {
        Section("Details") {
            TextField("Reward name", text: $name)
            TextField("Describe the reward", text: $details, axis: .vertical)
                .lineLimit(2...5)
            iconPicker
        }
    }

    var giftCardSection: some View {
        Section {
            if let selectedGiftCardBrand {
                GiftCardBrandSelector(
                    title: "Brand",
                    items: giftCardItems,
                    selectedBrandId: $selectedGiftCardBrandId,
                    isLoading: isLoadingGiftCardCatalog
                )

                let valueOptions = giftCardValueOptions(for: selectedGiftCardBrand)
                if valueOptions.isEmpty {
                    Text(giftCardValueValidationMessage(for: selectedGiftCardBrand))
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    GiftCardValueTilePicker(
                        title: "Value",
                        valuesMinor: valueOptions,
                        currencyCode: selectedGiftCardBrand.currencyCode,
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
            }
        }
    }

    var costSection: some View {
        Section("Cost") {
            LabeledContent("Cost") {
                HStack(spacing: 8) {
                    TextField("0", value: $cost, format: .number)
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

    var iconPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Icon")
                Spacer()
                TextField("Emoji", text: Binding(
                    get: { icon },
                    set: { newValue in
                        if let first = newValue.first { icon = String(first) } else { icon = "" }
                    }
                ))
                .focused($emojiFieldFocused)
                .disableAutocorrection(true)
                .keyboardType(.default)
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
                        #if os(macOS)
                        NSApp.orderFrontCharacterPalette(nil)
                        #endif
                    } label: {
                        Image(systemName: "face.smiling")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Choose any emoji")
                    ForEach(icons, id: \.self) { emoji in
                        Button(emoji) { icon = emoji }
                            .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Save", action: save)
                .disabled(kind == .standard ? trimmedName.isEmpty : !canSaveGiftCard)
        }
    }

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedDetails: String {
        details.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var giftCardItems: [GiftCardCatalogItem] {
        loadedGiftCardItems.isEmpty ? fallbackGiftCardItems : loadedGiftCardItems
    }

    var fallbackGiftCardItems: [GiftCardCatalogItem] {
        guard let walletCurrencyCode = GiftCardCatalog.supportedCurrencyCode(from: session.familyWallet.currencyCode) else {
            return []
        }
        return GiftCardCatalog.fallbackItems(for: walletCurrencyCode)
    }

    var selectedGiftCardBrand: GiftCardCatalogItem? {
        if let selected = giftCardItems.first(where: { $0.id == selectedGiftCardBrandId }) {
            return selected
        }
        return giftCardItems.first
    }

    var canSaveGiftCard: Bool {
        guard let selectedGiftCardBrand else { return false }
        return validatedGiftCardValueMinor(for: selectedGiftCardBrand) != nil
    }

    func giftCardValueOptions(for item: GiftCardCatalogItem) -> [Int] {
        let configuredOptions = (item.allowedValuesMinor?.isEmpty == false ? item.allowedValuesMinor : GiftCardCatalog.defaultRewardAmountsMinor) ?? GiftCardCatalog.defaultRewardAmountsMinor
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

    func save() {
        if kind == .standard {
            guard !trimmedName.isEmpty else { return }
        }

        let reward: Reward
        if kind == .giftCard {
            guard let selectedGiftCardBrand,
                  let valueMinor = validatedGiftCardValueMinor(for: selectedGiftCardBrand) else { return }
            reward = Reward(
                name: selectedGiftCardBrand.rewardName,
                cost: cost,
                details: selectedGiftCardBrand.rewardDetails(valueMinor: valueMinor),
                icon: selectedGiftCardBrand.fallbackRewardIcon,
                kind: .giftCard,
                giftCardConfig: GiftCardConfig(
                    provider: selectedGiftCardBrand.provider,
                    brandCode: selectedGiftCardBrand.brandCode,
                    brandImageURL: selectedGiftCardBrand.brandImageURL,
                    brandName: selectedGiftCardBrand.displayName,
                    displayValueMinor: valueMinor,
                    currencyCode: selectedGiftCardBrand.currencyCode
                )
            )
        } else {
            reward = Reward(
                name: trimmedName,
                cost: cost,
                details: trimmedDetails,
                icon: icon,
                kind: .standard,
                giftCardConfig: nil
            )
        }

        viewModel.add(reward)
        dismiss()
    }

    @MainActor
    func loadGiftCardCatalog() async {
        guard !isLoadingGiftCardCatalog else { return }
        isLoadingGiftCardCatalog = true
        defer { isLoadingGiftCardCatalog = false }

        let fetchedItems = await session.fetchGiftCardCatalog(forceRefresh: true)
        loadedGiftCardItems = fetchedItems
        if !giftCardItems.contains(where: { $0.id == selectedGiftCardBrandId }) {
            selectedGiftCardBrandId = giftCardItems.first?.id ?? ""
        }
        if let selectedGiftCardBrand {
            selectedGiftCardValueMinor = resolvedGiftCardValueSelection(
                for: selectedGiftCardBrand,
                currentValueMinor: selectedGiftCardValueMinor
            )
        }
    }
}

#if DEBUG
#Preview("Add Reward") {
    AddRewardSheet(viewModel: RewardsViewModel())
        .environmentObject(AppSessionViewModel.previewParentSession())
}
#endif
