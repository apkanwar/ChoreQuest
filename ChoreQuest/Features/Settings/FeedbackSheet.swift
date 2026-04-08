import SwiftUI

struct FeedbackSheet: View {
    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.dismiss) private var dismiss

    let onSubmitted: () -> Void

    @State private var message = ""
    @State private var errorMessage: String?
    @State private var isSubmitting = false

    init(onSubmitted: @escaping () -> Void = {}) {
        self.onSubmitted = onSubmitted
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        "Let us know your thoughts, suggestions, or any issues you've encountered. Your feedback helps us improve QuestNest!",
                        text: $message,
                        axis: .vertical
                    )
                    .lineLimit(6...12)
                }
            }
            .navigationTitle("Feedback")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSubmitting)
            .disabled(isSubmitting)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: dismiss.callAsFunction) {
                        ToolbarDismissXmark()
                    }
                    .accessibilityLabel("Cancel")
                    .disabled(isSubmitting)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        submit()
                    } label: {
                        ToolbarConfirmationCheckmark()
                    }
                    .disabled(trimmedMessage.isEmpty || isSubmitting)
                    .tint(Color.blue)
                    .buttonStyle(.glassProminent)
                    .accessibilityLabel("Send")
                }
            }
            .overlay {
                if isSubmitting {
                    ZStack {
                        Color.black.opacity(0.2)
                            .ignoresSafeArea()
                        ProgressView("Sending Feedback...")
                            .progressViewStyle(.circular)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 16)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(.thinMaterial)
                            )
                    }
                }
            }
            .alert(
                "Unable to Send Feedback",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "Unknown error")
            }
        }
    }
}

private extension FeedbackSheet {
    var trimmedMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func submit() {
        guard !trimmedMessage.isEmpty else { return }
        isSubmitting = true

        Task {
            do {
                try await session.submitFeedback(message: message)
                await MainActor.run {
                    isSubmitting = false
                    dismiss()
                    DispatchQueue.main.async {
                        onSubmitted()
                    }
                }
            } catch {
                await MainActor.run {
                    isSubmitting = false
                    errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
    }
}

#if DEBUG
#Preview("Feedback Sheet") {
    FeedbackSheet()
        .environmentObject(AppSessionViewModel.previewParentSession())
}
#endif
