import SwiftUI

/// One open-source package bundled in the app, with the license it is distributed under.
/// The list itself is generated into AcknowledgementsData.swift by
/// scripts/generate_acknowledgements.py.
struct Acknowledgement: Identifiable, Hashable {
    let name: String
    let version: String
    let licenseName: String
    let url: URL?
    let licenseText: String

    var id: String { name }
}

/// Lists the open-source software QuestNest includes, as their licenses
/// (Apache 2.0, MIT, BSD, zlib) require.
struct AcknowledgementsView: View {
    var acknowledgements: [Acknowledgement] = Acknowledgement.all

    var body: some View {
        List {
            Section {
                ForEach(acknowledgements) { acknowledgement in
                    NavigationLink {
                        AcknowledgementDetailView(acknowledgement: acknowledgement)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(acknowledgement.name)
                            Text(acknowledgement.licenseName)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text("QuestNest uses the open-source software listed above. Tap a package to read its license.")
            }

            Section {
                LabeledContent("Icons", value: "Icons8")
            } header: {
                Text("Other Credits")
            }
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AcknowledgementDetailView: View {
    let acknowledgement: Acknowledgement

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(acknowledgement.name)
                        .font(.title3.bold())
                    if !acknowledgement.version.isEmpty {
                        Text("Version \(acknowledgement.version)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Text(acknowledgement.licenseName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let url = acknowledgement.url {
                        Link(url.absoluteString, destination: url)
                            .font(.footnote)
                    }
                }
                Divider()
                Text(acknowledgement.licenseText)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
        }
        .navigationTitle(acknowledgement.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if DEBUG
#Preview("Acknowledgements") {
    NavigationStack { AcknowledgementsView() }
}
#endif
