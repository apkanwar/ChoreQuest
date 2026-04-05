import Foundation

enum ParentOnboardingStep: String, CaseIterable, Codable, Hashable, Identifiable {
    case invite
    case chores
    case rewards
    case wallet

    var id: String { rawValue }

    var title: String {
        switch self {
        case .invite:
            return "Invite People"
        case .chores:
            return "Add Starter Chores"
        case .rewards:
            return "Add Gift Card Rewards"
        case .wallet:
            return "Fund the Family Wallet"
        }
    }
}

struct ParentOnboardingState: Codable, Equatable {
    static let currentVersion = 1

    var version: Int
    var familyId: String
    var completedStepIds: [String]
    var skippedStepIds: [String]
    var startedAt: Date
    var completedAt: Date?

    init(
        version: Int = ParentOnboardingState.currentVersion,
        familyId: String,
        completedStepIds: [String] = [],
        skippedStepIds: [String] = [],
        startedAt: Date = Date(),
        completedAt: Date? = nil
    ) {
        self.version = version
        self.familyId = familyId
        self.completedStepIds = Self.normalizedStepIds(completedStepIds)
        self.skippedStepIds = Self.normalizedStepIds(skippedStepIds)
        self.startedAt = startedAt
        self.completedAt = completedAt
    }

    var finishedStepIds: Set<String> {
        Set(completedStepIds).union(skippedStepIds)
    }

    var firstUnfinishedStep: ParentOnboardingStep? {
        ParentOnboardingStep.allCases.first { !finishedStepIds.contains($0.rawValue) }
    }

    var isFinished: Bool {
        firstUnfinishedStep == nil
    }

    func isStepCompleted(_ step: ParentOnboardingStep) -> Bool {
        completedStepIds.contains(step.rawValue)
    }

    func isStepSkipped(_ step: ParentOnboardingStep) -> Bool {
        skippedStepIds.contains(step.rawValue)
    }

    func isStepFinished(_ step: ParentOnboardingStep) -> Bool {
        finishedStepIds.contains(step.rawValue)
    }

    mutating func markCompleted(_ step: ParentOnboardingStep) {
        completedStepIds = Self.normalizedStepIds(completedStepIds + [step.rawValue])
        skippedStepIds.removeAll { $0 == step.rawValue }
        if isFinished {
            completedAt = completedAt ?? Date()
        }
    }

    mutating func markSkipped(_ step: ParentOnboardingStep) {
        guard !isStepCompleted(step) else {
            if isFinished {
                completedAt = completedAt ?? Date()
            }
            return
        }
        skippedStepIds = Self.normalizedStepIds(skippedStepIds + [step.rawValue])
        if isFinished {
            completedAt = completedAt ?? Date()
        }
    }

    static func started(for familyId: String) -> ParentOnboardingState {
        ParentOnboardingState(familyId: familyId)
    }

    private static func normalizedStepIds(_ stepIds: [String]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for step in ParentOnboardingStep.allCases {
            guard stepIds.contains(step.rawValue), seen.insert(step.rawValue).inserted else { continue }
            ordered.append(step.rawValue)
        }
        return ordered
    }
}
