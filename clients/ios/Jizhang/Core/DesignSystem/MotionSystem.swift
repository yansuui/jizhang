import SwiftUI

/// Centralized spring curves and reusable motion primitives that respect Reduce Motion.
enum AppMotion {
    static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.82)
    static let smooth = Animation.spring(response: 0.42, dampingFraction: 0.86)
    static let gentle = Animation.spring(response: 0.52, dampingFraction: 0.88)

    static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? .easeOut(duration: 0.16) : animation
    }
}

/// Animated numeric money text using iOS 17+ `.numericText()` content transitions.
struct RollingMoneyText: View {
    let text: String
    var font: Font = .system(.title2, design: .rounded).weight(.bold)
    var color: Color = .primary
    var minimumScaleFactor: CGFloat = 0.6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(text)
            .font(font)
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(minimumScaleFactor)
            .contentTransition(reduceMotion ? .identity : .numericText())
            .animation(reduceMotion ? nil : AppMotion.snappy, value: text)
    }
}

/// Tactile press-scale card button style inspired by Youshu's springy card taps.
struct SpringCardButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        PressableBody(configuration: configuration, scale: scale)
    }

    private struct PressableBody: View {
        let configuration: Configuration
        let scale: CGFloat
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? (reduceMotion ? 0.99 : scale) : 1.0)
                .opacity(configuration.isPressed ? 0.94 : 1.0)
                .animation(AppMotion.resolve(AppMotion.snappy, reduceMotion: reduceMotion), value: configuration.isPressed)
                .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.45), trigger: configuration.isPressed) { _, pressed in
                    pressed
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
