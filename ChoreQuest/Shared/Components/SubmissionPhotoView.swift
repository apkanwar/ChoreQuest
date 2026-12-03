import CryptoKit
import SwiftUI
import UIKit

/// Loads chore submission photos once and keeps them in memory and on disk.
///
/// Photos are fetched by storage path through the Storage SDK, so the Storage rules
/// (members of that family only) decide who can see them. Photos uploaded before that
/// change may only have a download URL, which is used as a fallback.
@MainActor
final class RemoteImageCache {
    static let shared = RemoteImageCache()

    /// Largest photo accepted. New uploads are about 0.2–0.4 MB; older ones can be 3–8 MB.
    private static let maxPhotoBytes: Int64 = 20 * 1024 * 1024

    private let memory = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let session: URLSession
    private let diskDirectory: URL?
    private lazy var storageService: StorageService = StorageServiceFactory.make()

    private init() {
        memory.countLimit = 100
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        diskDirectory = caches?.appendingPathComponent("SubmissionPhotos", isDirectory: true)
        if let diskDirectory {
            try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
        }

        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(
            memoryCapacity: 20 * 1024 * 1024,
            diskCapacity: 300 * 1024 * 1024,
            directory: caches?.appendingPathComponent("RemoteImageCache", isDirectory: true)
        )
        // Each photo has its own path and never changes, so a cached copy is always correct.
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: configuration)
    }

    func cachedImage(for photo: SubmissionPhoto) -> UIImage? {
        memory.object(forKey: photo.id as NSString)
    }

    func image(for photo: SubmissionPhoto) async -> UIImage? {
        let key = photo.id
        if let cached = memory.object(forKey: key as NSString) { return cached }
        // Views asking for the same photo at the same time share one download.
        if let existing = inFlight[key] { return await existing.value }

        let task = Task<UIImage?, Never> { await self.load(photo) }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image {
            memory.setObject(image, forKey: key as NSString)
        }
        return image
    }

    private func load(_ photo: SubmissionPhoto) async -> UIImage? {
        if let path = photo.storagePath {
            let file = diskFile(for: path)
            if let file, let data = await Self.read(file), let image = await Self.decode(data) {
                return image
            }
            if let data = try? await storageService.data(at: path, maxSize: Self.maxPhotoBytes),
               let image = await Self.decode(data) {
                if let file { await Self.write(data, to: file) }
                return image
            }
        }
        if let url = photo.legacyURL,
           let (data, response) = try? await session.data(from: url),
           let http = response as? HTTPURLResponse,
           (200..<300).contains(http.statusCode) {
            return await Self.decode(data)
        }
        return nil
    }

    private func diskFile(for path: String) -> URL? {
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return diskDirectory?.appendingPathComponent(digest + ".jpg")
    }

    // `@concurrent` keeps file I/O and decoding off the main thread; this project runs
    // plain nonisolated async functions on the caller's actor.
    @concurrent nonisolated private static func read(_ file: URL) async -> Data? {
        try? Data(contentsOf: file)
    }

    @concurrent nonisolated private static func write(_ data: Data, to file: URL) async {
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    @concurrent nonisolated private static func decode(_ data: Data) async -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        return await image.byPreparingForDisplay() ?? image
    }
}

/// Shows a chore submission photo, using RemoteImageCache. A photo seen once shows
/// instantly afterwards, including after relaunching the app.
struct SubmissionPhotoView<Content: View, Placeholder: View, Failure: View>: View {
    let photo: SubmissionPhoto?
    private let content: (Image) -> Content
    private let placeholder: () -> Placeholder
    private let failure: () -> Failure

    @State private var image: UIImage?
    @State private var didFail = false

    init(
        photo: SubmissionPhoto?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder,
        @ViewBuilder failure: @escaping () -> Failure
    ) {
        self.photo = photo
        self.content = content
        self.placeholder = placeholder
        self.failure = failure
        // Show a photo that is already in memory on the first frame, without a spinner.
        _image = State(initialValue: photo.flatMap { RemoteImageCache.shared.cachedImage(for: $0) })
    }

    var body: some View {
        Group {
            if let image {
                content(Image(uiImage: image))
            } else if didFail || photo == nil {
                failure()
            } else {
                placeholder()
            }
        }
        .task(id: photo) {
            guard let photo else { return }
            if let cached = RemoteImageCache.shared.cachedImage(for: photo) {
                image = cached
                didFail = false
                return
            }
            image = nil
            didFail = false
            let loaded = await RemoteImageCache.shared.image(for: photo)
            image = loaded
            didFail = loaded == nil
        }
    }
}

extension SubmissionPhotoView where Failure == Image {
    /// Shows a photo icon if the photo can't be loaded.
    init(
        photo: SubmissionPhoto?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.init(photo: photo, content: content, placeholder: placeholder) {
            Image(systemName: "photo")
        }
    }
}
