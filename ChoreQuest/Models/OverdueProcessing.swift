import Foundation

enum OverdueProcessingScope: Equatable {
    case family
    case kid(String)

    func includes(_ kidId: String) -> Bool {
        switch self {
        case .family:
            return true
        case let .kid(targetKidId):
            return kidId == targetKidId
        }
    }
}

struct OverdueChoreProcessingSummary: Equatable {
    let didProcessAny: Bool
    let processedCount: Int

    static let empty = OverdueChoreProcessingSummary(
        didProcessAny: false,
        processedCount: 0
    )
}
