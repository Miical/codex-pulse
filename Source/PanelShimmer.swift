import SwiftUI

private struct PanelShimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.overlay {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                    let phase = timeline.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 2.4) / 2.4
                    let position = -0.5 + 2 * (0.5 - 0.5 * cos(.pi * phase))
                    let intensity = 0.15 + 0.65 * sin(.pi * phase)
                    let shade: Color = colorScheme == .dark ? .black : .white
                    LinearGradient(
                        colors: [.clear, shade.opacity(intensity), .clear],
                        startPoint: UnitPoint(x: position - 0.4, y: 0.5),
                        endPoint: UnitPoint(x: position + 0.4, y: 0.5)
                    )
                }
                .mask { content }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    func panelShimmer() -> some View {
        modifier(PanelShimmer())
    }
}

struct ActiveReadoutShimmer: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active { content.panelShimmer() }
        else { content }
    }
}
