import SwiftUI
import Combine

final class FamilyViewModel: ObservableObject {

    @Published private(set) var kids: [Kid]
    @Published private(set) var parents: [Parent]

    // MARK: - Family/Account
    @Published var familyInviteCode: String = ""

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
            choresViewModel.renameKid(from: originalKid.name, to: kid.name)
        }

        performAssignmentUpdate(forKidNamed: kid.name, with: assignedChoreIDs, choresViewModel: choresViewModel)
    }

    func removeKid(_ kid: Kid, choresViewModel: ChoresViewModel) {
        kids.removeAll { $0.id == kid.id }
        choresViewModel.removeKid(named: kid.name)
    }

    func addCoins(toKidNamed name: String, delta: Int) {
        guard !name.isEmpty, delta != 0 else { return }
        if let idx = kids.firstIndex(where: { $0.name == name }) {
            // Keep the local balance in sync with backend clamping behavior.
            kids[idx].coins = max(0, kids[idx].coins + delta)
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
        forKidNamed kidName: String,
        with selectedChoreIDs: Set<UUID>,
        choresViewModel: ChoresViewModel
    ) {
        performAssignmentUpdate(forKidNamed: kidName, with: selectedChoreIDs, choresViewModel: choresViewModel)
    }

    // MARK: - Family management stubs
    func createFamily(named name: String) {
        // TODO: Implement family creation logic
        // For now, generate a mock invite code
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        familyInviteCode = String(trimmed.prefix(3)).uppercased() + "-" + UUID().uuidString.prefix(5).uppercased()
    }

    func joinFamily(with code: String) {
        // TODO: Implement join logic
        // For now, accept any non-empty code
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        familyInviteCode = trimmed.uppercased()
    }

    func logout() {
        // TODO: Implement logout
        kids.removeAll()
        parents.removeAll()
        familyInviteCode = ""
    }
}

private extension FamilyViewModel {
    func performAssignmentUpdate(
        forKidNamed kidName: String,
        with selectedChoreIDs: Set<UUID>,
        choresViewModel: ChoresViewModel
    ) {
        guard !kidName.isEmpty else { return }

        for chore in choresViewModel.chores {
            var updatedChore = chore
            var assignees = Set(updatedChore.assignedTo)

            if selectedChoreIDs.contains(chore.id) {
                if assignees.insert(kidName).inserted {
                    updatedChore.assignedTo = choresViewModel.orderedAssignees(from: assignees)
                    choresViewModel.update(updatedChore)
                }
            } else {
                if assignees.remove(kidName) != nil {
                    updatedChore.assignedTo = choresViewModel.orderedAssignees(from: assignees)
                    choresViewModel.update(updatedChore)
                }
            }
        }
    }
}
