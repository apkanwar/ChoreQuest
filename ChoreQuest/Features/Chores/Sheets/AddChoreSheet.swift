import SwiftUI
#if os(macOS)
import AppKit
#endif

struct AddChoreSheet: View {
    @ObservedObject var viewModel: ChoresViewModel
    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var selectedAssignees: Set<String> = []
    @State private var dueDate: Date = .now
    @State private var rewardStars: Int = 10
    @State private var punishmentStars: Int = 5
    @State private var frequency: Chore.Frequency = .daily
    @State private var icon: String = "🧹"
    @State private var isPresentingPredefinedChorePicker = false
    @State private var isLoadingPredefinedChores = false
    @FocusState private var emojiFieldFocused: Bool

    private let icons = ["🧹","🛏️","🗑️","📚","🧺","🍽️","🧼","🧽"]

    var body: some View {
        NavigationStack {
            Form {
                detailsSection
                assigneesSection
                rewardSection
            }
            .navigationTitle("Add Chore")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
            .onAppear {
                if dueDate < minDueDate {
                    dueDate = minDueDate
                }
            }
            .onChange(of: rewardStars) {
                rewardStars = min(max(rewardStars, 0), 500)
            }
            .onChange(of: punishmentStars) {
                punishmentStars = min(max(punishmentStars, 0), 500)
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

private extension AddChoreSheet {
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
            DatePicker("Due date", selection: $dueDate, in: minDueDate..., displayedComponents: .date)
            Picker("Frequency", selection: $frequency) {
                ForEach(Chore.Frequency.allCases) { freq in
                    Text(freq.displayName).tag(freq)
                }
            }
            iconPicker
        }
    }

    var choreNameField: some View {
        TextField("Chore name", text: $name)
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
            if selectedAssignees.isEmpty {
                Text("Currently Unassigned")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text(sortedAssignees(from: selectedAssignees).joined(separator: ", "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            ForEach(viewModel.availableKids) { kid in
                Toggle(kid.name, isOn: binding(for: kid.id))
            }

            if !selectedAssignees.isEmpty {
                Button("Clear Selection") {
                    selectedAssignees.removeAll()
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
                TextField("Emoji", text: Binding(
                    get: { icon },
                    set: { newValue in
                        if let first = newValue.first { icon = String(first) } else { icon = "" }
                    }
                ))
                .focused($emojiFieldFocused)
                .disableAutocorrection(true)
                .keyboardType(.default)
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
                        #if os(macOS)
                        NSApp.orderFrontCharacterPalette(nil)
                        #endif
                    } label: {
                        Image(systemName: "face.smiling")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Choose any emoji")
                    ForEach(icons, id: \.self) { emoji in
                        Button(emoji) { icon = emoji }
                            .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    func binding(for kidId: String) -> Binding<Bool> {
        Binding(
            get: { selectedAssignees.contains(kidId) },
            set: { isSelected in
                if isSelected {
                    selectedAssignees.insert(kidId)
                } else {
                    selectedAssignees.remove(kidId)
                }
            }
        )
    }

    func sortedAssignees(from selections: Set<String>) -> [String] {
        viewModel.orderedAssigneeNames(from: selections)
    }

    var rewardSection: some View {
        Section("Rewards & Penalties") {
            LabeledContent("Reward") {
                HStack(spacing: 8) {
                    TextField("0", value: $rewardStars, format: .number)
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
                    TextField("0", value: $punishmentStars, format: .number)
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

        @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(action: dismiss.callAsFunction) {
                ToolbarDismissXmark()
            }
            .accessibilityLabel("Cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(action: save) {
                ToolbarConfirmationCheckmark()
            }
                .disabled(trimmedName.isEmpty)
                .tint(Color.blue)
                .buttonStyle(.glassProminent)
                .accessibilityLabel("Save")
        }
    }

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var selectedPredefinedChore: PredefinedChoreTemplate? {
        viewModel.predefinedChores.first { template in
            template.matches(name: name, icon: icon)
        }
    }

    func save() {
        guard !trimmedName.isEmpty else { return }
        let assignees = viewModel
            .orderedAssigneeIds(from: selectedAssignees)
            .map { ChoreAssignee(userId: $0, dueDate: dueDate) }
        let newChore = Chore(
            name: trimmedName,
            assignees: assignees,
            dueDate: dueDate,
            rewardStars: rewardStars,
            punishmentStars: punishmentStars,
            frequency: frequency,
            icon: icon
        )
        viewModel.add(newChore)
        dismiss()
    }

    func refreshPredefinedChoresIfNeeded() async {
        isLoadingPredefinedChores = true
        let templates = await session.fetchPredefinedChores()
        viewModel.replacePredefinedChores(with: templates)
        isLoadingPredefinedChores = false
    }

    func apply(_ template: PredefinedChoreTemplate) {
        name = template.name
        icon = template.icon
    }
}

#if DEBUG
#Preview("Add Chore") {
    AddChoreSheet(
        viewModel: ChoresViewModel(availableKids: [
            Kid(id: "kid-1", name: "Akam"),
            Kid(id: "kid-2", name: "Ashley"),
            Kid(id: "kid-3", name: "Sunny")
        ])
    )
    .environmentObject(AppSessionViewModel.previewParentSession())
}
#endif
