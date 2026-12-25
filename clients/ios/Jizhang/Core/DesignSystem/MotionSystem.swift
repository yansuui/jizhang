import SwiftUI

/// Centralized spring curves and reusable motion primitives that respect Reduce Motion.
enum AppMotion {
    static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.82)
    static let smooth = Animation.spring(response: 0.42, dampingFraction: 0.86)
    static let gentle = Animation.spring(response: 0.52, dampingFraction: 0.88)

    static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }

    /// Disables spatial motion completely when Reduce Motion is enabled.
    static func resolveMotion(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}

/// Animated numeric money text using iOS 17+ `.numericText()` content transitions.
struct RollingMoneyText: View {
    let text: String
    var font: Font = .system(.title2, design: .rounded).weight(.bold)
    var color: Color = .primary
    var minimumScaleFactor: CGFloat = 0.75

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let masked = text.contains("•")
        Text(text)
            .font(font)
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(minimumScaleFactor)
            // Changing identity in both directions prevents bullets from entering a numeric
            // transition when the reader reveals a previously masked amount.
            .id(masked)
            .privacySensitive()
            .contentTransition(reduceMotion || masked ? .identity : .numericText())
            .animation(reduceMotion || masked ? nil : AppMotion.snappy, value: text)
    }
}

/// Tactile press-scale card button style inspired by Youshu's springy card taps.
struct SpringCardButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    var haptic: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        PressableBody(configuration: configuration, scale: scale, haptic: haptic)
    }

    private struct PressableBody: View {
        let configuration: Configuration
        let scale: CGFloat
        let haptic: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let styled = configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1.0)
                .opacity(configuration.isPressed ? 0.94 : 1.0)
                .animation(AppMotion.resolveMotion(AppMotion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)

            if haptic {
                styled.sensoryFeedback(.impact(flexibility: .soft, intensity: 0.45), trigger: configuration.isPressed) { _, pressed in
                    pressed
                }
            } else {
                styled
            }
        }
    }
}

/// Lightweight staggered entrance for card grids and list sections.
struct StaggeredAppearModifier: ViewModifier {
    let index: Int
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let delay = min(Double(max(0, index)) * 0.035, 0.24)
        content
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 12)
            .onAppear {
                guard !appeared else { return }
                if reduceMotion {
                    appeared = true
                } else {
                    withAnimation(AppMotion.gentle.delay(delay)) {
                        appeared = true
                    }
                }
            }
    }
}

extension View {
    func staggeredAppear(index: Int) -> some View {
        modifier(StaggeredAppearModifier(index: index))
    }
}
