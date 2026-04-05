import SwiftUI

struct ParentOnboardingChoresStepView: View {
    let predefinedChores: [PredefinedChoreTemplate]
    let isLoading: Bool
    let loadErrorMessage: String?
    let selectedPredefinedChores: Set<PredefinedChoreTemplate>
    let isFinished: Bool
    let isSubmitting: Bool
    let onToggleTemplate: (PredefinedChoreTemplate) -> Void
    let onSubmit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ParentOnboardingStepIntro(
                        title: "Create Chores",
                        message: "Add a few chores to your family. You can. always edit them or add more later."
                    )

                    if isLoading {
                        ProgressView("Loading chore templates…")
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 24)
                    } else if predefinedChores.isEmpty {
                        ParentOnboardingEmptyStateCard(
                            title: "No chore templates available",
                            message: loadErrorMessage ?? "Add chore templates in Firestore and they will show up here."
                        )
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(predefinedChores, id: \.self) { template in
                                selectableTemplateRow(template)
                            }
                        }
                    }

                }
                .padding(AppSpacing.screenPadding)
            }

            ParentOnboardingFooterButton(
                title: isFinished ? "Continue" : "Add Selected",
                disabled: !isFinished && selectedPredefinedChores.isEmpty,
                isLoading: isSubmitting,
                action: onSubmit
            )
        }
    }
}

private extension ParentOnboardingChoresStepView {
    func selectableTemplateRow(_ template: PredefinedChoreTemplate) -> some View {
        let isSelected = selectedPredefinedChores.contains(template)
        return Button {
            onToggleTemplate(template)
        } label: {
            HStack(spacing: 14) {
                Text(template.trimmedIcon.isEmpty ? "🧹" : template.trimmedIcon)
                    .font(.title2)
                    .frame(width: 36, height: 36)

                Text(template.trimmedName)
                    .font(.headline)
                    .foregroundStyle(.primary)

                Spacer()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
            }
            .appCardStyle()
        }
        .buttonStyle(.plain)
    }
}
