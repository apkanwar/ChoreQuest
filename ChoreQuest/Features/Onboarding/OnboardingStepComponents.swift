import SwiftUI

struct ParentOnboardingStepIntro: View {
    let title: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.largeTitle.bold())
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ParentOnboardingFooterButton: View {
    let title: String
    let disabled: Bool
    let isLoading: Bool
    let action: () -> Void

    init(
        title: String,
        disabled: Bool,
        isLoading: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.disabled = disabled
        self.isLoading = isLoading
        self.action = action
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Button(action: action) {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else {
                    Text(title)
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, AppSpacing.screenPadding)
            .padding(.vertical, 16)
            .background(.ultraThinMaterial)
            .disabled(disabled || isLoading)
        }
    }
}

struct ParentOnboardingEmptyStateCard: View {
    let title: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .appCardStyle()
    }
}
