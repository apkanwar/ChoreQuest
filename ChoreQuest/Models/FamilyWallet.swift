import Foundation

enum WalletLedgerType: String, Codable, CaseIterable, Identifiable {
    case topUp
    case adjustment
    case giftCardDebit

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .topUp:
            return "Top Up"
        case .adjustment:
            return "Adjustment"
        case .giftCardDebit:
            return "Gift Card"
        }
    }
}

struct FamilyWallet: Hashable, Codable {
    var currencyCode: String
    var availableMinor: Int
    var updatedAt: Date?

    init(
        currencyCode: String = GiftCardCatalog.defaultCurrencyCode,
        availableMinor: Int = 0,
        updatedAt: Date? = nil
    ) {
        self.currencyCode = currencyCode
        self.availableMinor = availableMinor
        self.updatedAt = updatedAt
    }

    static let empty = FamilyWallet()
}

struct WalletLedgerEntry: Identifiable, Hashable, Codable {
    let id: UUID
    var type: WalletLedgerType
    var amountMinor: Int
    var balanceAfterMinor: Int
    var currencyCode: String
    var note: String?
    var provider: GiftCardProvider?
    var brandName: String?
    var faceValueMinor: Int?
    var serviceFeeMinor: Int?
    var walletChargeMinor: Int?
    var providerCampaignId: String?
    var providerRequestId: String?
    var topUpId: String?
    var stripePaymentIntentId: String?
    var submissionId: UUID?
    var rewardId: UUID?
    var kidId: String?
    var rewardName: String?
    var createdAt: Date
    var createdByUid: String?

    init(
        id: UUID = UUID(),
        type: WalletLedgerType,
        amountMinor: Int,
        balanceAfterMinor: Int,
        currencyCode: String,
        note: String? = nil,
        provider: GiftCardProvider? = nil,
        brandName: String? = nil,
        faceValueMinor: Int? = nil,
        serviceFeeMinor: Int? = nil,
        walletChargeMinor: Int? = nil,
        providerCampaignId: String? = nil,
        providerRequestId: String? = nil,
        topUpId: String? = nil,
        stripePaymentIntentId: String? = nil,
        submissionId: UUID? = nil,
        rewardId: UUID? = nil,
        kidId: String? = nil,
        rewardName: String? = nil,
        createdAt: Date = Date(),
        createdByUid: String? = nil
    ) {
        self.id = id
        self.type = type
        self.amountMinor = amountMinor
        self.balanceAfterMinor = balanceAfterMinor
        self.currencyCode = currencyCode
        self.note = note
        self.provider = provider
        self.brandName = brandName
        self.faceValueMinor = faceValueMinor
        self.serviceFeeMinor = serviceFeeMinor
        self.walletChargeMinor = walletChargeMinor
        self.providerCampaignId = providerCampaignId
        self.providerRequestId = providerRequestId
        self.topUpId = topUpId
        self.stripePaymentIntentId = stripePaymentIntentId
        self.submissionId = submissionId
        self.rewardId = rewardId
        self.kidId = kidId
        self.rewardName = rewardName
        self.createdAt = createdAt
        self.createdByUid = createdByUid
    }
}

struct FamilyWalletSnapshot: Hashable, Codable {
    var wallet: FamilyWallet
    var ledger: [WalletLedgerEntry]

    init(wallet: FamilyWallet = .empty, ledger: [WalletLedgerEntry] = []) {
        self.wallet = wallet
        self.ledger = ledger
    }
}

extension FamilyWallet {
    var formattedAvailable: String {
        CurrencyFormatter.string(fromMinor: availableMinor, currencyCode: currencyCode)
    }
}

extension WalletLedgerEntry {
    var formattedAmount: String {
        CurrencyFormatter.string(fromMinor: amountMinor, currencyCode: currencyCode)
    }

    var formattedBalanceAfter: String {
        CurrencyFormatter.string(fromMinor: balanceAfterMinor, currencyCode: currencyCode)
    }
}
