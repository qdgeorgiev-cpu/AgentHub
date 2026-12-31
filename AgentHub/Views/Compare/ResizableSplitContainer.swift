import SwiftUI

struct ResizableSplitContainer<First: View, Second: View>: View {
    enum AxisDirection {
        case vertical
        case horizontal
    }

    let axis: AxisDirection
    @Binding var ratio: CGFloat
    let minRatio: CGFloat
    let maxRatio: CGFloat
    @ViewBuilder let first: () -> First
    @ViewBuilder let second: () -> Second

    @State private var dragStartRatio: CGFloat?

    init(
        axis: AxisDirection,
        ratio: Binding<CGFloat>,
        minRatio: CGFloat = 0.22,
        maxRatio: CGFloat = 0.78,
        @ViewBuilder first: @escaping () -> First,
        @ViewBuilder second: @escaping () -> Second
    ) {
        self.axis = axis
        self._ratio = ratio
        self.minRatio = minRatio
        self.maxRatio = maxRatio
        self.first = first
        self.second = second
    }

    var body: some View {
        GeometryReader { geo in
            let handleThickness: CGFloat = 14
            if axis == .vertical {
                let usableHeight = max(1, geo.size.height - handleThickness)
                let firstHeight = usableHeight * clampedRatio
                let secondHeight = usableHeight - firstHeight

                VStack(spacing: 0) {
                    first()
                        .frame(width: geo.size.width, height: firstHeight)
                        .clipped()

                    dividerHandle(isVerticalAxis: true, totalSpan: usableHeight)
                        .frame(width: geo.size.width, height: handleThickness)

                    second()
                        .frame(width: geo.size.width, height: secondHeight)
                        .clipped()
                }
            } else {
                let usableWidth = max(1, geo.size.width - handleThickness)
                let firstWidth = usableWidth * clampedRatio
                let secondWidth = usableWidth - firstWidth

                HStack(spacing: 0) {
                    first()
                        .frame(width: firstWidth, height: geo.size.height)
                        .clipped()

                    dividerHandle(isVerticalAxis: false, totalSpan: usableWidth)
                        .frame(width: handleThickness, height: geo.size.height)

                    second()
                        .frame(width: secondWidth, height: geo.size.height)
                        .clipped()
                }
            }
        }
    }

    private var clampedRatio: CGFloat {
        min(max(ratio, minRatio), maxRatio)
    }

    private func dividerHandle(isVerticalAxis: Bool, totalSpan: CGFloat) -> some View {
        ZStack {
            Color(.secondarySystemBackground)
            Capsule()
                .fill(Color.secondary.opacity(0.45))
                .frame(
                    width: isVerticalAxis ? 40 : 4,
                    height: isVerticalAxis ? 4 : 40
                )
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    if dragStartRatio == nil {
                        dragStartRatio = clampedRatio
                    }
                    let base = dragStartRatio ?? clampedRatio
                    let delta = isVerticalAxis ? value.translation.height : value.translation.width
                    let next = base + (delta / max(1, totalSpan))
                    ratio = min(max(next, minRatio), maxRatio)
                }
                .onEnded { _ in
                    dragStartRatio = nil
                    HapticFeedback.light()
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                ratio = 0.5
            }
            HapticFeedback.light()
        }
    }
}
