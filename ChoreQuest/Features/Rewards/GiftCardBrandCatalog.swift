import Foundation
import SwiftUI

struct GiftCardCatalogItem: Identifiable, Hashable, Codable {
    let provider: GiftCardProvider
    let brandCode: String
    let displayName: String
    let brandImageURL: String?
    let fallbackIcon: String
    let countryCode: String
    let currencyCode: String
    let minValueMinor: Int
    let maxValueMinor: Int
    let allowedValuesMinor: [Int]?

    var id: String {
        "\(provider.rawValue)-\(brandCode.lowercased())"
    }

    var rewardName: String {
        "\(displayName) Gift Card"
    }

    var fallbackRewardIcon: String {
        fallbackIcon
    }

    func rewardDetails(valueMinor: Int) -> String {
        let formattedValue = CurrencyFormatter.string(fromMinor: valueMinor, currencyCode: currencyCode)
        return "Redeem for a \(formattedValue) \(displayName) gift card."
    }

    func clampedValueMinor(_ valueMinor: Int) -> Int {
        let boundedValue = min(max(valueMinor, minValueMinor), maxValueMinor)
        guard let allowedValuesMinor, !allowedValuesMinor.isEmpty else {
            return boundedValue
        }
        return allowedValuesMinor.min(by: { abs($0 - boundedValue) < abs($1 - boundedValue) }) ?? boundedValue
    }
}

enum GiftCardCatalog {
    static let defaultCurrencyCode = "CAD"
    static let defaultCountryCode = "CA"
    static let defaultProvider: GiftCardProvider = .giftbit
    static let supportedCurrencyCodes: Set<String> = ["CAD"]

    static let previewItems: [GiftCardCatalogItem] = [
        GiftCardCatalogItem(
            provider: defaultProvider,
            brandCode: "timhortonsca",
            displayName: "Tim Hortons",
            brandImageURL: "https://uploadedimages.giftbit.com/timhortonsca/timhortons-bb9fa975-6323-47d6-9318-99abd82452ca.png",
            fallbackIcon: "☕",
            countryCode: defaultCountryCode,
            currencyCode: defaultCurrencyCode,
            minValueMinor: 500,
            maxValueMinor: 10_000,
            allowedValuesMinor: nil
        ),
        GiftCardCatalogItem(
            provider: defaultProvider,
            brandCode: "starbucksca",
            displayName: "Starbucks",
            brandImageURL: "https://uploadedimages.giftbit.com/starbucksca/starbucksca-f9c8de4c-7978-4152-988d-8c6ffd4bf36c.png",
            fallbackIcon: "☕",
            countryCode: defaultCountryCode,
            currencyCode: defaultCurrencyCode,
            minValueMinor: 500,
            maxValueMinor: 10_000,
            allowedValuesMinor: nil
        ),
        GiftCardCatalogItem(
            provider: defaultProvider,
            brandCode: "pizzapizzaca",
            displayName: "Pizza Pizza",
            brandImageURL: "https://uploadedimages.giftbit.com/pizzapizzaca/pizzapizzaca-b3226ac5-13e0-46a5-8fe2-f5fd9721f378.png",
            fallbackIcon: "🍕",
            countryCode: defaultCountryCode,
            currencyCode: defaultCurrencyCode,
            minValueMinor: 500,
            maxValueMinor: 10_000,
            allowedValuesMinor: nil
        ),
        GiftCardCatalogItem(
            provider: defaultProvider,
            brandCode: "subwayca",
            displayName: "Subway®",
            brandImageURL: "https://uploadedimages.giftbit.com/subwayca/subwayca-5f932245-43de-4c92-9f53-b757aa336d28.png",
            fallbackIcon: "🥪",
            countryCode: defaultCountryCode,
            currencyCode: defaultCurrencyCode,
            minValueMinor: 500,
            maxValueMinor: 10_000,
            allowedValuesMinor: nil
        )
    ]

    static let items = previewItems

    static func supportedCurrencyCode(from currencyCode: String?) -> String? {
        guard let currencyCode else { return nil }
        let normalized = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return supportedCurrencyCodes.contains(normalized) ? normalized : nil
    }

    static func countryCode(for currencyCode: String?) -> String {
        _ = currencyCode
        return defaultCountryCode
    }

    static func fallbackItems(for currencyCode: String?) -> [GiftCardCatalogItem] {
        guard let supportedCurrency = supportedCurrencyCode(from: currencyCode) else {
            return []
        }
        return items.filter { supportedCurrencyCode(from: $0.currencyCode) == supportedCurrency }
    }

    static func fallbackItem(
        provider: GiftCardProvider = .manual,
        brandCode: String? = nil,
        brandImageURL: String? = nil,
        brandName: String,
        currencyCode: String
    ) -> GiftCardCatalogItem {
        if let existing = item(named: brandName, brandCode: brandCode) {
            return existing
        }
        return GiftCardCatalogItem(
            provider: provider,
            brandCode: brandCode?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? brandName.lowercased().replacingOccurrences(of: " ", with: "-"),
            displayName: brandName,
            brandImageURL: brandImageURL,
            fallbackIcon: fallbackIcon(for: brandName, brandCode: brandCode),
            countryCode: countryCode(for: currencyCode),
            currencyCode: currencyCode,
            minValueMinor: 100,
            maxValueMinor: 50_000,
            allowedValuesMinor: nil
        )
    }

    static func item(named brandName: String, brandCode: String? = nil) -> GiftCardCatalogItem? {
        if let brandCode {
            if let matchedByCode = items.first(where: { $0.brandCode.localizedCaseInsensitiveCompare(brandCode) == .orderedSame }) {
                return matchedByCode
            }
        }
        let normalizedBrandName = normalizedBrandLookupKey(brandName)
        return items.first {
            normalizedBrandLookupKey($0.displayName) == normalizedBrandName
        }
    }

    static func icon(for brandName: String, brandCode: String? = nil) -> String {
        item(named: brandName, brandCode: brandCode)?.fallbackIcon ?? fallbackIcon(for: brandName, brandCode: brandCode)
    }

    static func fallbackIcon(for brandName: String, brandCode: String? = nil) -> String {
        let normalizedBrand = brandCode?.lowercased() ?? brandName.lowercased()
        if normalizedBrand.contains("venueboutique") {
            return "🛍️"
        }
        if normalizedBrand.contains("rexall") {
            return "💊"
        }
        if normalizedBrand.contains("amzn") || normalizedBrand.contains("amazon") {
            return "📦"
        }
        if normalizedBrand.contains("wholefoods") || normalizedBrand.contains("whole foods") {
            return "🥑"
        }
        if normalizedBrand.contains("tim") {
            return "☕"
        }
        if normalizedBrand.contains("starbucks") {
            return "☕"
        }
        if normalizedBrand.contains("pizza") {
            return "🍕"
        }
        if normalizedBrand.contains("subway") {
            return "🥪"
        }
        if normalizedBrand.contains("mcdon") {
            return "🍔"
        }
        return "💳"
    }

    private static func normalizedBrandLookupKey(_ value: String) -> String {
        value.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

struct GiftCardBrandRow: View {
    let item: GiftCardCatalogItem

    var body: some View {
        HStack(spacing: 12) {
            if let imageURL = item.brandImageURL,
               let url = URL(string: imageURL) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFit()
                    default:
                        fallbackBrandImage
                    }
                }
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                fallbackBrandImage
            }

            Text(item.displayName)
                .foregroundStyle(.primary)
        }
    }

    private var fallbackBrandImage: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.14))
            Text(item.fallbackIcon)
        }
        .frame(width: 28, height: 28)
    }
}

struct GiftCardBrandSelector: View {
    let title: String
    let items: [GiftCardCatalogItem]
    @Binding var selectedBrandId: String
    let isLoading: Bool

    @State private var isPresented = false

    private var selectedItem: GiftCardCatalogItem? {
        items.first(where: { $0.id == selectedBrandId }) ?? items.first
    }

    var body: some View {
        Button {
            isPresented = true
        } label: {
            HStack(spacing: 12) {
                Text(title)
                    .foregroundStyle(.primary)

                Spacer(minLength: 12)

                if let selectedItem {
                    GiftCardBrandRow(item: selectedItem)
                } else {
                    Text("Select")
                        .foregroundStyle(.secondary)
                }

                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                }

                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(items.isEmpty)
        .sheet(isPresented: $isPresented) {
            NavigationStack {
                List(items) { item in
                    Button {
                        selectedBrandId = item.id
                        isPresented = false
                    } label: {
                        HStack(spacing: 12) {
                            GiftCardBrandRow(item: item)

                            Spacer()

                            if item.id == selectedBrandId {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") {
                            isPresented = false
                        }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
