//
//  ChoreQuestApp.swift
//  ChoreQuest
//
//  Created by Atinderpaul Kanwar on 2025-09-25.
//

import SwiftUI
#if canImport(FirebaseCore)
import FirebaseCore
#endif
#if canImport(UIKit)
import UIKit
import UserNotifications
#endif
#if canImport(StripePaymentSheet)
import StripePaymentSheet
#endif

@main
struct ChoreQuestApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var inAppBrowser = InAppBrowserCoordinator()

    /// True while Xcode's unit tests run inside this app. The tests use mock services, so the
    /// real app UI (which signs in and reads the production Firebase project) isn't started.
    /// UI tests launch the app as a separate process without this variable, so they're unaffected.
    private static let isRunningUnitTests =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    
    init() {
        configureFirebase()
    }

    var body: some Scene {
        WindowGroup {
            if Self.isRunningUnitTests {
                Color.clear
            } else {
                appContent
            }
        }
    }

    private var appContent: some View {
        ContentView()
            .preferredColorScheme(.light)
            .environment(
                \.openURL,
                OpenURLAction { url in
                    inAppBrowser.open(url)
                }
            )
            .onOpenURL { url in
#if canImport(StripePaymentSheet)
                _ = StripeAPI.handleURLCallback(with: url)
#endif
            }
        #if canImport(UIKit) && canImport(SafariServices)
            .sheet(item: $inAppBrowser.presentedLink) { link in
                InAppBrowserView(url: link.url)
                    .ignoresSafeArea()
            }
        #endif
    }
}

private extension ChoreQuestApp {
    func configureFirebase() {
        #if canImport(FirebaseCore)
        if FirebaseApp.app() == nil {
            FirebaseApp.configure()
        }
        #else
        // Firebase dependencies not installed in this build configuration.
        #endif
    }
}

#if canImport(UIKit)
class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // The default shared cache (512 KB memory / 10 MB disk) is too small to keep
        // remote images such as gift card logos, so AsyncImage downloaded them repeatedly.
        URLCache.shared = URLCache(memoryCapacity: 20 * 1024 * 1024, diskCapacity: 200 * 1024 * 1024)
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushNotificationService.shared.handleDeviceToken(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NSLog("APNs registration failed: \(error.localizedDescription)")
    }

    // Show banners/sounds when app is in foreground.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}
#endif
