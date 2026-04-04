import Foundation
import Combine
import SwiftUI

final class ChoresViewModel: ObservableObject {

    @Published private(set) var chores: [Chore]
    @Published private(set) var availableKids: [Kid]
    @Published private(set) var predefinedChores: [PredefinedChoreTemplate]

    init(
        chores: [Chore] = [],
        availableKids: [Kid] = [],
        predefinedChores: [PredefinedChoreTemplate] = PredefinedChoreTemplate.fallbackItems
    ) {
        self.chores = chores
        self.availableKids = availableKids
        self.predefinedChores = predefinedChores
    }

    func replace(chores: [Chore]) {
        withAnimation(.easeInOut(duration: 0.2)) {
            self.chores = chores
        }
    }

    func replaceAvailableKids(with kids: [Kid]) {
        availableKids = kids
    }

    func replacePredefinedChores(with templates: [PredefinedChoreTemplate]) {
        predefinedChores = templates.isEmpty ? PredefinedChoreTemplate.fallbackItems : templates
    }

    func add(_ chore: Chore) {
        chores.append(chore)
    }

    func remove(_ chore: Chore) {
        chores.removeAll { $0.id == chore.id }
    }

    func remove(ids choreIDs: Set<UUID>) {
        guard !choreIDs.isEmpty else { return }
        chores.removeAll { choreIDs.contains($0.id) }
    }

    func update(_ chore: Chore) {
        guard let index = chores.firstIndex(where: { $0.id == chore.id }) else { return }
        chores[index] = chore
    }

    func assign(ids: Set<UUID>, to assigneeId: String) {
        let assignees = assigneeId.isEmpty ? [] : [assigneeId]
        for index in chores.indices where ids.contains(chores[index].id) {
            chores[index].setAssignedUserIds(assignees)
        }
    }

    func updateKidName(id: String, to newName: String) {
        let trimmedNew = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !trimmedNew.isEmpty else { return }
        if let index = availableKids.firstIndex(where: { $0.id == id }) {
            var kid = availableKids[index]
            kid.name = trimmedNew
            availableKids[index] = kid
        }
    }

    func removeKid(id: String) {
        guard !id.isEmpty else { return }
        availableKids.removeAll { $0.id == id }
        for index in chores.indices {
            chores[index].removeAssignee(id)
        }
    }

    func orderedAssigneeIds(from ids: Set<String>) -> [String] {
        let ordered = availableKids.map(\.id).filter { ids.contains($0) }
        let extras = ids.subtracting(ordered)
        return ordered + extras.sorted()
    }

    func orderedAssigneeNames(from ids: Set<String>) -> [String] {
        let lookup = Dictionary(uniqueKeysWithValues: availableKids.map { ($0.id, $0.name) })
        return orderedAssigneeIds(from: ids).compactMap { lookup[$0] ?? $0 }
    }

    func displayNames(for assigneeIds: [String]) -> [String] {
        guard !assigneeIds.isEmpty else { return [] }
        let lookup = Dictionary(uniqueKeysWithValues: availableKids.map { ($0.id, $0.name) })
        return assigneeIds.compactMap { lookup[$0] ?? $0 }
    }
}
