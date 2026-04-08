import SwiftUI

struct WrappingBadgeRow<Content: View>: View {
    private let horizontalSpacing: CGFloat
    private let verticalSpacing: CGFloat
    private let content: Content

    init(
        horizontalSpacing: CGFloat = 12,
        verticalSpacing: CGFloat = 8,
        @ViewBuilder content: () -> Content
    ) {
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
        self.content = content()
    }

    var body: some View {
        WrappingBadgeRowLayout(
            horizontalSpacing: horizontalSpacing,
            verticalSpacing: verticalSpacing
        ) {
            content
        }
    }
}

struct AppCapsuleBadge: View {
    let title: String
    let systemImage: String
    let backgroundColor: Color

    var body: some View {
        Label(title, systemImage: systemImage)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(backgroundColor))
    }
}

private struct WrappingBadgeRowLayout: Layout {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        frames(for: subviews, maxWidth: proposal.width).size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let arranged = frames(for: subviews, maxWidth: bounds.width)

        for (index, subview) in subviews.enumerated() {
            let frame = arranged.frames[index]
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(
        for subviews: Subviews,
        maxWidth: CGFloat?
    ) -> (frames: [CGRect], size: CGSize) {
        let availableWidth = maxWidth.map { $0 > 0 ? $0 : .greatestFiniteMagnitude } ?? .greatestFiniteMagnitude
        var frames: [CGRect] = []
        var origin = CGPoint.zero
        var lineHeight: CGFloat = 0
        var maxLineWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let shouldWrap = origin.x > 0 && origin.x + size.width > availableWidth

            if shouldWrap {
                origin.x = 0
                origin.y += lineHeight + verticalSpacing
                lineHeight = 0
            }

            let frame = CGRect(origin: origin, size: size)
            frames.append(frame)
            maxLineWidth = max(maxLineWidth, frame.maxX)
            origin.x = frame.maxX + horizontalSpacing
            lineHeight = max(lineHeight, size.height)
        }

        let totalHeight = frames.isEmpty ? 0 : origin.y + lineHeight
        return (frames, CGSize(width: maxLineWidth, height: totalHeight))
    }
}
