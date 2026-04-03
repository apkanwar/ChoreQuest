import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

private struct FamilyInvitePresentation: Identifiable {
    let role: UserRole
    let code: String

    var id: String { "\(role.rawValue)-\(code)" }

    var title: String {
        switch role {
        case .parent:
            return "Parent Invite"
        case .kid:
            return "Kid Invite"
        }
    }

    var message: String {
        switch role {
        case .parent:
            return "Share this code with the new parent so they can join your family."
        case .kid:
            return "Share this code with the kid so they can join your family."
        }
    }
}

struct FamilyHomeView: View {
    @EnvironmentObject private var viewModel: FamilyViewModel
    @EnvironmentObject private var session: AppSessionViewModel

    @State private var selectedKid: Kid?
    @State private var selectedParent: Parent?
    @State private var isPresentingSettings = false
    @State private var activeInvite: FamilyInvitePresentation?
    @State private var isCreatingInvite = false
    @State private var inviteErrorMessage: String?
    @State private var showToast = false
    @State private var toastMessage = ""

    var body: some View {
        NavigationStack {
            AppScreen(headerTopOffset: 40) {
                VStack(spacing: AppSpacing.section) {
                    KidsCard(kids: viewModel.kids) { kid in
                        selectedKid = kid
                    }
                    ParentsCard(
                        parents: viewModel.parents,
                        editableParentId: (session.profile?.role == .parent ? session.profile?.id : nil)
                    ) { parent in
                        if let me = session.profile, me.role == .parent, me.id == parent.id {
                            selectedParent = parent
                        }
                    }
                }
            }
            .refreshable { await refreshFamily() }
            .overlay(alignment: .top) {
                if session.profile?.role == .parent {
                    inviteHeaderOverlay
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
                if isCreatingInvite || activeInvite != nil {
                    inviteOverlay
                }
            }
            .sheet(item: $selectedKid) { kid in
                EditKidSheet(kid: kid, viewModel: viewModel)
            }
            .sheet(item: $selectedParent) { parent in
                EditParentColorSheet(parent: parent)
                    .environmentObject(session)
            }
            .sheet(isPresented: $isPresentingSettings) {
                FamilySettingsView()
                    .environmentObject(session)
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { isPresentingSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .alert(
                "Unable to Create Invite",
                isPresented: Binding(
                    get: { inviteErrorMessage != nil },
                    set: { if !$0 { inviteErrorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(inviteErrorMessage ?? "Unknown error")
            }
            .onAppear { session.loadFamilyIfNeeded() }
        }
    }
}

private extension FamilyHomeView {
    var inviteHeaderOverlay: some View {
        HStack {
            Spacer()
            Menu {
                Button {
                    Task { await createInvite(for: .kid) }
                } label: {
                    Label("Create Kid Invite", systemImage: "person.2.badge.key")
                }

                Button {
                    Task { await createInvite(for: .parent) }
                } label: {
                    Label("Create Parent Invite", systemImage: "person.badge.key")
                }
            } label: {
                floatingPlusLabel
            }
            .disabled(isCreatingInvite || activeInvite != nil)
            .accessibilityLabel("Add Family Member")
            #if os(iOS)
            .hoverEffect(.lift)
            #endif
        }
        .frame(maxWidth: AppLayout.maxContentWidth)
        .padding(.horizontal, AppSpacing.screenPadding)
        .padding(.vertical, 100)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    @ViewBuilder
    var floatingPlusLabel: some View {
        let base = Image(systemName: "plus")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.black)
            .frame(width: 44, height: 44)

        if #available(iOS 18.0, macOS 15.0, *) {
            if #available(iOS 26.0, *) {
                base.glassEffect(.regular.interactive(), in: .circle)
            } else {
                base
                    .background(
                        Circle()
                            .fill(Color(.systemBackground))
                    )
            }
        } else {
            base
                .background(
                    Circle()
                        .fill(Color(.systemBackground))
                )
        }
    }

    @ViewBuilder
    var inviteOverlay: some View {
        ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()

            if isCreatingInvite {
                ProgressView("Generating invite...")
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(.thinMaterial)
                    )
            } else if let activeInvite {
                inviteModal(for: activeInvite)
            }
        }
    }

    func inviteModal(for invite: FamilyInvitePresentation) -> some View {
        VStack(spacing: 18) {
            VStack(spacing: 8) {
                Text(invite.title)
                    .font(.title3.bold())
                Text(invite.message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Text(invite.code)
                .font(.system(.title2, design: .monospaced).weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
                .textSelection(.enabled)

            HStack(spacing: 12) {
                Button {
                    copyInviteCode(invite.code)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button("Close") {
                    activeInvite = nil
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(.bordered)
            }
        }
        .padding(24)
        .frame(maxWidth: 360)
        .background(
            RoundedRectangle(cornerRadius: AppSpacing.cardCornerRadius, style: .continuous)
                .fill(AppColors.cardBackground)
                .shadow(color: AppColors.cardShadow, radius: 18, y: 10)
                .overlay(
                    RoundedRectangle(cornerRadius: AppSpacing.cardCornerRadius, style: .continuous)
                        .stroke(AppColors.cardBorder, lineWidth: 0.5)
                )
        )
        .padding(24)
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

    @MainActor
    func createInvite(for role: UserRole) async {
        guard let familyId = session.currentFamily?.id else { return }
        activeInvite = nil
        inviteErrorMessage = nil
        isCreatingInvite = true

        do {
            let invite = try await sessionCreateInviteProxy(familyId: familyId, role: role)
            isCreatingInvite = false
            activeInvite = FamilyInvitePresentation(role: role, code: invite.code)
        } catch {
            isCreatingInvite = false
            inviteErrorMessage = error.localizedDescription
        }
    }

    @MainActor
    func copyInviteCode(_ code: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = code
        #endif
        toastMessage = "Copied"
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
            showToast = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            withAnimation(.easeInOut(duration: 0.25)) {
                showToast = false
            }
        }
    }

    func refreshFamily() async {
        session.loadFamilyIfNeeded()
    }
}

#if DEBUG
#Preview("Family Home") {
    let familyVM = FamilyViewModel()
    let choresVM = ChoresViewModel()
    let rewardsVM = RewardsViewModel()
    let session = AppSessionViewModel(
        authService: MockAuthService(),
        firestoreService: MockFirestoreService.shared,
        storageService: MockStorageService(),
        familyViewModel: familyVM,
        choresViewModel: choresVM,
        rewardsViewModel: rewardsVM
    )
    return FamilyHomeView()
        .environmentObject(session)
        .environmentObject(familyVM)
        .environmentObject(choresVM)
        .environmentObject(rewardsVM)
}
#endif
