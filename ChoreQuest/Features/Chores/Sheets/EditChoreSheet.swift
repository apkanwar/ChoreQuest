import SwiftUI

struct EditChoreSheet: View {
    @ObservedObject var viewModel: ChoresViewModel
    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var draft: Chore
    @State private var isPresentingPredefinedChorePicker = false
    @State private var isLoadingPredefinedChores = false
    @FocusState private var emojiFieldFocused: Bool

    private let icons = ["🧹","🛏️","🗑️","📚","🧺","🍽️","🧼","🧽"]

    init(chore: Chore, viewModel: ChoresViewModel) {
        _draft = State(initialValue: chore)
        self.viewModel = viewModel
    }

    var body: some View {
        NavigationStack {
            Form {
                detailsSection
                assigneesSection
                rewardSection
                deleteSection
            }
            .navigationTitle("Edit Chore")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
            .onAppear {
                if draft.dueDate < minDueDate {
                    draft.resetAllDueDates(to: minDueDate)
                }
            }
            .onChange(of: draft.rewardStars) {
                draft.rewardStars = min(max(draft.rewardStars, 0), 500)
            }
            .onChange(of: draft.punishmentStars) {
                draft.punishmentStars = min(max(draft.punishmentStars, 0), 500)
            }
            .sheet(isPresented: $isPresentingPredefinedChorePicker) {
                PredefinedChorePickerSheet(
                    templates: viewModel.predefinedChores,
                    selectedTemplate: selectedPredefinedChore
                ) { template in
                    apply(template)
                }
            }
            .task {
                await refreshPredefinedChoresIfNeeded()
            }
        }
    }
}

private extension EditChoreSheet {
    var minDueDate: Date {
        Calendar.current.startOfDay(for: Date())
    }

    var detailsSection: some View {
        Section("Details") {
            choreNameField
            if let errorMessage = session.predefinedChoresLoadErrorMessage,
               viewModel.predefinedChores.isEmpty {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            DatePicker(
                "Due date",
                selection: Binding(
                    get: { draft.dueDate },
                    set: { draft.resetAllDueDates(to: $0) }
                ),
                in: minDueDate...,
                displayedComponents: .date
            )
            Picker("Frequency", selection: $draft.frequency) {
                ForEach(Chore.Frequency.allCases) { freq in
                    Text(freq.displayName).tag(freq)
                }
            }
            Toggle("Paused", isOn: $draft.paused)
            iconPicker
        }
    }

    var choreNameField: some View {
        TextField("Chore name", text: $draft.name)
            .padding(.trailing, isLoadingPredefinedChores ? 44 : 24)
            .overlay(alignment: .trailing) {
                predefinedChorePickerButton
            }
    }

    var predefinedChorePickerButton: some View {
        Button {
            isPresentingPredefinedChorePicker = true
        } label: {
            HStack(spacing: 6) {
                if isLoadingPredefinedChores {
                    ProgressView()
                        .controlSize(.small)
                }

                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Choose predefined chore")
    }

    var assigneesSection: some View {
        Section("Assign To") {
            if draft.assignees.isEmpty {
                Text("Currently Unassigned")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text(viewModel.displayNames(for: draft.assignees.map(\.userId)).joined(separator: ", "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            ForEach(viewModel.availableKids) { kid in
                Toggle(kid.name, isOn: toggleBinding(for: kid.id))
            }

            if !draft.assignees.isEmpty {
                Button("Clear Selection") {
                    draft.setAssignedUserIds([])
                }
                .tint(.red)
            }
        }
    }

    var iconPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Icon")
                Spacer()
                TextField("Emoji", text: $draft.icon)
                    .focused($emojiFieldFocused)
                    .disableAutocorrection(true)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .multilineTextAlignment(.trailing)
                    .frame(width: 60)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Button {
                        emojiFieldFocused = true
                    } label: {
                        Image(systemName: "face.smiling")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Choose any emoji")
                    ForEach(icons, id: \.self) { emoji in
                        Button(emoji) { draft.icon = emoji }
                            .buttonStyle(.bordered)
                    }
                }
            }
        }
        .onChange(of: draft.icon) { _, newValue in
            if let first = newValue.first { draft.icon = String(first) } else { draft.icon = "" }
        }
    }

    func toggleBinding(for kidId: String) -> Binding<Bool> {
        Binding(
            get: { draft.isAssigned(to: kidId) },
            set: { isSelected in
                var updatedAssigneeIds = Set(draft.assignees.map(\.userId))
                if isSelected {
                    updatedAssigneeIds.insert(kidId)
                } else {
                    updatedAssigneeIds.remove(kidId)
                }
                draft.setAssignedUserIds(viewModel.orderedAssigneeIds(from: updatedAssigneeIds))
            }
        )
    }

    var rewardSection: some View {
        Section("Rewards & Penalties") {
            LabeledContent("Reward") {
                HStack(spacing: 8) {
                    TextField("0", value: $draft.rewardStars, format: .number)
                        .multilineTextAlignment(.trailing)
#if os(iOS)
                        .keyboardType(.numberPad)
#endif
                        .frame(width: 64)
                    Text("stars")
                        .foregroundStyle(.secondary)
                }
            }
            LabeledContent("Penalty") {
                HStack(spacing: 8) {
                    TextField("0", value: $draft.punishmentStars, format: .number)
                        .multilineTextAlignment(.trailing)
#if os(iOS)
                        .keyboardType(.numberPad)
#endif
                        .frame(width: 64)
                    Text("stars")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    var deleteSection: some View {
        Section {
            Button(role: .destructive) {
                viewModel.remove(draft)
                dismiss()
            } label: {
                Label("Delete Chore", systemImage: "trash")
            }
        }
    }

    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(action: dismiss.callAsFunction) {
                ToolbarDismissXmark()
            }
            .accessibilityLabel("Cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
            Button {
                var updatedDraft = draft
                updatedDraft.resetAllDueDates(to: updatedDraft.dueDate)
                viewModel.update(updatedDraft)
                dismiss()
            } label: {
                ToolbarConfirmationCheckmark()
            }
            .tint(Color.blue)
            .buttonStyle(.glassProminent)
            .accessibilityLabel("Save")
        }
    }

    var selectedPredefinedChore: PredefinedChoreTemplate? {
        viewModel.predefinedChores.first { template in
            template.matches(name: draft.name, icon: draft.icon)
        }
    }

    func refreshPredefinedChoresIfNeeded() async {
        isLoadingPredefinedChores = true
        let templates = await session.fetchPredefinedChores()
        viewModel.replacePredefinedChores(with: templates)
        isLoadingPredefinedChores = false
    }

    func apply(_ template: PredefinedChoreTemplate) {
        draft.name = template.name
        draft.icon = template.icon
    }
}

#if DEBUG
#Preview("Edit Chore") {
    EditChoreSheet(
        chore: .preview,
        viewModel: ChoresViewModel(availableKids: [
            Kid(id: "kid-1", name: "Akam"),
            Kid(id: "kid-2", name: "Ashley"),
            Kid(id: "kid-3", name: "Sunny")
        ])
    )
    .environmentObject(AppSessionViewModel.previewParentSession())
}
#endif
