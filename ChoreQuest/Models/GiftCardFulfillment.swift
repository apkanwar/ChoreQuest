import Foundation

struct GiftCardFulfillment: Hashable, Codable {
    var claimURL: String
    var code: String
    var pin: String
    var note: String
    var providerMetadata: [String: String]?

    init(
        claimURL: String = "",
        code: String = "",
        pin: String = "",
        note: String = "",
        providerMetadata: [String: String]? = nil
    ) {
        self.claimURL = claimURL
        self.code = code
        self.pin = pin
        self.note = note
        self.providerMetadata = providerMetadata
    }
}

extension GiftCardFulfillment {
    var sanitized: GiftCardFulfillment {
        GiftCardFulfillment(
            claimURL: claimURL.trimmingCharacters(in: .whitespacesAndNewlines),
            code: code.trimmingCharacters(in: .whitespacesAndNewlines),
            pin: pin.trimmingCharacters(in: .whitespacesAndNewlines),
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            providerMetadata: providerMetadata?.reduce(into: [:]) { partialResult, item in
                let key = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
                let value = item.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty, !value.isEmpty else { return }
                partialResult[key] = value
            }
        )
    }

    var hasUsableDelivery: Bool {
        let sanitized = sanitized
        return !sanitized.claimURL.isEmpty || !sanitized.code.isEmpty
    }

    var maskedCode: String? {
        let sanitizedCode = sanitized.code
        guard !sanitizedCode.isEmpty else { return nil }
        let suffix = String(sanitizedCode.suffix(4))
        let hiddenCount = max(0, sanitizedCode.count - suffix.count)
        return String(repeating: "•", count: max(4, hiddenCount)) + suffix
    }
}
