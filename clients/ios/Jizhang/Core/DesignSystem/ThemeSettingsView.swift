import SwiftUI

/// Visual theme & appearance picker with live miniature preview and 6 curated color themes.
@MainActor struct ThemeSettingsView: View {
    @ObservedObject var theme: ThemeStore
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(theme: ThemeStore? = nil) {
        self.theme = theme ?? .shared
    }

    private var effectiveScheme: ColorScheme {
        theme.appearance.colorScheme ?? systemScheme
    }

    var body: some View {
        let palette = theme.preset.palette(for: effectiveScheme)
        ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 44, subtitle: "选择你喜欢的色彩氛围与外观模式。")

                VStack(alignment: .leading, spacing: 18) {
                    livePreviewCard(palette: palette)
                        .staggeredAppear(index: 0)

                    appearanceSection(palette: palette)
                        .staggeredAppear(index: 1)

                    presetsSection(palette: palette)
                        .staggeredAppear(index: 2)

                    Text("主题设置保存在本机；当签名包含 App Group 时，桌面小组件也会自动同步切换为同一套主题色。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 28)
                .zIndex(1)
            }
        }
        .coordinateSpace(name: AtmosphericHeaderBackdrop.coordinateSpaceName)
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
        .navigationTitle("主题与外观")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func livePreviewCard(palette: AppThemePalette) -> some View {
        VStack(spacing: 0) {
            LinearGradient(colors: Array(palette.headerGradient.prefix(2)), startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(height: 76)
                .overlay(alignment: .topLeading) {
                    HStack {
                        Text(theme.preset.displayName)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(palette.headerInk)
                        Spacer()
                        Text(theme.appearance.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.pillActiveForeground)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(palette.pillActiveBackground, in: Capsule())
                    }
                    .padding(16)
                }

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("资产总览预览").font(.caption2).foregroundStyle(.secondary)
                        RollingMoneyText(
                            text: "¥28,640.50",
                            font: .system(.title2, design: .rounded).weight(.bold),
                            color: .primary
                        )
                    }
                    Spacer()
                    StatusBadgePill(title: "在用 12", color: palette.accent)
                }
                CursorProgressBar(progress: 0.68, tint: palette.highlightBar, height: 6, showCursor: true)
                SegmentedRatioBar(
                    segments: palette.chartPalette.enumerated().map { idx, color in
                        RatioSegment(id: "preview-\(idx)", label: "", value: Double(5 - idx), detail: "", color: color)
                    },
                    barHeight: 8,
                    showLegend: false,
                    showPercentBadge: false
                )
            }
            .padding(16)
            .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(palette.cardBorder, lineWidth: 0.75)
            )
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 14)
            .zIndex(1)
        }
        .background(palette.canvas)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(palette.isDark ? 0.28 : 0.06), radius: 16, y: 8)
        .animation(AppMotion.resolve(AppMotion.smooth, reduceMotion: reduceMotion), value: theme.preset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("当前主题预览，\(theme.preset.displayName)，\(theme.appearance.title)")
    }

    private func appearanceSection(palette: AppThemePalette) -> some View {
        LedgerCard {
            LedgerSectionHeading(title: "外观模式", subtitle: "支持跟随系统或固定浅色 / 深色")
            SlidingFilterBar(
                options: AppAppearanceMode.allCases.map { SlidingFilterOption(value: $0, title: $0.title) },
                selection: $theme.appearance,
                style: .blackPill,
                scrollable: false
            )
        }
    }

    private func presetsSection(palette: AppThemePalette) -> some View {
        let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        return VStack(alignment: .leading, spacing: 12) {
            LedgerSectionHeading(title: "精选色彩主题", subtitle: "点选即时生效，覆盖全局图表与氛围顶栏")
                .padding(.horizontal, 4)

            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(AppThemePreset.allCases) { option in
                    presetTile(option, currentPalette: palette)
                }
            }
        }
    }

    private func presetTile(_ option: AppThemePreset, currentPalette: AppThemePalette) -> some View {
        let tilePalette = option.palette(for: effectiveScheme)
        let selected = theme.preset == option
        return Button {
            withAnimation(AppMotion.resolve(AppMotion.smooth, reduceMotion: reduceMotion)) {
                theme.preset = option
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                LinearGradient(
                    colors: Array(tilePalette.headerGradient.prefix(2)),
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(height: 54)
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.body.weight(.bold))
                            .foregroundStyle(tilePalette.pillActiveBackground)
                            .background(Circle().fill(tilePalette.pillActiveForeground).padding(2))
                            .padding(10)
                            .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                            .accessibilityHidden(true)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text(option.displayName)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    Text(option.tagline)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        ForEach(Array(tilePalette.chartPalette.enumerated()), id: \.offset) { _, color in
                            Circle()
                                .fill(color)
                                .frame(width: 11, height: 11)
                        }
                    }
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(currentPalette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(selected ? tilePalette.accent : currentPalette.cardBorder, lineWidth: selected ? 2 : 0.75)
            )
            .shadow(color: Color.black.opacity(currentPalette.isDark ? 0.22 : 0.045), radius: 12, y: 5)
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.96, haptic: false))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(option.displayName)
        .accessibilityValue(option.tagline)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("切换全局主题色彩")
        .sensoryFeedback(.selection, trigger: selected) { _, isSelected in isSelected }
    }
}
