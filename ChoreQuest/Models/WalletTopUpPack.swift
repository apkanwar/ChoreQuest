import Foundation

struct WalletTopUpPack: Identifiable, Hashable, Codable {
    let id: String
    let title: String
    let productDescription: String?
    let chargeAmountMinor: Int
    let bonusAmountMinor: Int
    let badge: String?
    let sortOrder: Int

    var creditAmountMinor: Int {
        chargeAmountMinor + bonusAmountMinor
    }

    var hasBonus: Bool {
        bonusAmountMinor > 0
    }

    func activityNote(currencyCode: String) -> String {
        guard hasBonus else {
            return "\(title) pack"
        }
        let bonusAmount = CurrencyFormatter.string(fromMinor: bonusAmountMinor, currencyCode: currencyCode)
        return "\(title) pack (+\(bonusAmount) bonus)"
    }

    static let basic = WalletTopUpPack(
        id: "basic",
        title: "Basic",
        productDescription: nil,
        chargeAmountMinor: 1_000,
        bonusAmountMinor: 0,
        badge: nil,
        sortOrder: 1
    )

    static let popular = WalletTopUpPack(
        id: "popular",
        title: "Popular",
        productDescription: nil,
        chargeAmountMinor: 2_000,
        bonusAmountMinor: 0,
        badge: "⭐",
        sortOrder: 3
    )

    static let bestValue = WalletTopUpPack(
        id: "best-value",
        title: "Best Value",
        productDescription: nil,
        chargeAmountMinor: 5_000,
        bonusAmountMinor: 0,
        badge: "💎",
        sortOrder: 2
    )

    static let purchaseOptions: [WalletTopUpPack] = [.basic, .popular, .bestValue]

    static func pack(forChargeAmountMinor amountMinor: Int) -> WalletTopUpPack? {
        purchaseOptions.first { $0.chargeAmountMinor == amountMinor }
    }

    static func sort(_ packs: [WalletTopUpPack]) -> [WalletTopUpPack] {
        packs.sorted {
            if $0.sortOrder != $1.sortOrder {
                return $0.sortOrder < $1.sortOrder
            }
            if $0.chargeAmountMinor != $1.chargeAmountMinor {
                return $0.chargeAmountMinor < $1.chargeAmountMinor
            }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }
}
