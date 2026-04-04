import SwiftUI
import Combine

final class FamilyViewModel: ObservableObject {

    @Published private(set) var kids: [Kid]
    @Published private(set) var parents: [Parent]

    init(kids: [Kid] = [], parents: [Parent] = []) {
        self.kids = kids
        self.parents = parents
    }

    func replaceKids(_ kids: [Kid]) {
        withAnimation(.easeInOut(duration: 0.2)) {
            self.kids = kids
        }
    }

    func replaceParents(_ parents: [Parent]) {
        withAnimation(.easeInOut(duration: 0.2)) {
            self.parents = parents
        }
    }

    func updateKid(
        _ kid: Kid,
        originalKid: Kid,
        choresViewModel: ChoresViewModel,
        assignedChoreIDs: Set<UUID>
    ) {
        guard let index = kids.firstIndex(where: { $0.id == kid.id }) else { return }
        kids[index] = kid

        if originalKid.name != kid.name {
            choresViewModel.updateKidName(id: kid.id, to: kid.name)
        }

        performAssignmentUpdate(forKidId: kid.id, with: assignedChoreIDs, choresViewModel: choresViewModel)
    }

    func removeKid(_ kid: Kid, choresViewModel: ChoresViewModel) {
        kids.removeAll { $0.id == kid.id }
        choresViewModel.removeKid(id: kid.id)
    }

    func addStars(toKidId id: String, delta: Int) {
        guard !id.isEmpty, delta != 0 else { return }
        if let idx = kids.firstIndex(where: { $0.id == id }) {
            // Keep the local balance in sync with backend clamping behavior.
            kids[idx].stars = max(0, kids[idx].stars + delta)
        }
    }

    func updateParentColor(parentId: String, to newColor: Color) {
        guard let idx = parents.firstIndex(where: { $0.id == parentId }) else { return }
        parents[idx] = parents[idx].updatingColor(newColor)
    }

    func replaceParent(_ parent: Parent) {
        guard let idx = parents.firstIndex(where: { $0.id == parent.id }) else { return }
        parents[idx] = parent
    }

    func updateAssignments(
        forKidId kidId: String,
        with selectedChoreIDs: Set<UUID>,
        choresViewModel: ChoresViewModel
    ) {
        performAssignmentUpdate(forKidId: kidId, with: selectedChoreIDs, choresViewModel: choresViewModel)
    }
}

private extension FamilyViewModel {
    func performAssignmentUpdate(
        forKidId kidId: String,
        with selectedChoreIDs: Set<UUID>,
        choresViewModel: ChoresViewModel
    ) {
        guard !kidId.isEmpty else { return }

        for chore in choresViewModel.chores {
            var updatedChore = chore
            var assigneeIds = Set(updatedChore.assignees.map(\.userId))

            if selectedChoreIDs.contains(chore.id) {
                if assigneeIds.insert(kidId).inserted {
                    updatedChore.setAssignedUserIds(choresViewModel.orderedAssigneeIds(from: assigneeIds))
                    choresViewModel.update(updatedChore)
                }
            } else {
                if assigneeIds.remove(kidId) != nil {
                    updatedChore.setAssignedUserIds(choresViewModel.orderedAssigneeIds(from: assigneeIds))
                    choresViewModel.update(updatedChore)
                }
            }
        }
    }
}
