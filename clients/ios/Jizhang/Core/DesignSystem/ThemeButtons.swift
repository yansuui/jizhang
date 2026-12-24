import SwiftUI

/// Semantic visual role for Liquid Glass action capsules so text never blends into tinted glass.
enum JizhangGlassActionRole {
    /// Untinted neutral glass with primary label.
    case neutral
    /// Untinted neutral glass with theme accent label (avoids accent-on-accent glass blending on iOS 26).
    case accent
    /// High-contrast theme-accent surface with guaranteed `onAccent` foreground.
    case prominent
    /// High-contrast destructive surface with pure white foreground (`onDestructive`).
    case destructive
}

/// High-contrast capsule button built for iOS 26 Liquid Glass with iOS 17-18 material/solid fallbacks.
struct JizhangGlassActionButton: View {
    let title: String
    let role: JizhangGlassActionRole
    var systemImage: String? = nil
    let action: () -> Void

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.subheadline.weight(.semibold))
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .foregroundStyle(foreground(palette: palette))
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .padding(.horizontal, 10)
            .modifier(GlassActionSurfaceModifier(role: role, palette: palette, isEnabled: isEnabled))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.96))
        .opacity(isEnabled ? 1 : 0.55)
    }

    private func foreground(palette: AppThemePalette) -> Color {
        guard isEnabled else { return .secondary }
        switch role {
        case .neutral: return .primary
        case .accent: return palette.accent
        case .prominent: return palette.onAccent
        case .destructive: return palette.onDestructive
        }
    }
}

private struct GlassActionSurfaceModifier: ViewModifier {
    let role: JizhangGlassActionRole
    let palette: AppThemePalette
    let isEnabled: Bool

    func body(content: Content) -> some View {
        let shape = Capsule(style: .continuous)
        if !isEnabled {
            content
                .background(palette.elevatedRow, in: shape)
                .overlay(shape.strokeBorder(palette.cardBorder, lineWidth: 0.75))
        } else {
            switch role {
            case .neutral, .accent:
                content.jizhangGlassSurface(in: shape, tint: nil, interactive: true)
            case .prominent:
                if #available(iOS 26.0, *) {
                    content.jizhangGlassSurface(in: shape, tint: palette.accent, interactive: true)
                } else {
                    content
                        .background(palette.accent, in: shape)
                        .shadow(color: palette.accent.opacity(0.24), radius: 8, y: 3)
                }
            case .destructive:
                if #available(iOS 26.0, *) {
                    content.jizhangGlassSurface(in: shape, tint: palette.destructiveFill, interactive: true)
                } else {
                    content
                        .background(palette.destructiveFill, in: shape)
                        .shadow(color: palette.destructiveFill.opacity(0.24), radius: 8, y: 3)
                }
            }
        }
    }
}

/// High-contrast prominent button style replacing `.borderedProminent` so bright dark-mode accents
/// always pair with dark ink (`palette.onAccent`) instead of low-contrast white text.
/// Delegates `@Environment` reads to an inner `View` because `ButtonStyle` is not a `DynamicProperty`.
struct JizhangProminentButtonStyle: ButtonStyle {
    enum ShapeKind {
        case rounded(CGFloat)
        case capsule
    }

    var shape: ShapeKind = .rounded(14)
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        ProminentBody(
            configuration: configuration,
            shape: shape,
            compact: compact
        )
    }

    private struct ProminentBody: View {
        let configuration: Configuration
        let shape: ShapeKind
        let compact: Bool

        @Environment(\.jizhangThemePreset) private var preset
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let palette = preset.palette(for: colorScheme)
            let fill = isEnabled ? palette.accent : palette.elevatedRow
            let labelColor = isEnabled ? palette.onAccent : Color.secondary

            configuration.label
                .foregroundStyle(labelColor)
                .tint(labelColor)
                .padding(.horizontal, compact ? 14 : 16)
                .padding(.vertical, compact ? 8 : 11)
                .background {
                    switch shape {
                    case .rounded(let radius):
                        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill)
                    case .capsule:
                        Capsule(style: .continuous).fill(fill)
                    }
                }
                .scaleEffect(configuration.isPressed && isEnabled ? 0.97 : 1)
                .opacity(configuration.isPressed && isEnabled ? 0.90 : 1)
                .animation(
                    AppMotion.resolve(AppMotion.snappy, reduceMotion: reduceMotion),
                    value: configuration.isPressed
                )
        }
    }
}

extension ButtonStyle where Self == JizhangProminentButtonStyle {
    static var jizhangProminent: JizhangProminentButtonStyle {
        JizhangProminentButtonStyle(shape: .rounded(14), compact: false)
    }

    static var jizhangProminentCompact: JizhangProminentButtonStyle {
        JizhangProminentButtonStyle(shape: .rounded(12), compact: true)
    }

    static var jizhangProminentCapsule: JizhangProminentButtonStyle {
        JizhangProminentButtonStyle(shape: .capsule, compact: true)
    }
}
