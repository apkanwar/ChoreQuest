import SwiftUI

/// Explains what notifications are for before iOS asks for permission.
/// iOS shows its own prompt only once, so the app asks only after the user taps
/// "Turn On Notifications". "Not Now" keeps the iOS prompt unused for later.
struct NotificationPrimerView: View {
    /// 48 pt at the default text size; follows the user's text size setting.
    @ScaledMetric(relativeTo: .largeTitle) var iconSize: CGFloat = 48

    let role: UserRole?
    var onTurnOn: () -> Void
    var onNotNow: () -> Void

    private var title: String {
        role == .kid ? "Know when you earn stars" : "Know when chores are done"
    }

    private var message: String {
        if role == .kid {
            return "QuestNest can let you know when a parent reviews your chores and when you get new rewards."
        }
        return "QuestNest can let you know when your kids send in chores for you to review, so nothing waits too long."
    }

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "bell.badge.fill")
                .font(.system(size: iconSize))
                .foregroundStyle(.tint)
                .symbolRenderingMode(.hierarchical)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text(title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text("You can change this anytime in Settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 12) {
                Button(action: onTurnOn) {
                    Text("Turn On Notifications")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)

                Button("Not Now", action: onNotNow)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .frame(maxWidth: 420)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.15), radius: 20, y: 8)
        )
        .padding(24)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

#if DEBUG
#Preview("Notification Primer – Parent") {
    ZStack {
        Color.black.opacity(0.3).ignoresSafeArea()
        NotificationPrimerView(role: .parent, onTurnOn: {}, onNotNow: {})
    }
}

#Preview("Notification Primer – Kid") {
    ZStack {
        Color.black.opacity(0.3).ignoresSafeArea()
        NotificationPrimerView(role: .kid, onTurnOn: {}, onNotNow: {})
    }
}
#endif
