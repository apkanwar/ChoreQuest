import SwiftUI

struct FamilyInviteModal: View {
    let role: UserRole
    let code: String
    let onClose: () -> Void

    private var title: String {
        switch role {
        case .parent:
            return "Parent Invite"
        case .kid:
            return "Kid Invite"
        }
    }

    private var message: String {
        switch role {
        case .parent:
            return "Share this code with the new parent so they can join your family."
        case .kid:
            return "Share this code with your child so they can join your family."
        }
    }

    private var shareMessage: String {
        switch role {
        case .parent:
            return "Join my ChoreQuest family as a parent with this invite code: \(code)"
        case .kid:
            return "Join my ChoreQuest family with this invite code: \(code)"
        }
    }

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(
                            Circle()
                                .fill(Color(.secondarySystemBackground))
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Invite")

                Spacer()
            }

            VStack(spacing: 8) {
                Text(title)
                    .font(.title3.bold())
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Text(code)
                .font(.system(.title2, design: .monospaced).weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
                .textSelection(.enabled)

            ShareLink(item: shareMessage, subject: Text(title)) {
                Label("Share Invite", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: 360)
        .background(
            RoundedRectangle(cornerRadius: AppSpacing.cardCornerRadius, style: .continuous)
                .fill(AppColors.cardBackground)
                .shadow(color: AppColors.cardShadow, radius: 18, y: 10)
                .overlay(
                    RoundedRectangle(cornerRadius: AppSpacing.cardCornerRadius, style: .continuous)
                        .stroke(AppColors.cardBorder, lineWidth: 0.5)
                )
        )
        .padding(24)
    }
}

#if DEBUG
#Preview("Parent Invite Modal") {
    ZStack {
        AppColors.background
            .ignoresSafeArea()
        Color.black.opacity(0.28)
            .ignoresSafeArea()
        FamilyInviteModal(
            role: .parent,
            code: "ABC-12345",
            onClose: {}
        )
    }
}

#Preview("Kid Invite Modal") {
    ZStack {
        AppColors.background
            .ignoresSafeArea()
        Color.black.opacity(0.28)
            .ignoresSafeArea()
        FamilyInviteModal(
            role: .kid,
            code: "XYZ-67890",
            onClose: {}
        )
    }
}
#endif
