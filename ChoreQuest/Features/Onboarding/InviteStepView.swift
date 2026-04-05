import SwiftUI

struct ParentOnboardingInviteStepView: View {
    let isCreatingInvite: Bool
    let isFinished: Bool
    let onCreateKidInvite: () -> Void
    let onCreateParentInvite: () -> Void
    let onContinue: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ParentOnboardingStepIntro(
                        title: "Invite Your Family",
                        message: "Create a parent or kid invite now, or skip this and do it later."
                    )

                    VStack(spacing: 0) {
                        inviteButton(title: "Create Kid Invite", action: onCreateKidInvite)

                        Divider()
                            .padding(.vertical, 8)

                        inviteButton(title: "Create Parent Invite", action: onCreateParentInvite)
                    }
                    .appCardStyle()
                }
                .padding(AppSpacing.screenPadding)
            }

            ParentOnboardingFooterButton(
                title: "Continue",
                disabled: !isFinished,
                action: onContinue
            )
        }
    }
}

private extension ParentOnboardingInviteStepView {
    func inviteButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                if isCreatingInvite {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "plus")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isCreatingInvite)
    }
}
