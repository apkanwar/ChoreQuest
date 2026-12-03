import Foundation

/// Where to load a chore submission's photo from.
///
/// New submissions only store `storagePath`. The photo is fetched through the Storage SDK,
/// so the Storage rules (family members only) apply. Older submissions also have a
/// `photoURL`: a download link with a token that works for anyone holding it. It is kept
/// only as a fallback so photos uploaded before this change still show.
nonisolated struct SubmissionPhoto: Hashable, Identifiable, Sendable {
    var storagePath: String?
    var legacyURL: URL?

    var id: String { storagePath ?? legacyURL?.absoluteString ?? "" }

    init?(storagePath: String?, legacyURL: String?) {
        let path = storagePath.flatMap { $0.isEmpty ? nil : $0 }
        let url = legacyURL.flatMap { $0.isEmpty ? nil : URL(string: $0) }
        guard path != nil || url != nil else { return nil }
        self.storagePath = path
        self.legacyURL = url
    }

    /// The path the app uploads chore photos to (see AppSessionViewModel.submitChoreEvidence).
    static func storagePath(familyId: String, submissionId: UUID) -> String {
        let id = submissionId.uuidString
        return "families/\(familyId)/submissions/\(id)/evidence-\(id).jpg"
    }
}

extension Submission {
    var photo: SubmissionPhoto? {
        SubmissionPhoto(storagePath: storagePath, legacyURL: photoURL)
    }
}

extension HistoryEntry {
    /// History entries are written by the server and don't carry the storage path, so it is
    /// rebuilt from the submission ID. Only chore entries that had a photo get one.
    func photo(familyId: String?) -> SubmissionPhoto? {
        var path: String?
        if let familyId, let submissionId, photoURL != nil || type == .choreCompleted {
            path = SubmissionPhoto.storagePath(familyId: familyId, submissionId: submissionId)
        }
        return SubmissionPhoto(storagePath: path, legacyURL: photoURL)
    }
}
