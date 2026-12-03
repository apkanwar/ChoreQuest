import Foundation

/// Single source of truth for legal and support links shown in the app.
///
/// Any UI that links to `termsOfUse` hides itself if the value is `nil`.
enum LegalLinks {
    static let privacyPolicy = URL(string: "https://www.rezpoint.xyz/projects/chorequest/privacy-policy")!

    /// Published from the RezPoint site repo (src/pages/projects/chorequest/terms-of-use.js).
    static let termsOfUse: URL? = URL(string: "https://www.rezpoint.xyz/projects/chorequest/terms-of-use")

    /// Contact address published in the privacy policy.
    static let supportEmail = "atinderpaulk@rezpoint.xyz"

    static var supportMailURL: URL? {
        URL(string: "mailto:\(supportEmail)?subject=QuestNest%20Support")
    }

    /// Footnote on the sign-in screen, with tappable links.
    static var signInNotice: AttributedString {
        var markdown = "By continuing, you agree to the "
        if let termsOfUse {
            markdown += "[Terms of Use](\(termsOfUse.absoluteString)) and acknowledge the "
        } else {
            markdown = "Learn how we handle your data in our "
        }
        markdown += "[Privacy Policy](\(privacyPolicy.absoluteString))."
        return (try? AttributedString(markdown: markdown)) ?? AttributedString(markdown)
    }

    /// Version of the Terms a family owner accepts when starting a family.
    static let termsVersion = "2026-12-03"

    /// Footer under the parent/guardian confirmation when starting a family.
    static var createFamilyNotice: AttributedString {
        var markdown = "Only a parent or guardian can start a family, add money to the family wallet, or approve gift cards."
        if let termsOfUse {
            markdown += " By creating a family you agree to the [Terms of Use](\(termsOfUse.absoluteString))."
        }
        return (try? AttributedString(markdown: markdown)) ?? AttributedString(markdown)
    }

    /// Shown on kid invites: sharing the code is the parent's consent.
    static var kidInviteNotice: AttributedString {
        let markdown = "By sharing this code, you confirm you're this child's parent or guardian and agree to them using QuestNest as described in the [Privacy Policy](\(privacyPolicy.absoluteString))."
        return (try? AttributedString(markdown: markdown)) ?? AttributedString(markdown)
    }

    static let publisherWebsite = URL(string: "https://rezpoint.xyz/")!
}
