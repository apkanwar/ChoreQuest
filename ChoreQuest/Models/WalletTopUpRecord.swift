import Foundation

enum WalletTopUpStatus: String, Codable, CaseIterable, Identifiable {
    case pending
    case succeeded
    case failed
    case canceled

    var id: String { rawValue }

    var isTerminal: Bool {
        switch self {
        case .pending:
            return false
        case .succeeded, .failed, .canceled:
            return true
        }
    }
}

struct WalletTopUpRecord: Identifiable, Hashable, Codable {
    let id: String
    var familyId: String
    var parentUid: String
    var amountMinor: Int
    var currencyCode: String
    var status: WalletTopUpStatus
    var stripePaymentIntentId: String?
    var createdAt: Date?
    var updatedAt: Date?
    var completedAt: Date?
    var failureMessage: String?

    init(
        id: String,
        familyId: String,
        parentUid: String,
        amountMinor: Int,
        currencyCode: String,
        status: WalletTopUpStatus,
        stripePaymentIntentId: String? = nil,
        createdAt: Date? = nil,
        updatedAt: Date? = nil,
        completedAt: Date? = nil,
        failureMessage: String? = nil
    ) {
        self.id = id
        self.familyId = familyId
        self.parentUid = parentUid
        self.amountMinor = amountMinor
        self.currencyCode = currencyCode
        self.status = status
        self.stripePaymentIntentId = stripePaymentIntentId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.completedAt = completedAt
        self.failureMessage = failureMessage
    }
}

struct WalletTopUpCheckoutSession: Hashable, Codable {
    let publishableKey: String
    let paymentIntentClientSecret: String
    let customerId: String
    let customerSessionClientSecret: String
    let topUpId: String
}

struct WalletPaymentMethodsSession: Hashable, Codable {
    let publishableKey: String
    let customerId: String
    let customerSessionClientSecret: String
}

struct WalletPaymentMethodSetupIntentSession: Hashable, Codable {
    let setupIntentClientSecret: String
}
