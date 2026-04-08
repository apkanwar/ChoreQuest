import SwiftUI

struct EditParentColorSheet: View {
    let parent: Parent
    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var color: Color

    init(parent: Parent) {
        self.parent = parent
        _color = State(initialValue: parent.color)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        Circle()
                            .fill(color.opacity(0.3))
                            .frame(width: 64, height: 64)
                            .overlay(Text(parent.initial).font(.title2.weight(.bold)).foregroundStyle(.primary))
                        Spacer()
                    }
                }
                Section("Appearance") {
                    ColorPicker("Color", selection: $color, supportsOpacity: false)
                }
            }
            .navigationTitle("Edit Color")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: dismiss.callAsFunction) {
                        ToolbarDismissXmark()
                    }
                    .accessibilityLabel("Cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await save() } } label: {
                        ToolbarConfirmationCheckmark()
                    }
                    .tint(Color.blue)
                    .buttonStyle(.glassProminent)
                    .accessibilityLabel("Save")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
        }
    }

    private func save() async {
        await session.updateMyParentColor(to: color)
        await MainActor.run { dismiss() }
    }
}

#if DEBUG
#Preview("Edit Parent Color") {
    let session = AppSessionViewModel.previewParentSession()
    let parent = Parent(id: session.profile?.id ?? "1", name: session.profile?.displayName ?? "Pat Parent", colorHex: Color.blue.hexString ?? Parent.defaultColorHex)
    return EditParentColorSheet(parent: parent)
        .environmentObject(session)
}
#endif
