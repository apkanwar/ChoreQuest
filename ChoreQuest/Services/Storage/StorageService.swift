import Foundation

enum StorageError: LocalizedError {
    case notConfigured
    case unknown

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Firebase Storage is not configured. Install FirebaseStorage via Swift Package Manager."
        case .unknown:
            return "An unknown storage error occurred."
        }
    }
}

protocol StorageService {
    func upload(data: Data, to path: String, contentType: String?) async throws -> URL
    func delete(path: String) async throws
    /// Downloads a file through the Storage SDK, so the Storage security rules decide
    /// who may read it (unlike a download URL, which works for anyone who has it).
    func data(at path: String, maxSize: Int64) async throws -> Data
}

extension StorageService {
    func data(at path: String, maxSize: Int64) async throws -> Data {
        throw StorageError.notConfigured
    }
}

struct StorageServiceFactory {
    static func make() -> StorageService {
        #if canImport(FirebaseStorage)
        FirebaseStorageService()
        #else
        MockStorageService()
        #endif
    }
}

#if canImport(FirebaseStorage)
import FirebaseStorage

struct FirebaseStorageService: StorageService {
    private let storage = Storage.storage()

    func upload(data: Data, to path: String, contentType: String?) async throws -> URL {
        let reference = storage.reference(withPath: path)
        let metadata = StorageMetadata()
        if let contentType { metadata.contentType = contentType }
        // Each upload goes to its own path and is never changed, so devices may keep it.
        metadata.cacheControl = "private, max-age=31536000, immutable"
        _ = try await reference.putDataAsync(data, metadata: metadata)
        return try await reference.downloadURL()
    }

    func data(at path: String, maxSize: Int64) async throws -> Data {
        try await storage.reference(withPath: path).data(maxSize: maxSize)
    }

    func delete(path: String) async throws {
        let reference = storage.reference(withPath: path)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            reference.delete { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }
}
#else

struct FirebaseStorageService: StorageService {
    func upload(data: Data, to path: String, contentType: String?) async throws -> URL {
        throw StorageError.notConfigured
    }

    func delete(path: String) async throws {
        throw StorageError.notConfigured
    }
}

#endif

// Debug builds only (previews and unit tests).
#if DEBUG
struct MockStorageService: StorageService {
    func upload(data: Data, to path: String, contentType: String?) async throws -> URL {
        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: tempURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: tempURL)
        return tempURL
    }

    func delete(path: String) async throws {
        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(path)
        try? FileManager.default.removeItem(at: tempURL)
    }

    func data(at path: String, maxSize: Int64) async throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(path))
    }
}
#endif
