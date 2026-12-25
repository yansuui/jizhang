import SwiftUI

/// Theme-tinted gradient header that extends seamlessly behind the navigation bar and
/// flows with Dynamic Type subtitles without clipping or negative-margin collisions.
struct AtmosphericHeaderBackdrop: View {
    static let coordinateSpaceName = "jizhang.atmosphericScroll"

    var height: CGFloat = 176
    var subtitle: String? = nil

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let hasSubtitle = subtitle.map { !$0.isEmpty } ?? false

        Group {
            if let subtitle, hasSubtitle {
                Text(subtitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.headerInk.opacity(0.74))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: max(0, height - 14), alignment: .topLeading)
                    .padding(.horizontal, 20)
                    .padding(.top, 2)
                    .padding(.bottom, 12)
            } else {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
            }
        }
        .background {
            GeometryReader { proxy in
                let overscroll = max(0, proxy.frame(in: .named(Self.coordinateSpaceName)).minY)
                let extensionHeight: CGFloat = 220 + overscroll
                ZStack(alignment: .topTrailing) {
                    LinearGradient(
                        colors: palette.headerGradient,
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    Circle()
                        .fill(palette.highlightBar.opacity(palette.isDark ? 0.16 : 0.24))
                        .frame(width: 220, height: 220)
                        .blur(radius: 44)
                        .offset(x: 42, y: 100)
                }
                .frame(width: proxy.size.width, height: proxy.size.height + extensionHeight)
                .offset(y: -extensionHeight)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Signature Youshu-style elevated white/dark card designed to overlap the atmospheric header.
struct HeroOverviewCard<Content: View>: View {
    let content: Content

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(alignment: .leading, spacing: 16) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(palette.isDark ? 0.28 : 0.06), radius: 18, y: 8)
    }
}
