import SwiftUI
import PhotosUI
import Combine
#if canImport(UIKit)
import UIKit
#endif

struct KidChoresView: View {
    @EnvironmentObject private var session: AppSessionViewModel
    @EnvironmentObject private var choresVM: ChoresViewModel
    @EnvironmentObject private var familyVM: FamilyViewModel

    @State private var isUploading = false
    @State private var uploadingChoreId: UUID?
    @State private var errorMessage: String?
    @State private var isPresentingNotifications = false
    @State private var isPresentingSettings = false
    @State private var submittedChoreIDs: Set<UUID> = []
    @State private var isRefreshingSubmissions = false
    @State private var isRefreshingWallet = false

    private let submissionsRefresh = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    var body: some View {
        AppScreen {
            choresContent
        }
        .overlay(alignment: .bottom) {
            if isUploading {
                ProgressView("Uploading...")
                    .padding()
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 24)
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
                    guard !isRefreshingWallet else { return }
                    Task {
                        await MainActor.run { isRefreshingWallet = true }
                        await session.refreshFamilyFromServer()
                        await refreshSubmitted()
                        await MainActor.run { isRefreshingWallet = false }
                    }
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
                .disabled(isRefreshingWallet)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { isPresentingNotifications = true } label: {
                    Image(systemName: "bell")
                }
                .accessibilityLabel("Notifications")

                Button { isPresentingSettings = true } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
        }
        .sheet(isPresented: $isPresentingNotifications) {
            NotificationsView()
        }
        .sheet(isPresented: $isPresentingSettings) {
            SettingsView()
        }
        .onReceive(submissionsRefresh) { _ in
            Task { await refreshSubmitted() }
        }
        .task { await refreshSubmitted() }
        .refreshable {
            #if canImport(UIKit)
            await MainActor.run {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            #endif
            await session.refreshFamilyFromServer()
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
    func isSubmissionOpen(for chore: Chore, on date: Date = Date()) -> Bool {
        if chore.paused { return false }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: date)
        switch chore.frequency {
        case .once:
            return true
        case .daily:
            return calendar.isDate(calendar.startOfDay(for: chore.dueDate), inSameDayAs: today)
        case .weekly:
            let choreWeekStart = startOfWeekSunday(for: chore.dueDate, calendar: calendar)
            let todayWeekStart = startOfWeekSunday(for: today, calendar: calendar)
            return choreWeekStart == todayWeekStart
        case .monthly:
            let choreComps = calendar.dateComponents([.year, .month], from: chore.dueDate)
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
            ForEach(assignedChores) { chore in
                KidChoreRow(
                    chore: chore,
                    isUploading: isUploading,
                    isSubmitting: uploadingChoreId == chore.id,
                    isSubmitted: submittedChoreIDs.contains(chore.id),
                    canSubmit: isSubmissionOpen(for: chore)
                ) { item in
                    Task { await submit(chore: chore, with: item) }
                }
            }
        }
        .appCardStyle()
    }

    var kidName: String {
        (session.profile?.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var assignedChores: [Chore] {
        choresVM.chores.filter { chore in
            let target = kidName.lowercased()
            let isAssigned = chore.assignedTo.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.contains(target)
            return isAssigned && !chore.paused
        }
    }

    var currentKidStars: Int {
        guard let name = session.profile?.displayName else { return 0 }
        return familyVM.kids.first(where: { $0.name == name })?.coins ?? 0
    }

    var isErrorPresented: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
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

    func submit(chore: Chore, with item: PhotosPickerItem) async {
        guard let profile = session.profile, profile.familyId != nil else { return }
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            await MainActor.run { self.errorMessage = "Could not read selected photo." }
            return
        }
        await MainActor.run {
            self.isUploading = true
            self.uploadingChoreId = chore.id
        }
        await session.submitChoreEvidence(chore: chore, photoData: data)
        _ = await MainActor.run { self.submittedChoreIDs.insert(chore.id) }
        await refreshSubmitted()
        await MainActor.run {
            self.isUploading = false
            self.uploadingChoreId = nil
        }
    }
}

private struct KidChoreRow: View {
    let chore: Chore
    let isUploading: Bool
    let isSubmitting: Bool
    let isSubmitted: Bool
    let canSubmit: Bool
    let onSubmit: (PhotosPickerItem) -> Void

    @State private var selectedItem: PhotosPickerItem?

    private var buttonTitle: String {
        if isSubmitted { return "Submitted" }
        if isSubmitting { return "Submitting..." }
        return "Submit"
    }

    private var rowBackground: Color { AppColors.rowAccent }

    private var availabilityCaption: String {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        switch chore.frequency {
        case .once:
            return "Submit anytime"
        case .daily:
            let dueDay = calendar.startOfDay(for: chore.dueDate)
            if calendar.isDate(dueDay, inSameDayAs: today) { return "Submit today" }
            if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today), calendar.isDate(dueDay, inSameDayAs: tomorrow) {
                return "Submit tomorrow"
            }
            let df = DateFormatter()
            df.dateFormat = "MMM d"
            return "Submit on \(df.string(from: chore.dueDate))"
        case .weekly:
            let choreWeekStart = startOfWeekSunday(for: chore.dueDate, calendar: calendar)
            let todayWeekStart = startOfWeekSunday(for: today, calendar: calendar)
            if choreWeekStart == todayWeekStart { return "Submit this week" }
            if let nextWeekStart = calendar.date(byAdding: .day, value: 7, to: todayWeekStart), calendar.isDate(choreWeekStart, inSameDayAs: nextWeekStart) {
                return "Submit next week"
            }
            let df = DateFormatter()
            df.dateFormat = "MMM d"
            return "Submit week of \(df.string(from: choreWeekStart))"
        case .monthly:
            let choreComps = calendar.dateComponents([.year, .month], from: chore.dueDate)
            let todayComps = calendar.dateComponents([.year, .month], from: today)
            if choreComps.year == todayComps.year && choreComps.month == todayComps.month { return "Submit this month" }
            if let nextMonth = calendar.date(byAdding: .month, value: 1, to: today) {
                let nextComps = calendar.dateComponents([.year, .month], from: nextMonth)
                if choreComps.year == nextComps.year && choreComps.month == nextComps.month {
                    return "Submit next month"
                }
            }
            let df = DateFormatter()
            df.dateFormat = "LLLL"
            return "Submit in \(df.string(from: chore.dueDate))"
        }
    }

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

            PhotosPicker(selection: $selectedItem, matching: .images, photoLibrary: .shared()) {
                Text(buttonTitle)
                    .bold()
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isUploading || isSubmitted || isSubmitting || !canSubmit)
            .padding(.horizontal, 8)
        }
        .appRowBackground(color: rowBackground)
        .opacity(chore.paused ? 0.6 : 1.0)
        .contentShape(Rectangle())
        #if os(iOS)
        .hoverEffect(.lift)
        #endif
        .onChange(of: selectedItem) { _, newItem in
            if let item = newItem {
                onSubmit(item)
                selectedItem = nil
            }
        }
    }

    private var metaLine: some View {
        let dateText = chore.dueDate.formatted(.dateTime.month(.abbreviated).day().year())

        return HStack(spacing: 10) {
            Label(dateText, systemImage: "calendar")
            Divider().frame(height: 12)
            Label(availabilityCaption, systemImage: "clock")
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
            Label("+\(chore.rewardCoins)", systemImage: "star.circle")
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.green.opacity(0.25)))

            Divider().frame(height: 12)

            Label("-\(chore.punishmentCoins)", systemImage: "exclamationmark.triangle")
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.orange.opacity(0.25)))
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
    }
}

#if DEBUG
#Preview("Kid Chores") {
    let session = AppSessionViewModel.previewKidSession()
    var chores = Chore.previewList
    if !chores.isEmpty {
        chores[0].assignedTo = ["Kenny Kid"]
        chores[0].paused = false
        // Ensure due date is today or later so it shows clearly
        if chores[0].dueDate < Date() {
            chores[0].dueDate = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        }
    }
    let choresVM = ChoresViewModel(chores: chores, availableKids: ["Kenny Kid"]) 
    let familyVM = FamilyViewModel(kids: [Kid(name: "Kenny Kid", coins: 12)])
    return NavigationStack { KidChoresView() }
        .environmentObject(session)
        .environmentObject(choresVM)
        .environmentObject(familyVM)
}
#endif
