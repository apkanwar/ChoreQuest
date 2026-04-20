import SwiftUI

struct KidProfileSquareCard: View {
    let model: KidProfileCardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.title)
                .font(.headline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack {
                Text(model.stat)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .lineLimit(2)
                    .minimumScaleFactor(0.65)
                Spacer(minLength: 0)
                iconBadge
            }
        }
        .frame(maxWidth: .infinity, minHeight: 120, maxHeight: 120, alignment: .leading)
        .padding(AppSpacing.cardInnerPadding)
        .background(cardBackground)
    }

    private var iconBadge: some View {
        Circle()
            .fill(.white)
            .frame(width: 46, height: 46)
            .overlay(
                Image(systemName: model.systemImage)
                    .foregroundStyle(model.backgroundColor)
            )
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: AppSpacing.cardCornerRadius, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        model.backgroundColor.opacity(0.66),
                        model.backgroundColor.opacity(0.22)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppSpacing.cardCornerRadius, style: .continuous)
                    .stroke(AppColors.cardBorder, lineWidth: 0.5)
            )
    }
}
