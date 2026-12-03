import SwiftUI
import UIKit

/// Downloads remote images once and keeps them in memory and on disk.
/// SwiftUI's AsyncImage uses the small default URLCache and downloads again whenever a
/// row reappears; this is used for chore submission photos, which can be several MB.
@MainActor
final class RemoteImageCache {
    static let shared = RemoteImageCache()

    private let memory = NSCache<NSURL, UIImage>()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private let session: URLSession

    private init() {
        memory.countLimit = 100
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(
            memoryCapacity: 50 * 1024 * 1024,
            diskCapacity: 300 * 1024 * 1024,
            directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("RemoteImageCache", isDirectory: true)
        )
        // Use a cached copy whenever there is one. Each submission photo has its own
        // path and never changes, so a cached copy is always correct.
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: configuration)
    }

    func cachedImage(for url: URL) -> UIImage? {
        memory.object(forKey: url as NSURL)
    }

    func image(for url: URL) async -> UIImage? {
        if let cached = cachedImage(for: url) { return cached }
        // Views asking for the same photo at the same time share one download.
        if let existing = inFlight[url] { return await existing.value }

        let session = self.session
        let task = Task<UIImage?, Never> {
            guard let (data, response) = try? await session.data(from: url),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return nil
            }
            return await Self.decode(data)
        }
        inFlight[url] = task
        let image = await task.value
        inFlight[url] = nil
        if let image {
            memory.setObject(image, forKey: url as NSURL)
        }
        return image
    }

    /// Decodes off the main thread so large photos don't stall scrolling. `@concurrent`
    /// is needed because this project runs nonisolated async functions on the caller's actor.
    @concurrent nonisolated private static func decode(_ data: Data) async -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        return await image.byPreparingForDisplay() ?? image
    }
}

/// Drop-in for `AsyncImage(url:content:placeholder:)` that uses RemoteImageCache, so a
/// photo seen once shows instantly afterwards, including after relaunching the app.
struct CachedAsyncImage<Content: View, Placeholder: View>: View {
    let url: URL?
    @ViewBuilder var content: (Image) -> Content
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?

    init(
        url: URL?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.content = content
        self.placeholder = placeholder
        // Show a photo that is already in memory on the first frame, without a spinner.
        _image = State(initialValue: url.flatMap { RemoteImageCache.shared.cachedImage(for: $0) })
    }

    var body: some View {
        Group {
            if let image {
                content(Image(uiImage: image))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            if let cached = RemoteImageCache.shared.cachedImage(for: url) {
                image = cached
                return
            }
            image = nil
            image = await RemoteImageCache.shared.image(for: url)
        }
    }
}
