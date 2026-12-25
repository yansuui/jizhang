import Foundation
import SwiftUI
import UIKit
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Curated multi-color themes shared by the app and its home-screen widgets.
enum AppThemePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case lime
    case sky
    case sunset
    case lavender
    case berry
    case graphite

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .lime: return "青柠有数"
        case .sky: return "晴空冰川"
        case .sunset: return "暖阳琥珀"
        case .lavender: return "暮光薰衣"
        case .berry: return "莓果珊瑚"
        case .graphite: return "极简石墨"
        }
    }

    var tagline: String {
        switch self {
        case .lime: return "明亮黄绿，轻盈活力"
        case .sky: return "清透海蓝，通透克制"
        case .sunset: return "奶油杏橘，温暖治愈"
        case .lavender: return "柔雾紫调，细腻雅致"
        case .berry: return "轻盈莓粉，明快灵动"
        case .graphite: return "冷调雾灰，高级纯粹"
        }
    }

    func palette(for colorScheme: ColorScheme) -> AppThemePalette {
        AppThemePalette.make(preset: self, colorScheme: colorScheme)
    }

    var dynamicAccentUIColor: UIColor {
        let light = UIColor(palette(for: .light).accent)
        let dark = UIColor(palette(for: .dark).accent)
        return UIColor { traits in traits.userInterfaceStyle == .dark ? dark : light }
    }
}

enum AppAppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Complete semantic token set resolved for a preset and light/dark appearance.
struct AppThemePalette: Sendable {
    let preset: AppThemePreset
    let colorScheme: ColorScheme
    let headerGradient: [Color]
    let headerInk: Color
    let canvas: Color
    let cardSurface: Color
    let cardBorder: Color
    let elevatedRow: Color
    let accent: Color
    let onAccent: Color
    let accentSoft: Color
    let highlightBar: Color
    let pillActiveBackground: Color
    let pillActiveForeground: Color
    let chartPalette: [Color]
    let incomeTint: Color
    let expenseTint: Color
    let destructiveFill: Color
    let onDestructive: Color
    let destructiveText: Color
    let warningTint: Color
    let widgetGradient: [Color]

    var isDark: Bool { colorScheme == .dark }

    /// A busy prominent button is disabled and uses elevatedRow as its fill.
    var busyIndicatorTint: Color {
        readableTint(accent, on: elevatedRow, minimumContrast: 4.5)
    }

    /// WCAG 2.1 contrast ratio between two resolved sRGB colors (1.0 to 21.0).
    static func contrastRatio(foreground: UIColor, background: UIColor) -> Double {
        let (r, g, b) = sRGBComponents(foreground) ?? (0, 0, 0)
        let (br, bg, bb) = sRGBComponents(background) ?? (0, 0, 0)
        let alpha = Double(max(0, min(1, foreground.cgColor.alpha)))
        let resolvedForeground = UIColor(
            red: CGFloat(r * alpha + br * (1 - alpha)),
            green: CGFloat(g * alpha + bg * (1 - alpha)),
            blue: CGFloat(b * alpha + bb * (1 - alpha)), alpha: 1
        )
        let l1 = relativeLuminance(resolvedForeground)
        let l2 = relativeLuminance(background)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// Picks either crisp white or deep ink depending on which achieves higher WCAG contrast
    /// against `background` (ideal for dynamic category colors and user-defined hex tints).
    static func contrastingInk(on background: Color) -> Color {
        let bg = UIColor(background)
        let darkInk = UIColor(red: 0.08, green: 0.09, blue: 0.085, alpha: 1)
        let whiteContrast = contrastRatio(foreground: .white, background: bg)
        let darkContrast = contrastRatio(foreground: darkInk, background: bg)
        // Mid-tone fills can leave both white and the softer brand ink below 4.5:1.
        if max(whiteContrast, darkContrast) < 4.5 { return .black }
        return whiteContrast >= darkContrast ? .white : Color(red: 0.08, green: 0.09, blue: 0.085)
    }

    /// Adjusts an arbitrary color (e.g., server-defined category hex or chart accent) just enough
    /// toward light or dark ink so it meets `minimumContrast` against the actual
    /// `background` (defaults to `cardSurface`) while preserving its hue.
    func readableTint(
        _ color: Color,
        on background: Color? = nil,
        minimumContrast: Double = 3.2
    ) -> Color {
        let traits = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        let rawBackground = UIColor(background ?? cardSurface).resolvedColor(with: traits)
        let surface = UIColor(cardSurface).resolvedColor(with: traits)
        let (br, bg, bb) = Self.sRGBComponents(rawBackground) ?? (0, 0, 0)
        let (sr, sg, sb) = Self.sRGBComponents(surface) ?? (0, 0, 0)
        let opacity = Double(max(0, min(1, rawBackground.cgColor.alpha)))
        let resolvedBackground = UIColor(
            red: CGFloat(br * opacity + sr * (1 - opacity)),
            green: CGFloat(bg * opacity + sg * (1 - opacity)),
            blue: CGFloat(bb * opacity + sb * (1 - opacity)), alpha: 1
        )
        let fg = UIColor(color).resolvedColor(with: traits)
        if Self.contrastRatio(foreground: fg, background: resolvedBackground) >= minimumContrast {
            return color
        }
        guard let (r, g, b) = Self.sRGBComponents(fg) else { return accent }
        // Widgets and custom surfaces can have the opposite brightness to the app appearance.
        // Select the endpoint from the real background, not `isDark` alone.
        let light = UIColor(red: 0.96, green: 0.97, blue: 0.96, alpha: 1)
        let dark = UIColor(red: 0.06, green: 0.07, blue: 0.065, alpha: 1)
        var target = Self.contrastRatio(foreground: light, background: resolvedBackground) >= Self.contrastRatio(foreground: dark, background: resolvedBackground)
            ? light : dark
        if Self.contrastRatio(foreground: target, background: resolvedBackground) < minimumContrast {
            target = Self.contrastRatio(foreground: .white, background: resolvedBackground) >= Self.contrastRatio(foreground: .black, background: resolvedBackground)
                ? .white : .black
        }
        let (targetR, targetG, targetB) = Self.sRGBComponents(target) ?? (0, 0, 0)
        guard Self.contrastRatio(foreground: target, background: resolvedBackground) >= minimumContrast else { return Color(target) }

        var low = 0.0
        var high = 1.0
        for _ in 0..<9 {
            let mid = (low + high) * 0.5
            let candidate = UIColor(
                red: CGFloat(r + (targetR - r) * mid),
                green: CGFloat(g + (targetG - g) * mid),
                blue: CGFloat(b + (targetB - b) * mid),
                alpha: 1
            )
            if Self.contrastRatio(foreground: candidate, background: resolvedBackground) >= minimumContrast {
                high = mid
            } else {
                low = mid
            }
        }
        return Color(
            red: r + (targetR - r) * high,
            green: g + (targetG - g) * high,
            blue: b + (targetB - b) * high
        )
    }

    private static func sRGBComponents(_ color: UIColor) -> (Double, Double, Double)? {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if color.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return (Double(max(0, min(1, r))), Double(max(0, min(1, g))), Double(max(0, min(1, b))))
        }
        var w: CGFloat = 0
        if color.getWhite(&w, alpha: &a) {
            let v = Double(max(0, min(1, w)))
            return (v, v, v)
        }
        return nil
    }

    private static func relativeLuminance(_ color: UIColor) -> Double {
        let (r, g, b) = sRGBComponents(color) ?? (0, 0, 0)
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    func purposeColor(_ purpose: LedgerPurpose) -> Color {
        switch purpose {
        case .growth: return chartPalette[0]
        case .reserve: return chartPalette[2]
        case .essentials: return chartPalette[3]
        case .joy: return chartPalette[1]
        }
    }

    func chartColor(at index: Int) -> Color {
        guard !chartPalette.isEmpty else { return accent }
        return readableTint(chartPalette[Int(index.magnitude % UInt(chartPalette.count))], minimumContrast: 3.2)
    }

    static func make(preset: AppThemePreset, colorScheme: ColorScheme) -> AppThemePalette {
        let dark = colorScheme == .dark
        let canvas = dark
            ? Color(red: 0.05, green: 0.06, blue: 0.055)
            : Color(red: 0.96, green: 0.965, blue: 0.953)
        let cardSurface = dark
            ? Color(red: 0.10, green: 0.11, blue: 0.105)
            : Color.white
        let cardBorder = dark
            ? Color.white.opacity(0.08)
            : Color.black.opacity(0.045)
        let elevatedRow = dark
            ? Color(red: 0.145, green: 0.16, blue: 0.15)
            : Color(red: 0.953, green: 0.96, blue: 0.945)
        let headerInk = dark
            ? Color.white
            : Color(red: 0.08, green: 0.09, blue: 0.085)
        let pillActiveBackground = dark
            ? Color(red: 0.95, green: 0.96, blue: 0.95)
            : Color(red: 0.08, green: 0.09, blue: 0.085)
        let pillActiveForeground = dark
            ? Color(red: 0.08, green: 0.09, blue: 0.085)
            : Color.white
        let incomeTint = dark
            ? Color(red: 0.35, green: 0.85, blue: 0.58)
            : Color(red: 0.07, green: 0.49, blue: 0.31)
        let expenseTint = dark
            ? Color(red: 0.98, green: 0.45, blue: 0.40)
            : Color(red: 0.80, green: 0.21, blue: 0.16)
        let onAccent = dark
            ? Color(red: 0.08, green: 0.09, blue: 0.085)
            : Color.white
        let destructiveFill = dark
            ? Color(red: 0.85, green: 0.22, blue: 0.19)
            : Color(red: 0.80, green: 0.17, blue: 0.14)
        let onDestructive = Color.white
        let destructiveText = expenseTint
        let warningTint = dark
            ? Color(red: 0.99, green: 0.72, blue: 0.30)
            : Color(red: 0.61, green: 0.30, blue: 0.00)

        switch preset {
        case .lime:
            let accent = dark
                ? Color(red: 0.66, green: 0.90, blue: 0.21)
                : Color(red: 0.08, green: 0.44, blue: 0.27)
            let highlight = dark
                ? Color(red: 0.72, green: 0.92, blue: 0.22)
                : Color(red: 0.26, green: 0.56, blue: 0.08)
            return AppThemePalette(
                preset: preset, colorScheme: colorScheme,
                headerGradient: dark
                    ? [Color(red: 0.18, green: 0.25, blue: 0.07), Color(red: 0.10, green: 0.13, blue: 0.07), canvas]
                    : [Color(red: 0.80, green: 0.96, blue: 0.30), Color(red: 0.93, green: 0.98, blue: 0.77), canvas],
                headerInk: headerInk, canvas: canvas, cardSurface: cardSurface,
                cardBorder: cardBorder, elevatedRow: elevatedRow,
                accent: accent, onAccent: onAccent, accentSoft: accent.opacity(dark ? 0.18 : 0.12),
                highlightBar: highlight,
                pillActiveBackground: pillActiveBackground, pillActiveForeground: pillActiveForeground,
                chartPalette: [
                    Color(red: 0.56, green: 0.84, blue: 0.16),
                    Color(red: 0.98, green: 0.72, blue: 0.22),
                    Color(red: 0.18, green: 0.76, blue: 0.82),
                    Color(red: 0.16, green: 0.68, blue: 0.45),
                    Color(red: 0.28, green: 0.55, blue: 0.96)
                ],
                incomeTint: incomeTint, expenseTint: expenseTint,
                destructiveFill: destructiveFill, onDestructive: onDestructive, destructiveText: destructiveText,
                warningTint: warningTint,
                widgetGradient: [Color(red: 0.12, green: 0.34, blue: 0.18), Color(red: 0.05, green: 0.16, blue: 0.11)]
            )

        case .sky:
            let accent = dark
                ? Color(red: 0.39, green: 0.71, blue: 1.00)
                : Color(red: 0.06, green: 0.38, blue: 0.77)
            let highlight = dark
                ? Color(red: 0.39, green: 0.74, blue: 1.00)
                : Color(red: 0.08, green: 0.46, blue: 0.86)
            return AppThemePalette(
                preset: preset, colorScheme: colorScheme,
                headerGradient: dark
                    ? [Color(red: 0.07, green: 0.19, blue: 0.32), Color(red: 0.07, green: 0.11, blue: 0.17), canvas]
                    : [Color(red: 0.65, green: 0.86, blue: 1.00), Color(red: 0.89, green: 0.96, blue: 1.00), canvas],
                headerInk: headerInk, canvas: canvas, cardSurface: cardSurface,
                cardBorder: cardBorder, elevatedRow: elevatedRow,
                accent: accent, onAccent: onAccent, accentSoft: accent.opacity(dark ? 0.18 : 0.12),
                highlightBar: highlight,
                pillActiveBackground: pillActiveBackground, pillActiveForeground: pillActiveForeground,
                chartPalette: [
                    Color(red: 0.18, green: 0.56, blue: 0.96),
                    Color(red: 0.98, green: 0.69, blue: 0.27),
                    Color(red: 0.16, green: 0.77, blue: 0.74),
                    Color(red: 0.47, green: 0.44, blue: 0.95),
                    Color(red: 0.30, green: 0.74, blue: 0.48)
                ],
                incomeTint: incomeTint, expenseTint: expenseTint,
                destructiveFill: destructiveFill, onDestructive: onDestructive, destructiveText: destructiveText,
                warningTint: warningTint,
                widgetGradient: [Color(red: 0.07, green: 0.26, blue: 0.48), Color(red: 0.04, green: 0.12, blue: 0.24)]
            )

        case .sunset:
            let accent = dark
                ? Color(red: 1.00, green: 0.62, blue: 0.35)
                : Color(red: 0.65, green: 0.27, blue: 0.05)
            let highlight = dark
                ? Color(red: 0.98, green: 0.62, blue: 0.32)
                : Color(red: 0.80, green: 0.36, blue: 0.08)
            return AppThemePalette(
                preset: preset, colorScheme: colorScheme,
                headerGradient: dark
                    ? [Color(red: 0.31, green: 0.16, blue: 0.07), Color(red: 0.16, green: 0.10, blue: 0.07), canvas]
                    : [Color(red: 1.00, green: 0.82, blue: 0.60), Color(red: 1.00, green: 0.94, blue: 0.87), canvas],
                headerInk: headerInk, canvas: canvas, cardSurface: cardSurface,
                cardBorder: cardBorder, elevatedRow: elevatedRow,
                accent: accent, onAccent: onAccent, accentSoft: accent.opacity(dark ? 0.18 : 0.12),
                highlightBar: highlight,
                pillActiveBackground: pillActiveBackground, pillActiveForeground: pillActiveForeground,
                chartPalette: [
                    Color(red: 0.96, green: 0.48, blue: 0.24),
                    Color(red: 0.96, green: 0.74, blue: 0.22),
                    Color(red: 0.22, green: 0.70, blue: 0.58),
                    Color(red: 0.85, green: 0.35, blue: 0.45),
                    Color(red: 0.52, green: 0.46, blue: 0.86)
                ],
                incomeTint: incomeTint, expenseTint: expenseTint,
                destructiveFill: destructiveFill, onDestructive: onDestructive, destructiveText: destructiveText,
                warningTint: warningTint,
                widgetGradient: [Color(red: 0.44, green: 0.20, blue: 0.08), Color(red: 0.20, green: 0.09, blue: 0.05)]
            )

        case .lavender:
            let accent = dark
                ? Color(red: 0.71, green: 0.60, blue: 1.00)
                : Color(red: 0.39, green: 0.26, blue: 0.78)
            let highlight = dark
                ? Color(red: 0.68, green: 0.56, blue: 1.00)
                : Color(red: 0.45, green: 0.30, blue: 0.84)
            return AppThemePalette(
                preset: preset, colorScheme: colorScheme,
                headerGradient: dark
                    ? [Color(red: 0.21, green: 0.14, blue: 0.34), Color(red: 0.11, green: 0.09, blue: 0.18), canvas]
                    : [Color(red: 0.84, green: 0.77, blue: 1.00), Color(red: 0.95, green: 0.92, blue: 1.00), canvas],
                headerInk: headerInk, canvas: canvas, cardSurface: cardSurface,
                cardBorder: cardBorder, elevatedRow: elevatedRow,
                accent: accent, onAccent: onAccent, accentSoft: accent.opacity(dark ? 0.18 : 0.12),
                highlightBar: highlight,
                pillActiveBackground: pillActiveBackground, pillActiveForeground: pillActiveForeground,
                chartPalette: [
                    Color(red: 0.53, green: 0.40, blue: 0.95),
                    Color(red: 0.96, green: 0.58, blue: 0.68),
                    Color(red: 0.24, green: 0.68, blue: 0.92),
                    Color(red: 0.26, green: 0.76, blue: 0.62),
                    Color(red: 0.96, green: 0.75, blue: 0.30)
                ],
                incomeTint: incomeTint, expenseTint: expenseTint,
                destructiveFill: destructiveFill, onDestructive: onDestructive, destructiveText: destructiveText,
                warningTint: warningTint,
                widgetGradient: [Color(red: 0.25, green: 0.16, blue: 0.47), Color(red: 0.11, green: 0.08, blue: 0.23)]
            )

        case .berry:
            let accent = dark
                ? Color(red: 1.00, green: 0.51, blue: 0.67)
                : Color(red: 0.72, green: 0.15, blue: 0.36)
            let highlight = dark
                ? Color(red: 0.98, green: 0.44, blue: 0.64)
                : Color(red: 0.82, green: 0.18, blue: 0.42)
            return AppThemePalette(
                preset: preset, colorScheme: colorScheme,
                headerGradient: dark
                    ? [Color(red: 0.33, green: 0.11, blue: 0.19), Color(red: 0.16, green: 0.08, blue: 0.11), canvas]
                    : [Color(red: 1.00, green: 0.76, blue: 0.84), Color(red: 1.00, green: 0.94, blue: 0.96), canvas],
                headerInk: headerInk, canvas: canvas, cardSurface: cardSurface,
                cardBorder: cardBorder, elevatedRow: elevatedRow,
                accent: accent, onAccent: onAccent, accentSoft: accent.opacity(dark ? 0.18 : 0.12),
                highlightBar: highlight,
                pillActiveBackground: pillActiveBackground, pillActiveForeground: pillActiveForeground,
                chartPalette: [
                    Color(red: 0.91, green: 0.29, blue: 0.51),
                    Color(red: 0.98, green: 0.56, blue: 0.32),
                    Color(red: 0.55, green: 0.45, blue: 0.92),
                    Color(red: 0.19, green: 0.74, blue: 0.66),
                    Color(red: 0.95, green: 0.75, blue: 0.28)
                ],
                incomeTint: incomeTint, expenseTint: expenseTint,
                destructiveFill: destructiveFill, onDestructive: onDestructive, destructiveText: destructiveText,
                warningTint: warningTint,
                widgetGradient: [Color(red: 0.45, green: 0.12, blue: 0.25), Color(red: 0.20, green: 0.06, blue: 0.12)]
            )

        case .graphite:
            let accent = dark
                ? Color(red: 0.84, green: 0.86, blue: 0.89)
                : Color(red: 0.10, green: 0.11, blue: 0.12)
            let highlight = dark
                ? Color(red: 0.76, green: 0.80, blue: 0.84)
                : Color(red: 0.18, green: 0.20, blue: 0.22)
            return AppThemePalette(
                preset: preset, colorScheme: colorScheme,
                headerGradient: dark
                    ? [Color(red: 0.17, green: 0.18, blue: 0.20), Color(red: 0.10, green: 0.11, blue: 0.12), canvas]
                    : [Color(red: 0.86, green: 0.88, blue: 0.91), Color(red: 0.95, green: 0.96, blue: 0.97), canvas],
                headerInk: headerInk, canvas: canvas, cardSurface: cardSurface,
                cardBorder: cardBorder, elevatedRow: elevatedRow,
                accent: accent, onAccent: onAccent, accentSoft: accent.opacity(dark ? 0.16 : 0.08),
                highlightBar: highlight,
                pillActiveBackground: pillActiveBackground, pillActiveForeground: pillActiveForeground,
                chartPalette: [
                    dark ? Color(red: 0.72, green: 0.76, blue: 0.82) : Color(red: 0.22, green: 0.25, blue: 0.29),
                    Color(red: 0.88, green: 0.64, blue: 0.24),
                    Color(red: 0.25, green: 0.56, blue: 0.74),
                    Color(red: 0.26, green: 0.64, blue: 0.49),
                    Color(red: 0.56, green: 0.60, blue: 0.66)
                ],
                incomeTint: incomeTint, expenseTint: expenseTint,
                destructiveFill: destructiveFill, onDestructive: onDestructive, destructiveText: destructiveText,
                warningTint: warningTint,
                widgetGradient: [Color(red: 0.16, green: 0.18, blue: 0.20), Color(red: 0.07, green: 0.08, blue: 0.09)]
            )
        }
    }
}

/// Manages active theme preset and appearance mode with UserDefaults persistence and optional
/// App Group mirroring for Home Screen widgets.
@MainActor
final class ThemeStore: ObservableObject {
    nonisolated static let presetStorageKey = "jizhang.theme.preset"
    nonisolated static let appearanceStorageKey = "jizhang.theme.appearance"

    static let shared = ThemeStore()

    @Published var preset: AppThemePreset {
        didSet {
            guard preset != oldValue else { return }
            persistPreset()
        }
    }

    @Published var appearance: AppAppearanceMode {
        didSet {
            guard appearance != oldValue else { return }
            defaults.set(appearance.rawValue, forKey: Self.appearanceStorageKey)
        }
    }

    private let defaults: UserDefaults
    private let sharedDefaults: UserDefaults?
    private let reloadWidgets: () -> Void

    init(
        defaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults? = AppTheme.defaultSharedDefaults(),
        reloadWidgets: (() -> Void)? = nil
    ) {
        self.defaults = defaults
        self.sharedDefaults = sharedDefaults
        self.reloadWidgets = reloadWidgets ?? ThemeStore.defaultWidgetReload
        if let raw = defaults.string(forKey: Self.presetStorageKey),
           let saved = AppThemePreset(rawValue: raw) {
            self.preset = saved
        } else {
            self.preset = .lime
        }
        if let raw = defaults.string(forKey: Self.appearanceStorageKey),
           let saved = AppAppearanceMode(rawValue: raw) {
            self.appearance = saved
        } else {
            self.appearance = .system
        }
    }

    var activeAccent: Color {
        Color(uiColor: preset.dynamicAccentUIColor)
    }

    private func persistPreset() {
        defaults.set(preset.rawValue, forKey: Self.presetStorageKey)
        if let sharedDefaults {
            sharedDefaults.set(preset.rawValue, forKey: Self.presetStorageKey)
            reloadWidgets()
        }
    }

    private static func defaultWidgetReload() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}

private struct JizhangThemePresetKey: EnvironmentKey {
    static let defaultValue: AppThemePreset = .lime
}

extension EnvironmentValues {
    var jizhangThemePreset: AppThemePreset {
        get { self[JizhangThemePresetKey.self] }
        set { self[JizhangThemePresetKey.self] = newValue }
    }
}

/// Shared compatibility surface for legacy accent call sites and widget theme lookup.
enum AppTheme {
    static var accent: Color {
        let preset = AppThemePreset(rawValue: UserDefaults.standard.string(forKey: ThemeStore.presetStorageKey) ?? "") ?? .lime
        return Color(uiColor: preset.dynamicAccentUIColor)
    }

    static func defaultSharedDefaults() -> UserDefaults? {
        guard FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: LedgerWidgetSnapshotStore.appGroupIdentifier
        ) != nil else { return nil }
        return UserDefaults(suiteName: LedgerWidgetSnapshotStore.appGroupIdentifier)
    }

    static func sharedWidgetPreset(defaults: UserDefaults? = AppTheme.defaultSharedDefaults()) -> AppThemePreset {
        guard let raw = defaults?.string(forKey: ThemeStore.presetStorageKey),
              let preset = AppThemePreset(rawValue: raw) else {
            return .lime
        }
        return preset
    }
}
