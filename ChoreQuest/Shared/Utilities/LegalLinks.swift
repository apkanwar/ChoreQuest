import Foundation

/// Single source of truth for legal and support links shown in the app.
///
/// `termsOfUse` is `nil` until a Terms of Use page is published; any UI that
/// links to it hides itself while the value is `nil`.
enum LegalLinks {
    static let privacyPolicy = URL(string: "https://www.rezpoint.xyz/projects/chorequest/privacy-policy")!

    /// TODO: Publish Terms of Use (eligibility, wallet/gift-card terms, refunds,
    /// acceptable use, governing law) and set the URL here.
    static let termsOfUse: URL? = nil

    /// Contact address published in the privacy policy.
    static let supportEmail = "atinderpaulk@rezpoint.xyz"

    static var supportMailURL: URL? {
        URL(string: "mailto:\(supportEmail)?subject=QuestNest%20Support")
    }

    static let publisherWebsite = URL(string: "https://rezpoint.xyz/")!
}
