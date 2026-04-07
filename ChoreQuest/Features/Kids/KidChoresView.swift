import SwiftUI
import Combine
#if canImport(UIKit)
import UIKit
#endif

struct KidChoresView: View {
    @EnvironmentObject private var session: AppSessionViewModel
    @EnvironmentObject private var choresVM: ChoresViewModel
    @EnvironmentObject private var familyVM: FamilyViewModel

    @State private var uploadingChoreId: UUID?
    @State private var errorMessage: String?
    @State private var isPresentingFeedback = false
    @State private var isPresentingSettings = false
    @State private var showsFeedbackConfirmation = false
    @State private var submittedChoreIDs: Set<UUID> = []
    @State private var isRefreshingSubmissions = false

    private let submissionsRefresh = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    var body: some View {
        AppScreen {
            choresContent
        }
        .overlay(alignment: .top) {
            if showsFeedbackConfirmation {
                feedbackConfirmationToast
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .padding()
                    .zIndex(1)
            }
        }
        .alert("Error", isPresented: isErrorPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "Unknown error")
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                    Button {
                        // TODO: Show stars wallet
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "star.circle.fill")
                                .imageScale(.large)
                            Text("\(currentKidStars)")
                                .monospacedDigit()
                        }
                        .foregroundStyle(Color.yellow)
                    }
                    .accessibilityLabel("Stars \(currentKidStars)")
                }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { isPresentingFeedback = true } label: {
                    Image(systemName: "bubble.left")
                }
                .accessibilityLabel("Send Feedback")

                Button { isPresentingSettings = true } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
        }
        .sheet(isPresented: $isPresentingFeedback) {
            FeedbackSheet {
                presentFeedbackConfirmation()
            }
            .environmentObject(session)
        }
        .sheet(isPresented: $isPresentingSettings) {
            SettingsView()
        }
        .onReceive(submissionsRefresh) { _ in
            Task { await refreshSubmitted() }
        }
        .task {
            await session.preloadBonusValues()
            await refreshSubmitted()
        }
        .refreshable {
            #if canImport(UIKit)
            await MainActor.run {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            #endif
            await session.refreshFamilyFromServer()
            await session.preloadBonusValues(forceRefresh: true)
            await refreshSubmitted()
            #if canImport(UIKit)
            await MainActor.run {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
            #endif
        }
    }
}

private extension KidChoresView {
    func isSubmissionOpen(for chore: Chore, dueDate: Date, on date: Date = Date()) -> Bool {
        if chore.paused { return false }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: date)
        switch chore.frequency {
        case .once:
            return true
        case .daily:
            return calendar.isDate(calendar.startOfDay(for: dueDate), inSameDayAs: today)
        case .weekly:
            let choreWeekStart = startOfWeekSunday(for: dueDate, calendar: calendar)
            let todayWeekStart = startOfWeekSunday(for: today, calendar: calendar)
            return choreWeekStart == todayWeekStart
        case .monthly:
            let choreComps = calendar.dateComponents([.year, .month], from: dueDate)
            let todayComps = calendar.dateComponents([.year, .month], from: today)
            return choreComps.year == todayComps.year && choreComps.month == todayComps.month
        }
    }

    func startOfWeekSunday(for date: Date, calendar: Calendar) -> Date {
        let weekday = calendar.component(.weekday, from: date) // 1 = Sunday
        let daysSinceSunday = weekday - 1
        return calendar.date(byAdding: .day, value: -daysSinceSunday, to: calendar.startOfDay(for: date)) ?? calendar.startOfDay(for: date)
    }

    @ViewBuilder
    var choresContent: some View {
        if assignedChores.isEmpty {
            emptyStateCard
        } else {
            choresCard
        }
    }

    var emptyStateCard: some View {
        ContentUnavailableView(
            "No chores assigned",
            systemImage: "checkmark.circle",
            description: Text("Your parent hasn't assigned chores yet.")
        )
        .frame(maxWidth: .infinity)
        .appCardStyle()
    }

    var choresCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.section) {
            AppSectionHeader(title: "My Chores")
            ForEach(assignedChores) { assignment in
                let canSubmit = isSubmissionOpen(for: assignment.chore, dueDate: assignment.dueDate)
                KidChoreRow(
                    chore: assignment.chore,
                    dueDate: assignment.dueDate,
                    isSubmitting: uploadingChoreId == assignment.chore.id,
                    isSubmitted: submittedChoreIDs.contains(assignment.chore.id),
                    canSubmit: canSubmit,
                    bonusLabel: bonusLabel(for: assignment.chore, dueDate: assignment.dueDate, canSubmit: canSubmit)
                ) { data in
                    Task { await submit(chore: assignment.chore, with: data) }
                }
            }
        }
        .appCardStyle()
    }

    var assignedChores: [KidAssignedChore] {
        guard let kidId = session.profile?.id else { return [] }
        return choresVM.chores.compactMap { chore in
            guard !chore.paused, let dueDate = chore.dueDate(for: kidId) else { return nil }
            return KidAssignedChore(chore: chore, dueDate: dueDate)
        }
    }

    var currentKidStars: Int {
        guard let kidId = session.profile?.id else { return 0 }
        return familyVM.kids.first(where: { $0.id == kidId })?.stars ?? 0
    }

    var isErrorPresented: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    var feedbackConfirmationToast: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text("Feedback sent")
                .font(.headline)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.thinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(radius: 4)
    }

    func bonusLabel(for chore: Chore, dueDate: Date, canSubmit: Bool, on date: Date = Date()) -> String? {
        let bonusValues = session.choreBonusValues
        guard bonusValues.isEligible(chore.frequency), bonusValues.maxBonusStars > 0 else {
            return nil
        }

        guard canSubmit else { return nil }

        let bonus = bonusValues.bonusStars(
            for: chore.frequency,
            dueDate: dueDate,
            submissionDate: date
        )
        return bonus > 0 ? "+\(bonus)" : nil
    }

    func refreshSubmitted() async {
        var shouldSkip = false
        await MainActor.run {
            if self.isRefreshingSubmissions {
                shouldSkip = true
            } else {
                self.isRefreshingSubmissions = true
            }
        }
        if shouldSkip { return }

        guard let kidUid = session.profile?.id else {
            await MainActor.run { self.isRefreshingSubmissions = false }
            return
        }
        let submissions = await session.fetchSubmissions()
        let ids: [UUID] = submissions
            .filter { $0.type == .chore && $0.kidUid == kidUid && $0.status == .pending }
            .compactMap { $0.choreId }
        await MainActor.run {
            self.submittedChoreIDs = Set(ids)
            self.isRefreshingSubmissions = false
        }
    }

    func submit(chore: Chore, with photoData: Data) async {
        guard let profile = session.profile, profile.familyId != nil else { return }
        await MainActor.run { self.uploadingChoreId = chore.id }
        await session.submitChoreEvidence(chore: chore, photoData: photoData)
        _ = await MainActor.run { self.submittedChoreIDs.insert(chore.id) }
        await refreshSubmitted()
        await MainActor.run {
            self.uploadingChoreId = nil
        }
    }

    func presentFeedbackConfirmation() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
            showsFeedbackConfirmation = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            withAnimation(.easeInOut(duration: 0.25)) {
                showsFeedbackConfirmation = false
            }
        }
    }
}

private struct KidAssignedChore: Identifiable {
    let chore: Chore
    let dueDate: Date

    var id: UUID { chore.id }
}

private struct KidChoreRow: View {
    let chore: Chore
    let dueDate: Date
    let isSubmitting: Bool
    let isSubmitted: Bool
    let canSubmit: Bool
    let bonusLabel: String?
    let onSubmit: (Data) -> Void

    @State private var isPresentingSourcePicker = false
    @State private var selectedSource: KidChoreImageSource?
    @State private var sourceErrorMessage: String?

    private var buttonTitle: String {
        if isSubmitted { return "Submitted" }
        if isSubmitting { return "Submitting..." }
        return "Submit"
    }

    private var rowBackground: Color { AppColors.rowAccent }

    private func startOfWeekSunday(for date: Date, calendar: Calendar) -> Date {
        let weekday = calendar.component(.weekday, from: date) // 1 = Sunday
        let daysSinceSunday = weekday - 1
        return calendar.date(byAdding: .day, value: -daysSinceSunday, to: calendar.startOfDay(for: date)) ?? calendar.startOfDay(for: date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(chore.icon.isEmpty ? "🧩" : chore.icon)
                    .font(.title3)
                Text(chore.name)
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 8)

            metaLine

            rewardLine

            Button {
                isPresentingSourcePicker = true
            } label: {
                Text(buttonTitle)
                    .bold()
                    .frame(maxWidth: .infinity)
            }
            .confirmationDialog("Photo Source", isPresented: $isPresentingSourcePicker, titleVisibility: .hidden) {
                Button("Take Picture") {
                    openPicker(for: .camera)
                }
                Button("Choose From Library") {
                    openPicker(for: .photoLibrary)
                }
                Button("Cancel", role: .cancel) {}
            }
            .buttonStyle(.borderedProminent)
            .disabled(isSubmitted || isSubmitting || !canSubmit)
            .padding(.horizontal, 8)
        }
        .appRowBackground(color: rowBackground)
        .opacity(chore.paused ? 0.6 : 1.0)
        .contentShape(Rectangle())
        .fullScreenCover(item: $selectedSource) { source in
            ChoreImagePicker(
                source: source,
                onImagePicked: { image in
                    selectedSource = nil
                    guard let data = image.jpegData(compressionQuality: 0.85) ?? image.pngData() else {
                        sourceErrorMessage = "Could not read selected photo."
                        return
                    }
                    onSubmit(data)
                },
                onCancel: {
                    selectedSource = nil
                }
            )
        }
        .alert("Error", isPresented: isSourceErrorPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(sourceErrorMessage ?? "Unknown error")
        }
        #if os(iOS)
        .hoverEffect(.lift)
        #endif
    }

    private var isSourceErrorPresented: Binding<Bool> {
        Binding(
            get: { sourceErrorMessage != nil },
            set: { if !$0 { sourceErrorMessage = nil } }
        )
    }

    private func openPicker(for source: KidChoreImageSource) {
        #if canImport(UIKit)
        if source == .camera && !UIImagePickerController.isSourceTypeAvailable(.camera) {
            sourceErrorMessage = "Camera is not available on this device."
            return
        }
        #endif
        selectedSource = source
    }

    private var metaLine: some View {
        let dateText = dueDate.formatted(.dateTime.month(.abbreviated).day().year())
        let calendar = Calendar.current
        let isOverdue = calendar.startOfDay(for: dueDate) < calendar.startOfDay(for: Date())
        let isDueToday = calendar.isDateInToday(dueDate)
        let isDueSoon = isOverdue || isDueToday

        return HStack(spacing: 10) {
            Label(dateText, systemImage: "calendar")
                .foregroundStyle(isDueSoon ? Color.red : .secondary)
            Divider().frame(height: 12)
            if chore.paused {
                Divider().frame(height: 12)
                Label("Paused", systemImage: "pause.circle")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 8)
    }

    private var rewardLine: some View {
        HStack(spacing: 12) {
            Label("+\(chore.rewardStars)", systemImage: "star.circle")
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.green.opacity(0.25)))

            if let bonusLabel {
                Divider().frame(height: 12)

                Label(bonusLabel, systemImage: "sparkles")
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.yellow.opacity(0.25)))
            }

            Divider().frame(height: 12)

            Label("-\(chore.punishmentStars)", systemImage: "exclamationmark.triangle")
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.orange.opacity(0.25)))
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
    }
}

private enum KidChoreImageSource: String, Identifiable {
    case camera
    case photoLibrary

    var id: String { rawValue }
}

#if canImport(UIKit)
private struct ChoreImagePicker: UIViewControllerRepresentable {
    let source: KidChoreImageSource
    let onImagePicked: (UIImage) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.delegate = context.coordinator
        picker.allowsEditing = false
        picker.modalPresentationStyle = .fullScreen
        picker.sourceType = source == .camera ? .camera : .photoLibrary
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        private let parent: ChoreImagePicker

        init(parent: ChoreImagePicker) {
            self.parent = parent
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onCancel()
            picker.dismiss(animated: true)
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            guard let image = (info[.editedImage] ?? info[.originalImage]) as? UIImage else {
                picker.dismiss(animated: true)
                return
            }
            parent.onImagePicked(image)
            picker.dismiss(animated: true)
        }
    }
}
#endif

#if DEBUG
#Preview("Kid Chores") {
    let session = AppSessionViewModel.previewKidSession()
    var chores = Chore.previewList
    if !chores.isEmpty {
        chores[0].setAssignedUserIds(["kid-preview"])
        chores[0].paused = false
        // Ensure due date is today or later so it shows clearly
        if chores[0].dueDate < Date() {
            chores[0].resetAllDueDates(to: Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date())
        }
    }
    let choresVM = ChoresViewModel(chores: chores, availableKids: [Kid(id: "kid-preview", name: "Kenny Kid")]) 
    let familyVM = FamilyViewModel(kids: [Kid(id: "kid-preview", name: "Kenny Kid", stars: 12)])
    return NavigationStack { KidChoresView() }
        .environmentObject(session)
        .environmentObject(choresVM)
        .environmentObject(familyVM)
}
#endif
