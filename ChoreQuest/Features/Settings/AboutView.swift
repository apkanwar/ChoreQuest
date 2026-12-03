import SwiftUI

struct AboutView: View {
    @Environment(\.openURL) private var openURL

    private var appName: String {
        if let display = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, !display.isEmpty {
            return display
        }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "App"
    }
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
    private var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    if let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
                       let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
                       let files = primary["CFBundleIconFiles"] as? [String],
                       let last = files.last,
                       let uiImage = UIImage(named: last) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 80, height: 80)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .padding(.bottom, 4)
                    } else {
                        Image(systemName: "app")
                            .font(.system(size: 56))
                            .foregroundStyle(.tint)
                            .padding(.bottom, 4)
                    }
                    Text(appName)
                        .font(.title2.bold())
                    Text("Version \(version)")
                        .foregroundStyle(.secondary)
                        .font(.subheadline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            Section("Credits") {
                LabeledContent("Design & Development") {
                    Button("RezPoint Inc.") {
                        openURL(LegalLinks.publisherWebsite)
                    }
                }
                LabeledContent("Icons:") {
                    VStack(alignment: .trailing, spacing: 6) {
                        Button("Icons8") {
                            openURL(URL(string: "https://icons8.com/")!)
                        }
                    }
                }
            }
            
            Section("Legal") {
                Button("Privacy Policy") {
                    openURL(LegalLinks.privacyPolicy)
                }
                if let termsOfUse = LegalLinks.termsOfUse {
                    Button("Terms of Use") {
                        openURL(termsOfUse)
                    }
                }
                NavigationLink("Acknowledgements") {
                    AcknowledgementsView()
                }
            }

            Section("Support") {
                if let mailURL = LegalLinks.supportMailURL {
                    Button {
                        openURL(mailURL)
                    } label: {
                        LabeledContent("Contact Support", value: LegalLinks.supportEmail)
                    }
                }
                Text("Published by RezPoint Inc., Ontario, Canada.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if DEBUG
#Preview("About") {
    NavigationStack { AboutView() }
}
#endif
