import Foundation

enum CurrencyFormatter {
    static func string(fromMinor amountMinor: Int, currencyCode: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currencyCode
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 2
        let amount = NSDecimalNumber(value: amountMinor).dividing(by: NSDecimalNumber(value: 100))
        return formatter.string(from: amount) ?? "\(amount)"
    }

    static func amountString(fromMinor amountMinor: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 2
        let amount = NSDecimalNumber(value: amountMinor).dividing(by: NSDecimalNumber(value: 100))
        return formatter.string(from: amount) ?? "\(amount)"
    }
}
