import Foundation

enum GiftCardProvider: String, Codable, CaseIterable, Hashable, Identifiable {
    case manual
    case giftbit

    var id: String { rawValue }
}

enum RewardKind: String, Codable, CaseIterable, Identifiable {
    case standard
    case giftCard

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard:
            return "Standard"
        case .giftCard:
            return "Gift Card"
        }
    }
}

struct GiftCardConfig: Hashable, Codable {
    var provider: GiftCardProvider
    var brandCode: String?
    var brandImageURL: String?
    var brandName: String
    var displayValueMinor: Int
    var currencyCode: String

    init(
        provider: GiftCardProvider = .manual,
        brandCode: String? = nil,
        brandImageURL: String? = nil,
        brandName: String,
        displayValueMinor: Int,
        currencyCode: String = GiftCardCatalog.defaultCurrencyCode
    ) {
        self.provider = provider
        self.brandCode = brandCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.brandImageURL = brandImageURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.brandName = brandName
        self.displayValueMinor = displayValueMinor
        self.currencyCode = currencyCode
    }
}

struct Reward: Identifiable, Hashable, Codable {
    let id: UUID
    var name: String
    var cost: Int
    var details: String
    var icon: String
    var kind: RewardKind
    var giftCardConfig: GiftCardConfig?

    init(
        id: UUID = UUID(),
        name: String,
        cost: Int,
        details: String,
        icon: String = "🎁",
        kind: RewardKind = .standard,
        giftCardConfig: GiftCardConfig? = nil
    ) {
        self.id = id
        self.name = name
        self.cost = cost
        self.details = details
        self.icon = icon
        self.kind = kind
        self.giftCardConfig = kind == .giftCard ? giftCardConfig : nil
    }
}

extension Reward {
    var isGiftCard: Bool {
        kind == .giftCard && giftCardConfig != nil
    }

    var isProviderBackedGiftCard: Bool {
        giftCardConfig?.isProviderBacked == true
    }

    var giftCardBrandName: String? {
        giftCardConfig?.brandName
    }

    var giftCardBrandImageURL: String? {
        giftCardConfig?.brandImageURL
    }

    var formattedGiftCardValue: String? {
        guard let giftCardConfig else { return nil }
        return CurrencyFormatter.string(
            fromMinor: giftCardConfig.displayValueMinor,
            currencyCode: giftCardConfig.currencyCode
        )
    }

    var formattedGiftCardAmount: String? {
        guard let giftCardConfig else { return nil }
        return CurrencyFormatter.amountString(fromMinor: giftCardConfig.displayValueMinor)
    }

    var kindBadgeText: String {
        isGiftCard ? "Gift Card" : "Reward"
    }
}

extension GiftCardConfig {
    var isProviderBacked: Bool {
        provider == .giftbit && !(brandCode?.isEmpty ?? true)
    }

    var serviceFeeMinor: Int {
        GiftCardPricing.serviceFeeMinor(forFaceValueMinor: displayValueMinor)
    }

    var walletChargeMinor: Int {
        GiftCardPricing.walletChargeMinor(forFaceValueMinor: displayValueMinor)
    }
}

#if DEBUG
extension Reward {
    static let preview = Reward(
        name: "Movie Night",
        cost: 50,
        details: "Pick the family movie and snacks",
        icon: "🎬"
    )

    static let previewList: [Reward] = [
        .preview,
        Reward(
            name: "Extra Screen Time",
            cost: 40,
            details: "30 more minutes after dinner",
            icon: "🕹️"
        ),
        Reward(
            name: "Ice Cream Trip",
            cost: 75,
            details: "Weekend ice cream outing",
            icon: "🍦"
        ),
        Reward(
            name: "Tim Hortons Gift Card",
            cost: 120,
            details: "Grab a treat with your gift card balance.",
            icon: "☕",
            kind: .giftCard,
            giftCardConfig: GiftCardConfig(
                provider: .giftbit,
                brandCode: "timhortonsca",
                brandImageURL: nil,
                brandName: "Tim Hortons",
                displayValueMinor: 500,
                currencyCode: GiftCardCatalog.defaultCurrencyCode
            )
        )
    ]
}
#endif
