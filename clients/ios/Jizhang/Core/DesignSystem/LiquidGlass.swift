import SwiftUI
import UIKit

/// Compatibility wrappers for iOS 26 native Liquid Glass APIs with iOS 17-18 material fallbacks.
struct JizhangGlassGroup<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

private struct LegacyGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint {
                        shape.fill(tint.opacity(isDark ? 0.20 : 0.14))
                    }
                }
                .allowsHitTesting(false)
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: isDark
                            ? [.white.opacity(0.22), .white.opacity(0.05)]
                            : [.black.opacity(0.08), .black.opacity(0.03)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(isDark ? 0.22 : 0.08), radius: 10, y: 4)
    }
}

extension View {
    @ViewBuilder
    func jizhangGlassSurface<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = true
    ) -> some View {
        if #available(iOS 26.0, *) {
            let base: Glass = tint.map { Glass.regular.tint($0) } ?? Glass.regular
            self.glassEffect(interactive ? base.interactive() : base, in: shape)
        } else {
            self.modifier(LegacyGlassSurfaceModifier(shape: shape, tint: tint))
        }
    }

    @ViewBuilder
    func jizhangSoftScrollEdge() -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        } else {
            self
        }
    }

    /// Adds an interactive scroll-to-dismiss behavior and a keyboard "完成" accessory button
    /// so `.decimalPad` / `.numberPad` forms on iPhone always have a reliable dismissal affordance.
    func jizhangDecimalKeyboardToolbar() -> some View {
        modifier(DecimalKeyboardToolbarModifier())
    }
}

/// Kept as a `ViewModifier` so the toolbar is built inside a `@MainActor` `body`
/// before touching `UIApplication.shared`.
private struct DecimalKeyboardToolbarModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        UIApplication.shared.sendAction(
                            #selector(UIResponder.resignFirstResponder),
                            to: nil,
                            from: nil,
                            for: nil
                        )
                    }
                    .fontWeight(.semibold)
                    .accessibilityLabel("收起键盘")
                }
            }
    }
}
