import SwiftUI

struct PredefinedChorePickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let templates: [PredefinedChoreTemplate]
    let selectedTemplate: PredefinedChoreTemplate?
    let onSelect: (PredefinedChoreTemplate) -> Void

    var body: some View {
        NavigationStack {
            List {
                if templates.isEmpty {
                    Text("No predefined chores are available right now.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(templates.enumerated()), id: \.offset) { _, template in
                        Button {
                            onSelect(template)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Text(template.icon)
                                    .font(.title3)

                                Text(template.name)
                                    .foregroundStyle(.primary)

                                Spacer()

                                if selectedTemplate == template {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("Predefined Chores")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: dismiss.callAsFunction) {
                        ToolbarDismissXmark()
                    }
                    .accessibilityLabel("Done")
                }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

#if DEBUG
private struct PredefinedChorePickerSheetPreviewHost: View {
    @State private var selectedTemplate = PredefinedChoreTemplate.fallbackItems[0]

    var body: some View {
        PredefinedChorePickerSheet(
            templates: PredefinedChoreTemplate.fallbackItems,
            selectedTemplate: selectedTemplate
        ) { template in
            selectedTemplate = template
        }
    }
}

#Preview("Predefined Chores") {
    PredefinedChorePickerSheetPreviewHost()
}
#endif
