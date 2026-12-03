import SwiftUI

struct ChoresCard: View {
    /// 34 pt at the default text size; follows the user's text size setting.
    @ScaledMetric(relativeTo: .largeTitle) var emptyIconSize: CGFloat = 34

    let chores: [Chore]
    var onEdit: (Chore) -> Void
    var isSelectingForDeletion: Bool = false
    var selectedChoreIDs: Set<UUID> = []
    var onToggleSelection: (Chore) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.section) {
            AppSectionHeader(title: "Chores")
            if chores.isEmpty {
                emptyState
            } else {
                ForEach(chores) { chore in
                    if isSelectingForDeletion {
                        Button {
                            onToggleSelection(chore)
                        } label: {
                            ChoreRow(
                                chore: chore,
                                isSelecting: true,
                                isSelected: selectedChoreIDs.contains(chore.id)
                            )
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            onEdit(chore)
                        } label: {
                            ChoreRow(chore: chore)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .appCardStyle()
    }
}

private extension ChoresCard {
    var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checklist")
                .font(.system(size: emptyIconSize))
                .foregroundStyle(.secondary)
            Text("No chores yet")
                .font(.headline)
            Text("Add chores and assign them to kids.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .appRowBackground(color: Color(.systemGray5))
    }
}

#if DEBUG
#Preview("Chores Card") {
    let choresVM = ChoresViewModel(availableKids: [
        Kid(id: "kid-1", name: "Akam"),
        Kid(id: "kid-2", name: "Ashley"),
        Kid(id: "kid-3", name: "Sunny")
    ])
    ChoresCard(
        chores: Chore.previewList,
        onEdit: { _ in }
    )
    .padding()
    .background(AppColors.background)
    .environmentObject(choresVM)
}

#Preview("Chores Card Selecting") {
    let choresVM = ChoresViewModel(availableKids: [
        Kid(id: "kid-1", name: "Akam"),
        Kid(id: "kid-2", name: "Ashley"),
        Kid(id: "kid-3", name: "Sunny")
    ])
    ChoresCard(
        chores: Chore.previewList,
        onEdit: { _ in },
        isSelectingForDeletion: true,
        selectedChoreIDs: Set([Chore.previewList.first?.id].compactMap { $0 }),
        onToggleSelection: { _ in }
    )
    .padding()
    .background(AppColors.background)
    .environmentObject(choresVM)
}

#Preview("Chores Card Empty") {
    let choresVM = ChoresViewModel()
    ChoresCard(
        chores: [],
        onEdit: { _ in }
    )
    .padding()
    .background(AppColors.background)
    .environmentObject(choresVM)
}
#endif
