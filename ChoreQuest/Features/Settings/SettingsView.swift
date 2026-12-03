import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var session: AppSessionViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var displayNameDraft: String = ""
    @State private var familyNameDraft: String = ""
    @State private var showToast: Bool = false
    @State private var toastMessage: String = ""
    
    @State private var showLeaveAlert = false
    @State private var leaveWarningMessage = ""
    @State private var showDeleteAccountAlert = false
    @State private var deleteWarningMessage = ""

    var body: some View {
        NavigationStack {
            Form {
                accountSection
                familySection
                if session.currentFamily != nil && session.profile?.role == .parent {
                    vacationSection
                }
                if session.currentFamily != nil {
                    notificationsSection
                }
                aboutSection
                actionsSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(session.isProcessing)
            .onAppear { syncDrafts() }
            .task { await session.refreshNotificationPermission() }
            .onChange(of: scenePhase) { _, phase in
                // Pick up a change made in iOS Settings when the user comes back.
                if phase == .active {
                    Task { await session.refreshNotificationPermission() }
                }
            }
            .onChange(of: session.profile) { _, _ in
                syncDrafts()
            }
            .onChange(of: session.currentFamily) { _, _ in
                syncDrafts()
            }
            .onChange(of: session.state) { _, newState in
                switch newState {
                case .parent, .kid:
                    break
                default:
                    dismiss()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: dismiss.callAsFunction) {
                        ToolbarDismissXmark()
                    }
                    .accessibilityLabel("Close")
                }
                if hasUnsavedChanges {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(action: performSave) {
                            ToolbarConfirmationCheckmark()
                        }
                        .tint(Color.blue)
                        .buttonStyle(.glassProminent)
                        .accessibilityLabel("Save")
                    }
                }
            }
            .overlay(alignment: .top) {
                if showToast {
                    toastView
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .padding()
                }
            }
            .overlay {
                if session.isProcessing {
                    ZStack {
                        Color.black.opacity(0.2)
                            .ignoresSafeArea()
                        ProgressView("Processing...")
                            .progressViewStyle(.circular)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 16)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(.thinMaterial)
                            )
                    }
                }
            }
            .alert("Leave family?", isPresented: $showLeaveAlert) {
                Button("Cancel", role: .cancel) {}
                Button("Leave", role: .destructive) {
                    session.leaveCurrentFamily()
                }
            } message: {
                Text(leaveWarningMessage)
            }
            .alert("Delete account?", isPresented: $showDeleteAccountAlert) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) {
                    session.deleteAccount()
                }
            } message: {
                Text(deleteWarningMessage)
            }
        }
    }

}

private extension SettingsView {
    var accountSection: some View {
        Section("Account") {
            if session.profile != nil {
                LabeledContent("Name") {
                    TextField("Display name", text: $displayNameDraft)
                        .textInputAutocapitalization(.words)
                        .multilineTextAlignment(.trailing)
                }
                if let email = session.userEmail {
                    LabeledContent("Email") {
                        Text(email)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    var familySection: some View {
        Section("Family") {
            if let family = session.currentFamily {
                LabeledContent("Family Name") {
                    if session.profile?.role == .parent {
                        TextField("Family name", text: $familyNameDraft)
                            .textInputAutocapitalization(.words)
                            .multilineTextAlignment(.trailing)
                    } else {
                        Text(family.name)
                    }
                }
                Button(role: .destructive) {
                    leaveFamilyTapped()
                } label: {
                    Text("Leave Current Family")
                }
                if session.profile?.role == .parent {
                    Label("If this family is deleted, all wallet funds will be lost.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } else {
                Text("You aren’t part of a family yet.")
                    .foregroundStyle(.secondary)
            }
        }
    }
    
    var vacationSection: some View {
        Section("Vacation") {
            Toggle(isOn: Binding(
                get: { session.allChoresPaused },
                set: { newValue in session.setAllChoresPaused(newValue) }
            )) {
                if session.allChoresPaused {
                    Label("Pause All Chores", systemImage: "pause.circle")
                        .accessibilityLabel("Pause All Chores")
                } else {
                    Label("Pause All Chores", systemImage: "pause.circle")
                }
            }
        }
    }
    
    var notificationsSection: some View {
        Section {
            switch session.notificationPermission {
            case .allowed:
                LabeledContent("Notifications", value: "On")
                Button("Manage in iOS Settings", action: openNotificationSettings)
            case .denied:
                LabeledContent("Notifications", value: "Off")
                Button("Turn On in iOS Settings", action: openNotificationSettings)
            case .notDetermined:
                Button("Turn On Notifications") {
                    session.requestNotificationPermission()
                }
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text(session.profile?.role == .kid
                 ? "Get notified when a parent reviews your chores."
                 : "Get notified when your kids send in chores for review.")
        }
    }

    func openNotificationSettings() {
        // Uses UIApplication directly: this app's openURL action opens web links in an in-app browser.
        guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    var aboutSection: some View {
        Section("About") {
            NavigationLink {
                AboutView()
            } label: {
                Label("About", systemImage: "info.circle")
            }
            NavigationLink {
                AcknowledgementsView()
            } label: {
                Label("Acknowledgements", systemImage: "heart.text.square")
            }
            Link(destination: LegalLinks.privacyPolicy) {
                Label("Privacy Policy", systemImage: "hand.raised")
            }
            if let termsOfUse = LegalLinks.termsOfUse {
                Link(destination: termsOfUse) {
                    Label("Terms of Use", systemImage: "doc.text")
                }
            }
            if let mailURL = LegalLinks.supportMailURL {
                Link(destination: mailURL) {
                    Label("Contact Support", systemImage: "envelope")
                }
            }
        }
    }

    var actionsSection: some View {
        Section {
            Button(role: .destructive, action: session.signOut) {
                Text("Log Out")
            }
            Button(role: .destructive) {
                deleteAccountTapped()
            } label: {
                Text("Delete Account")
            }
        }
    }
}

private extension SettingsView {
    var hasUnsavedChanges: Bool {
        let nameChanged: Bool = {
            guard let profile = session.profile else { return false }
            return displayNameDraft.trimmingCharacters(in: .whitespacesAndNewlines) != profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        }()
        let familyChanged: Bool = {
            guard let family = session.currentFamily else { return false }
            return familyNameDraft.trimmingCharacters(in: .whitespacesAndNewlines) != family.name.trimmingCharacters(in: .whitespacesAndNewlines)
        }()
        return nameChanged || familyChanged
    }

    func syncDrafts() {
        if let profile = session.profile {
            if displayNameDraft.isEmpty || displayNameDraft == "" || displayNameDraft == profile.displayName {
                displayNameDraft = profile.displayName
            }
        }
        if let family = session.currentFamily {
            if familyNameDraft.isEmpty || familyNameDraft == "" || familyNameDraft == family.name {
                familyNameDraft = family.name
            }
        }
    }

    func performSave() {
        var didRequestSave = false

        let trimmedDisplay = displayNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let profile = session.profile, trimmedDisplay != profile.displayName {
            session.updateDisplayName(trimmedDisplay)
            didRequestSave = true
        }
        let trimmedFamily = familyNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let family = session.currentFamily, trimmedFamily != family.name, session.profile?.role == .parent {
            session.updateFamilyName(trimmedFamily)
            didRequestSave = true
        }
        if didRequestSave {
            showConfirmation("Saved")
        }
    }

    var toastView: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(toastMessage)
                .font(.headline)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.thinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(radius: 4)
    }

    func showConfirmation(_ message: String) {
        toastMessage = message
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
            showToast = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            withAnimation(.easeInOut(duration: 0.25)) {
                showToast = false
            }
        }
    }

    func leaveFamilyTapped() {
        // Build warning message based on role
        var message = "Leaving this family will remove you from all associated data."
        if session.profile?.role == .parent {
            message += " If you are the only parent in this family, the family will be deleted and all remaining wallet funds will be lost."
        }
        leaveWarningMessage = message
        showLeaveAlert = true
    }

    func deleteAccountTapped() {
        var message = "Deleting your account permanently removes your profile and sign-in access."
        if session.profile?.role == .parent {
            message += " If you are the last parent in this family, the family will be deleted and all remaining wallet funds will be lost."
        } else if session.currentFamily != nil {
            message += " You will be removed from your family, assignments, and submissions tied to your account."
        }
        message += " This can't be undone."
        deleteWarningMessage = message
        showDeleteAccountAlert = true
    }
}

#if DEBUG
#Preview("Settings – Parent") {
    let session = AppSessionViewModel.previewParentSession(familyName: "Williams")
    return SettingsView()
        .environmentObject(session)
}

#Preview("Settings – Kid") {
    let session = AppSessionViewModel.previewKidSession(familyName: "Williams")
    return SettingsView()
        .environmentObject(session)
}
#endif
