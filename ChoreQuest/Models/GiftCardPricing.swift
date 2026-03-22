import Foundation

enum GiftCardPricing {
    static let flatServiceFeeMinor = 30
    static let serviceFeeBasisPoints = 1000

    static var serviceFeeDescriptionText: String {
        let flatFeeAmount = CurrencyFormatter.amountString(fromMinor: flatServiceFeeMinor)
        return "Transaction Fee: $\(flatFeeAmount) + \(serviceFeeBasisPoints / 100)%"
    }

    static func serviceFeeMinor(forFaceValueMinor faceValueMinor: Int) -> Int {
        guard faceValueMinor > 0 else { return 0 }
        let percentageFeeMinor = (faceValueMinor * serviceFeeBasisPoints + 9_999) / 10_000
        return flatServiceFeeMinor + percentageFeeMinor
    }

    static func walletChargeMinor(forFaceValueMinor faceValueMinor: Int) -> Int {
        faceValueMinor + serviceFeeMinor(forFaceValueMinor: faceValueMinor)
    }
}
