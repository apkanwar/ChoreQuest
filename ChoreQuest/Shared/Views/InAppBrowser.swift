import SwiftUI
import Combine
#if canImport(UIKit)
import UIKit
#endif
#if canImport(SafariServices)
import SafariServices
#endif

struct InAppBrowserLink: Identifiable, Equatable {
    let url: URL

    var id: String { url.absoluteString }
}

@MainActor
final class InAppBrowserCoordinator: ObservableObject {
    @Published var presentedLink: InAppBrowserLink?

    func open(_ url: URL) -> OpenURLAction.Result {
        guard let scheme = url.scheme?.lowercased() else {
            return .discarded
        }

        if scheme == "http" || scheme == "https" {
            presentedLink = InAppBrowserLink(url: url)
            return .handled
        }

#if canImport(UIKit)
        UIApplication.shared.open(url)
        return .handled
#else
        return .discarded
#endif
    }
}

#if canImport(UIKit) && canImport(SafariServices)
struct InAppBrowserView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        configuration.barCollapsingEnabled = true
        return SFSafariViewController(url: url, configuration: configuration)
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
#endif
