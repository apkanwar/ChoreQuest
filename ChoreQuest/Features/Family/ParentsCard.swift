import SwiftUI

struct ParentsCard: View {
    let parents: [Parent]
    var editableParentId: String? = nil
    var onEditColor: ((Parent) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.section) {
            AppSectionHeader(title: "Parents")
            if parents.isEmpty {
                parentEmptyState
            } else {
                ForEach(parents, id: \.id) { parent in
                    parentRow(parent)
                        .contentShape(Rectangle())
                        .onTapGesture { if parent.id == editableParentId { onEditColor?(parent) } }
                }
            }
        }
        .appCardStyle()
    }
}

private extension ParentsCard {
    func parentRow(_ parent: Parent) -> some View {
        HStack(spacing: 14) {
            Circle()
                .fill(parent.color.opacity(0.3))
                .frame(width: 46, height: 46)
                .overlay(
                    Text(parent.initial)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.primary)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(parent.name)
                    .font(.headline)
            }

            Spacer()

            if parent.id == editableParentId {
                Image(systemName: "pencil")
                    .foregroundStyle(.primary)
                    .accessibilityLabel("Edit")
            }
        }
        .appRowBackground(color: parent.color.opacity(0.18))
    }

    var parentEmptyState: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .foregroundStyle(.secondary)
            Text("No parents found")
                .foregroundStyle(.secondary)
                .font(.subheadline)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 18)
        .appRowBackground(color: Color(.systemGray5))
    }
}
#if DEBUG
#Preview("Parents Card") {
    ParentsCard(parents: [
        Parent(id: "1", name: "Pat Parent", colorHex: Color.blue.hexString ?? Parent.defaultColorHex),
        Parent(id: "2", name: "Sam Parent", colorHex: Color.pink.hexString ?? Parent.defaultColorHex)
    ], editableParentId: "1")
    .padding()
    .background(AppColors.background)
}

#Preview("Parents Card Empty") {
    ParentsCard(parents: [])
        .padding()
        .background(AppColors.background)
}
#endif

