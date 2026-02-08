import Foundation

struct FamilyDataSnapshot {
    var family: Family
    var kids: [Kid]
    var parents: [Parent] = []
    var chores: [Chore]
    var rewards: [Reward]
}
