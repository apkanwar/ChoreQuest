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
    @State private var giftCardValueText: String = "5"
    @State private var isLoadingGiftCardCatalog = false
    @FocusState private var emojiFieldFocused: Bool
    @FocusState private var giftCardValueFieldFocused: Bool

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
            if let selectedGiftCardBrand, giftCardValueText.isEmpty {
                giftCardValueText = defaultGiftCardValueText(for: selectedGiftCardBrand)
            }
        }
        .onChange(of: cost) {
            cost = min(max(cost, 0), 500)
        }
        .onChange(of: giftCardValueText) { _, newValue in
            let sanitized = sanitizedIntegerText(newValue)
            if sanitized != newValue {
                giftCardValueText = sanitized
            }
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

                LabeledContent("Value") {
                    HStack(spacing: 8) {
                        TextField("0", text: $giftCardValueText)
                            .multilineTextAlignment(.trailing)
#if os(iOS)
                            .keyboardType(.numberPad)
#endif
                            .focused($giftCardValueFieldFocused)
                            .frame(width: 64)
                        Text(selectedGiftCardBrand.currencyCode)
                            .foregroundStyle(.secondary)
                    }
                }

                if let valueMinor = validatedGiftCardValueMinor(for: selectedGiftCardBrand) {
                    Text(
                        CurrencyFormatter.string(
                            fromMinor: valueMinor,
                            currencyCode: selectedGiftCardBrand.currencyCode
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Text(giftCardValueValidationMessage(for: selectedGiftCardBrand))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if let allowedValuesMinor = selectedGiftCardBrand.allowedValuesMinor,
                   !allowedValuesMinor.isEmpty {
                    Text("Available values: \(formattedAllowedValues(for: selectedGiftCardBrand))")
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

    var giftCardDollarRange: ClosedRange<Int> {
        guard let selectedGiftCardBrand else { return 1...500 }
        let minimum = max(1, selectedGiftCardBrand.minValueMinor / 100)
        let maximum = max(minimum, selectedGiftCardBrand.maxValueMinor / 100)
        return minimum...maximum
    }

    var parsedGiftCardValueDollars: Int {
        Int(giftCardValueText) ?? 0
    }

    var canSaveGiftCard: Bool {
        guard let selectedGiftCardBrand else { return false }
        return validatedGiftCardValueMinor(for: selectedGiftCardBrand) != nil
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
            selectedGiftCardBrandId = giftCardItems.first?.id ?? ""
        }
        if let selectedGiftCardBrand, giftCardValueText.isEmpty {
            giftCardValueText = defaultGiftCardValueText(for: selectedGiftCardBrand)
        }
    }
}

#if DEBUG
#Preview("Add Reward") {
    AddRewardSheet(viewModel: RewardsViewModel())
        .environmentObject(AppSessionViewModel.previewParentSession())
}
#endif
