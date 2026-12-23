import SwiftUI

/// Elastic theme-tinted gradient header that stretches naturally when pulling down a ScrollView.
struct AtmosphericHeaderBackdrop: View {
    var height: CGFloat = 176
    var subtitle: String? = nil
    var subtitleBottomPadding: CGFloat = 72

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        GeometryReader { proxy in
            let minY = proxy.frame(in: .global).minY
            let extra = max(0, minY)
            Color.clear
                .frame(width: proxy.size.width, height: height)
                .background(alignment: .bottom) {
                    ZStack(alignment: .topTrailing) {
                        LinearGradient(
                            colors: palette.headerGradient,
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        Circle()
                            .fill(palette.highlightBar.opacity(palette.isDark ? 0.16 : 0.28))
                            .frame(width: 220, height: 220)
                            .blur(radius: 44)
                            .offset(x: 42, y: 24)
                            .allowsHitTesting(false)
                    }
                    .frame(width: proxy.size.width, height: height + extra + 140)
                }
                .overlay(alignment: .bottomLeading) {
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.headerInk.opacity(0.76))
                            .lineLimit(2)
                            .padding(.horizontal, 20)
                            .padding(.bottom, subtitleBottomPadding)
                    }
                }
        }
        .frame(height: height)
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
