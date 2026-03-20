import Foundation

enum GiftCardVaultStatus: String, Codable, CaseIterable, Identifiable {
    case available
    case consumed
    case voided

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .available:
            return "Available"
        case .consumed:
            return "Used"
        case .voided:
            return "Voided"
        }
    }
}

struct GiftCardVaultItem: Identifiable, Hashable, Codable {
    let id: UUID
    var kidId: String
    var familyId: String
    var rewardId: UUID?
    var submissionId: UUID
    var rewardName: String
    var brandName: String
    var provider: GiftCardProvider
    var brandCode: String?
    var brandImageURL: String?
    var status: GiftCardVaultStatus
    var maskedCode: String?
    var claimURL: String?
    var code: String?
    var pin: String?
    var currencyCode: String
    var valueMinor: Int
    var serviceFeeMinor: Int
    var walletChargeMinor: Int
    var note: String?
    var deliveredAt: Date
    var deliveredByUid: String?
    var providerCampaignId: String?
    var providerGiftId: String?
    var providerRequestId: String?
    var providerMetadata: [String: String]?

    init(
        id: UUID = UUID(),
        kidId: String,
        familyId: String,
        rewardId: UUID? = nil,
        submissionId: UUID,
        rewardName: String,
        brandName: String,
        provider: GiftCardProvider = .manual,
        brandCode: String? = nil,
        brandImageURL: String? = nil,
        status: GiftCardVaultStatus = .available,
        maskedCode: String? = nil,
        claimURL: String? = nil,
        code: String? = nil,
        pin: String? = nil,
        currencyCode: String = GiftCardCatalog.defaultCurrencyCode,
        valueMinor: Int,
        serviceFeeMinor: Int = 0,
        walletChargeMinor: Int? = nil,
        note: String? = nil,
        deliveredAt: Date = Date(),
        deliveredByUid: String? = nil,
        providerCampaignId: String? = nil,
        providerGiftId: String? = nil,
        providerRequestId: String? = nil,
        providerMetadata: [String: String]? = nil
    ) {
        self.id = id
        self.kidId = kidId
        self.familyId = familyId
        self.rewardId = rewardId
        self.submissionId = submissionId
        self.rewardName = rewardName
        self.brandName = brandName
        self.provider = provider
        self.brandCode = brandCode
        self.brandImageURL = brandImageURL
        self.status = status
        self.maskedCode = maskedCode
        self.claimURL = claimURL
        self.code = code
        self.pin = pin
        self.currencyCode = currencyCode
        self.valueMinor = valueMinor
        self.serviceFeeMinor = max(0, serviceFeeMinor)
        self.walletChargeMinor = walletChargeMinor ?? (valueMinor + max(0, serviceFeeMinor))
        self.note = note
        self.deliveredAt = deliveredAt
        self.deliveredByUid = deliveredByUid
        self.providerCampaignId = providerCampaignId
        self.providerGiftId = providerGiftId
        self.providerRequestId = providerRequestId
        self.providerMetadata = providerMetadata
    }
}

extension GiftCardVaultItem {
    var formattedValue: String {
        CurrencyFormatter.amountString(fromMinor: valueMinor)
    }

    var claimLink: URL? {
        guard let claimURL, !claimURL.isEmpty else { return nil }
        return URL(string: claimURL)
    }

    var formattedWalletCharge: String {
        CurrencyFormatter.string(fromMinor: walletChargeMinor, currencyCode: currencyCode)
    }

    var brandIcon: String {
        GiftCardCatalog.icon(for: brandName, brandCode: brandCode)
    }
}
