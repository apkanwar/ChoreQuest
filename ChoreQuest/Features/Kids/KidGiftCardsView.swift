import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct KidGiftCardsView: View {
    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.openURL) private var openURL

    @State private var copiedMessage: String?

    var body: some View {
        AppScreen {
            if session.giftCardVaultItems.isEmpty {
                ContentUnavailableView(
                    "No Gift Cards Yet",
                    systemImage: "creditcard",
                    description: Text("Redeemed gift cards will appear here after a parent approves them.")
                )
                .frame(maxWidth: .infinity)
                .appCardStyle()
            } else {
                LazyVStack(spacing: AppSpacing.section) {
                    ForEach(session.giftCardVaultItems) { item in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .top, spacing: 12) {
                                brandArtwork(for: item)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.brandName)
                                        .font(.headline)
                                    Text(item.formattedValue)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Text(item.status.displayName)
                                    .font(.caption)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.orange.opacity(0.18), in: Capsule())
                            }

                            Text(item.rewardName)
                                .font(.subheadline)

                            if let link = item.claimLink {
                                Button("Open Claim Link") {
                                    openURL(link)
                                }
                            }

                            if let code = item.code, !code.isEmpty {
                                giftCardField(title: "Code", value: code, canCopy: true)
                            } else if let maskedCode = item.maskedCode, !maskedCode.isEmpty {
                                giftCardField(title: "Code", value: maskedCode, canCopy: false)
                            }

                            if let pin = item.pin, !pin.isEmpty {
                                giftCardField(title: "PIN", value: pin, canCopy: true)
                            }

                            if let note = item.note, !note.isEmpty {
                                Text(note)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Text(item.deliveredAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .appRowBackground(color: Color.orange.opacity(0.12))
                    }
                }
                .appCardStyle()
            }
        }
        .navigationTitle("Gift Cards")
        .task {
            await session.refreshFamilyFromServer()
        }
        .refreshable {
            await session.refreshFamilyFromServer()
        }
        .overlay(alignment: .top) {
            if let copiedMessage {
                Text(copiedMessage)
                    .font(.headline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.thinMaterial, in: Capsule())
                    .padding()
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }
}

private extension KidGiftCardsView {
    @ViewBuilder
    func brandArtwork(for item: GiftCardVaultItem) -> some View {
        if let brandImageURL = item.brandImageURL,
           let url = URL(string: brandImageURL) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                default:
                    fallbackBrandArtwork(for: item)
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            fallbackBrandArtwork(for: item)
        }
    }

    func fallbackBrandArtwork(for item: GiftCardVaultItem) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.orange.opacity(0.16))
            Text(item.brandIcon)
                .font(.title2)
        }
        .frame(width: 40, height: 40)
    }

    @ViewBuilder
    func giftCardField(title: String, value: String, canCopy: Bool) -> some View {
        HStack {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.callout.monospaced())
            if canCopy {
                Button {
                    copyToClipboard(value)
                    withAnimation(.easeInOut(duration: 0.2)) {
                        copiedMessage = "\(title) copied"
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            copiedMessage = nil
                        }
                    }
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Copy")
            }
        }
    }

    func copyToClipboard(_ value: String) {
#if canImport(UIKit)
        // Gift card codes are like cash: keep them on this device only (no Universal
        // Clipboard handoff) and clear them from the clipboard after two minutes.
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: value]],
            options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(120)
            ]
        )
#elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
#endif
    }
}

#if DEBUG
#Preview("Kid Gift Cards") {
    NavigationStack {
        KidGiftCardsView()
            .environmentObject(AppSessionViewModel.previewKidSession())
    }
}
#endif
