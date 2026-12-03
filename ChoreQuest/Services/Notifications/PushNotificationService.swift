import Foundation
#if canImport(UIKit)
import UIKit
import UserNotifications
#endif

final class PushNotificationService: NSObject {
    static let shared = PushNotificationService()

    private let authService: AuthService
    private let firestoreService: FirestoreService
    private let userDefaults: UserDefaults
    private let tokenDefaultsKey = "PushNotificationService.apnsTokens.current"
    private let legacyTokenDefaultsKey = "PushNotificationService.apnsToken"

    init(
        authService: AuthService = AuthServiceFactory.make(),
        firestoreService: FirestoreService = FirestoreServiceFactory.make(),
        userDefaults: UserDefaults = .standard
    ) {
        self.authService = authService
        self.firestoreService = firestoreService
        self.userDefaults = userDefaults
    }

    /// Whether the user has answered the iOS notification prompt, and how.
    enum Permission: Equatable {
        case notDetermined
        case allowed
        case denied
    }

    /// Reads the current permission without showing any prompt.
    func currentPermission() async -> Permission {
        #if canImport(UIKit)
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        switch status {
        case .authorized, .provisional, .ephemeral:
            return .allowed
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
        #else
        return .denied
        #endif
    }

    /// Ask for permission and register with APNs. Safe to call repeatedly: iOS shows its
    /// prompt only while the permission is undetermined. Call this only after the user has
    /// chosen to turn notifications on (see NotificationPrimerView), or when permission is
    /// already granted. `completion` runs on the main queue with whether notifications are allowed.
    func requestPermissionAndRegister(completion: ((Bool) -> Void)? = nil) {
        #if canImport(UIKit)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, error in
            if let error {
                NSLog("Push permission error: \(error.localizedDescription)")
                DispatchQueue.main.async { completion?(false) }
                return
            }
            guard granted else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            DispatchQueue.main.async {
                UIApplication.shared.registerForRemoteNotifications()
                // Ensure delegate is set for foreground presentation (UIKit access must be on main).
                UNUserNotificationCenter.current().delegate = UIApplication.shared.delegate as? UNUserNotificationCenterDelegate
                completion?(true)
            }
            // If we already have a token cached, try saving it again to associate with the current user.
            if let token = self?.cachedToken {
                Task { await self?.saveDeviceToken(token) }
            }
        }
        #else
        completion?(false)
        #endif
    }

    func handleDeviceToken(_ deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        userDefaults.set(token, forKey: tokenDefaultsKey)
        userDefaults.removeObject(forKey: legacyTokenDefaultsKey)
        Task { await saveDeviceToken(token) }
    }

    @discardableResult
    func saveDeviceToken(_ token: String) async -> Bool {
        guard let userId = authService.currentUser?.id else {
            userDefaults.set(token, forKey: tokenDefaultsKey)
            userDefaults.removeObject(forKey: legacyTokenDefaultsKey)
            return false
        }
        do {
            try await firestoreService.addAPNSToken(token, forUserId: userId)
            userDefaults.set(token, forKey: tokenDefaultsKey)
            userDefaults.removeObject(forKey: legacyTokenDefaultsKey)
            return true
        } catch {
            NSLog("Failed to save APNs token: \(error.localizedDescription)")
            return false
        }
    }

    func removeCurrentToken(forUserId explicitUserId: String? = nil) async {
        guard let token = cachedToken else { return }
        let userId = explicitUserId ?? authService.currentUser?.id
        guard let userId else { return }
        do {
            try await firestoreService.removeAPNSToken(token, forUserId: userId)
        } catch {
            NSLog("Failed to remove APNs token: \(error.localizedDescription)")
        }
    }

    private var cachedToken: String? {
        currentCachedToken ?? userDefaults.string(forKey: legacyTokenDefaultsKey)
    }

    private var currentCachedToken: String? {
        userDefaults.string(forKey: tokenDefaultsKey)
    }
}
