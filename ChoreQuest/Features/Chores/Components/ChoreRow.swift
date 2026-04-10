import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ChoreRow: View {
    let chore: Chore
    var isSelecting: Bool = false
    var isSelected: Bool = false
    @EnvironmentObject private var choresViewModel: ChoresViewModel

    private var accentColor: Color {
        let palette: [Color] = [.pink, .yellow, .green, .orange, .purple, .teal, .blue]
        let seed = chore.icon.isEmpty ? chore.name : chore.icon
        var hash = 0
        for scalar in seed.unicodeScalars {
            hash = (hash &* 31) &+ Int(scalar.value)
        }
        let index = abs(hash) % palette.count
        return palette[index]
    }

    private var rowBackground: Color {
        if isSelecting, isSelected {
            return Color.accentColor.opacity(0.25)
        }
        return AppColors.rowAccent
    }

    var body: some View {
        HStack(spacing: 14) {
            leadingContent

            VStack(alignment: .leading, spacing: 6) {
                Text(chore.name)
                    .font(.headline)

                metaLine

                rewardLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            Spacer()

            if !isSelecting {
                Image(systemName: "chevron.right")
                    .foregroundStyle(.secondary)
            }
        }
        .appRowBackground(color: rowBackground)
        .opacity(chore.paused ? 0.6 : 1.0)
        .contentShape(Rectangle())
        #if os(iOS)
        .hoverEffect(.lift)
        #endif
    }

    @ViewBuilder
    private var leadingContent: some View {
        if isSelecting {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 24, weight: .semibold))
                .frame(width: 46, height: 46)
                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
        } else {
            VStack(spacing: 4) {
                Circle()
                    .fill(accentColor.opacity(0.3))
                    .frame(width: 46, height: 46)
                    .overlay(
                        Text(chore.icon.isEmpty ? "🧩" : chore.icon)
                            .font(.title2)
                    )

                Text(chore.frequency.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(width: 60)
        }
    }

    private var metaLine: some View {
        let assignees = choresViewModel.displayNames(for: chore.assignees.map(\.userId))
        let assignee = assignees.isEmpty ? "N/A" : assignees.joined(separator: ", ")
        let dateText = chore.dueDate.formatted(.dateTime.month(.abbreviated).day())

        return VStack(alignment: .leading, spacing: 4) {
            Label(assignee, systemImage: "person")
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Label(dateText, systemImage: "calendar")
                if chore.paused {
#if os(iOS)
                    if UIDevice.current.userInterfaceIdiom == .pad {
                        Label("Paused", systemImage: "pause.circle")
                    } else {
                        Label("Paused", systemImage: "pause.circle")
                            .labelStyle(.iconOnly)
                            .accessibilityLabel("Paused")
                    }
#else
                    Label("Paused", systemImage: "pause.circle")
#endif
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private var rewardLine: some View {
        WrappingBadgeRow {
            AppCapsuleBadge(
                title: "+\(chore.rewardStars)",
                systemImage: "star.circle",
                backgroundColor: Color.green.opacity(0.25)
            )

            AppCapsuleBadge(
                title: "-\(chore.punishmentStars)",
                systemImage: "exclamationmark.triangle",
                backgroundColor: Color.orange.opacity(0.25)
            )
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}

#if DEBUG
@available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
#Preview("Chore Row", traits: .sizeThatFitsLayout) {
    let choresVM = ChoresViewModel(availableKids: [
        Kid(id: "kid-1", name: "Akam"),
        Kid(id: "kid-2", name: "Ashley"),
        Kid(id: "kid-3", name: "Sunny")
    ])
    ChoreRow(chore: .preview)
        .padding()
        .environmentObject(choresVM)
}

@available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
#Preview("Chore Row Selecting", traits: .sizeThatFitsLayout) {
    let choresVM = ChoresViewModel(availableKids: [
        Kid(id: "kid-1", name: "Akam"),
        Kid(id: "kid-2", name: "Ashley"),
        Kid(id: "kid-3", name: "Sunny")
    ])
    ChoreRow(chore: .preview, isSelecting: true, isSelected: true)
        .padding()
        .environmentObject(choresVM)
}

// Fallback previews for earlier OS versions
struct ChoreRow_Previews: PreviewProvider {
    static var previews: some View {
        let choresVM = ChoresViewModel(availableKids: [
            Kid(id: "kid-1", name: "Akam"),
            Kid(id: "kid-2", name: "Ashley"),
            Kid(id: "kid-3", name: "Sunny")
        ])
        Group {
            ChoreRow(chore: .preview)
                .padding()
                .previewDisplayName("Chore Row")

            ChoreRow(chore: .preview, isSelecting: true, isSelected: true)
                .padding()
                .previewDisplayName("Chore Row Selecting")
        }
        .environmentObject(choresVM)
        .previewLayout(.sizeThatFits)
    }
}
#endif
