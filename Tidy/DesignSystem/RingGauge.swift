import SwiftUI

/// Animated circular progress ring.
struct RingGauge<Center: View>: View {
    let progress: Double
    var lineWidth: CGFloat = 14
    var gradient: AngularGradient = AngularGradient(
        colors: [Theme.brandStart, Theme.brandEnd, Theme.brandStart],
        center: .center
    )
    @ViewBuilder var center: Center

    @State private var animatedProgress: Double = 0

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: animatedProgress)
                .stroke(gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center
        }
        .onAppear { animate(to: progress) }
        .onChange(of: progress) { _, newValue in animate(to: newValue) }
    }

    private func animate(to value: Double) {
        withAnimation(.spring(response: 0.9, dampingFraction: 0.85)) {
            animatedProgress = min(max(value.isFinite ? value : 0, 0), 1)
        }
    }
}

/// Thin horizontal bar used for storage/memory breakdowns.
struct UsageBar: View {
    let fraction: Double
    var color: Color = Theme.brandStart
    var height: CGFloat = 10

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(color.gradient)
                    .frame(width: max(height, proxy.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: height)
        .animation(.easeInOut(duration: 0.4), value: fraction)
        .accessibilityValue(PercentFormatter.string(fraction))
    }
}
