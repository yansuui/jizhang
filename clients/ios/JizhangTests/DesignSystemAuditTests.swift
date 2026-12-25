import SwiftUI
import UIKit
import XCTest
@testable import Jizhang

final class DesignSystemAuditTests: XCTestCase {
    func testReduceMotionDisablesSpatialAnimations() {
        XCTAssertNil(AppMotion.resolve(AppMotion.smooth, reduceMotion: true))
        XCTAssertNil(AppMotion.resolveMotion(AppMotion.snappy, reduceMotion: true))
        XCTAssertNotNil(AppMotion.resolve(AppMotion.smooth, reduceMotion: false))
    }

    @MainActor
    func testAtmosphericSubtitleExpandsInsteadOfOverlappingTheNextCard() {
        let subtitle = "在这里管理每月收入、支出和四用途资金，让所有账目清晰可见。"
        let regular = UIHostingController(rootView:
            AtmosphericHeaderBackdrop(height: 44, subtitle: subtitle)
                .environment(\.dynamicTypeSize, .large)
        )
        let accessible = UIHostingController(rootView:
            AtmosphericHeaderBackdrop(height: 44, subtitle: subtitle)
                .environment(\.dynamicTypeSize, .accessibility3)
        )
        for width in [CGFloat(320), 375] {
            let proposal = CGSize(width: width, height: 1_000)
            let regularSize = regular.sizeThatFits(in: proposal)
            let accessibleSize = accessible.sizeThatFits(in: proposal)
            XCTAssertGreaterThan(accessibleSize.height, 44, "The subtitle must not be constrained to the old fixed 44pt header")
            XCTAssertGreaterThan(accessibleSize.height, regularSize.height, "Dynamic Type must reserve additional flow height")
        }
    }

    @MainActor
    func testCompactPrimaryAndSecondaryActionsKeepMinimumTouchHeight() {
        let primary = UIHostingController(rootView:
            Button("保存") {}.buttonStyle(.jizhangProminentCompact)
        )
        let secondary = UIHostingController(rootView:
            Button("取消") {}.buttonStyle(.jizhangSecondaryCompact)
        )
        let proposal = CGSize(width: 160, height: 1_000)
        XCTAssertGreaterThanOrEqual(primary.sizeThatFits(in: proposal).height, 44)
        let primarySize = primary.sizeThatFits(in: proposal)
        let secondarySize = secondary.sizeThatFits(in: proposal)
        XCTAssertGreaterThanOrEqual(secondarySize.height, 44)
        XCTAssertEqual(primarySize.height, secondarySize.height, accuracy: 0.5, "Adjacent primary and secondary actions must not jump in height")
    }

    func testTranslucentForegroundContrastIncludesTheUnderlyingSurface() {
        let faintInk = UIColor.black.withAlphaComponent(0.1)
        let ratio = AppThemePalette.contrastRatio(foreground: faintInk, background: .white)
        XCTAssertGreaterThan(ratio, 1)
        XCTAssertLessThan(ratio, 1.3, "Ten-percent black on white cannot have the contrast of solid black")
        let palette = AppThemePreset.lime.palette(for: .light)
        let adjusted = palette.readableTint(.black.opacity(0.1), on: .white, minimumContrast: 4.5)
        XCTAssertGreaterThanOrEqual(AppThemePalette.contrastRatio(foreground: UIColor(adjusted), background: .white), 4.5)
    }

    func testMidtoneBackgroundsCanReachNormalTextContrast() {
        for scheme in [ColorScheme.light, .dark] {
            let palette = AppThemePreset.lime.palette(for: scheme)
            for level in 0...255 {
                let value = Double(level) / 255
                let fill = Color(red: value, green: value, blue: value)
                let ink = AppThemePalette.contrastingInk(on: fill)
                let adjusted = palette.readableTint(fill, on: fill, minimumContrast: 4.5)
                for foreground in [ink, adjusted] {
                    XCTAssertGreaterThanOrEqual(AppThemePalette.contrastRatio(
                        foreground: UIColor(foreground), background: UIColor(fill)), 4.5, "Gray level \(level)")
                }
            }
        }
    }

    func testReadableTintCompositesTranslucentChipBackgroundOverTheCard() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = preset.palette(for: scheme)
                let adjusted = palette.readableTint(.white, on: palette.accentSoft, minimumContrast: 4.5)
                let background = Self.composited(UIColor(palette.accentSoft), on: UIColor(palette.cardSurface))
                XCTAssertGreaterThanOrEqual(AppThemePalette.contrastRatio(foreground: UIColor(adjusted), background: background), 4.5)
            }
        }
    }

    func testAccentLabelsStayReadableOverTranslucentChipsOnEverySurface() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = preset.palette(for: scheme)
                let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
                let ink = preset.dynamicAccentUIColor.resolvedColor(with: traits)
                for surface in [palette.cardSurface, palette.canvas, palette.elevatedRow] {
                    let fill = Self.composited(UIColor(palette.accentSoft), on: UIColor(surface))
                    for foreground in [ink, UIColor(palette.accent)] {
                        XCTAssertGreaterThanOrEqual(
                            AppThemePalette.contrastRatio(foreground: foreground, background: fill),
                            4.5, "\(preset.rawValue) \(scheme) accent text on a tinted chip"
                        )
                    }
                }
            }
        }
    }

    func testStatusBadgeInkRemainsReadableOnItsOwnTintedSurface() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = preset.palette(for: scheme)
                for tint in [palette.incomeTint, palette.warningTint, palette.expenseTint] + palette.chartPalette {
                    let colors = StatusBadgeColors(color: tint, palette: palette)
                    for surface in [palette.cardSurface, palette.elevatedRow] {
                        let background = Self.composited(UIColor(colors.fill), on: UIColor(surface))
                        XCTAssertGreaterThanOrEqual(
                            AppThemePalette.contrastRatio(foreground: UIColor(colors.ink), background: background),
                            4.5, "\(preset.rawValue) \(scheme) status ink is unreadable after the tinted background is composited"
                        )
                    }
                }
            }
        }
    }

    private static func composited(_ foreground: UIColor, on background: UIColor) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        foreground.getRed(&r, green: &g, blue: &b, alpha: &alpha)
        background.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        return UIColor(red: r * alpha + br * (1 - alpha),
                       green: g * alpha + bg * (1 - alpha),
                       blue: b * alpha + bb * (1 - alpha), alpha: 1)
    }

    func testErrorAndRetryInkRemainReadableWithoutDoubleTintCompositing() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = preset.palette(for: scheme)
                let colors = LedgerErrorColors(palette: palette)
                for surface in [palette.cardSurface, palette.canvas, palette.elevatedRow] {
                    let background = Self.composited(UIColor(colors.cardTint), on: UIColor(surface))
                    XCTAssertGreaterThanOrEqual(AppThemePalette.contrastRatio(foreground: UIColor(colors.ink), background: background), 4.5)
                    let retryBackground = Self.composited(UIColor(colors.retryFill), on: background)
                    XCTAssertGreaterThanOrEqual(AppThemePalette.contrastRatio(foreground: UIColor(colors.ink), background: retryBackground), 4.5)
                }
            }
        }
    }

    func testIconInkRemainsVisibleOnItsTintedTileAndElevatedRows() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = preset.palette(for: scheme)
                for tint in [palette.incomeTint, palette.expenseTint, Color(white: 0.47), palette.cardSurface] + palette.chartPalette {
                    let colors = LedgerSymbolColors(color: tint, palette: palette)
                    for surface in [palette.cardSurface, palette.elevatedRow] {
                        let background = Self.composited(UIColor(colors.fill), on: UIColor(surface))
                        XCTAssertGreaterThanOrEqual(AppThemePalette.contrastRatio(foreground: UIColor(colors.ink), background: background), 3.0)
                    }
                }
            }
        }
    }

    @MainActor
    func testSingleCharacterCompactActionsKeepMinimumTouchWidth() {
        let primary = UIHostingController(rootView: Button("x") {}.buttonStyle(.jizhangProminentCompact))
        let secondary = UIHostingController(rootView: Button("x") {}.buttonStyle(.jizhangSecondaryCompact))
        let proposal = CGSize(width: 1_000, height: 1_000)
        XCTAssertGreaterThanOrEqual(primary.sizeThatFits(in: proposal).width, 44)
        XCTAssertGreaterThanOrEqual(secondary.sizeThatFits(in: proposal).width, 44)
    }

    func testBrandSymbolsRemainVisibleOnThemedCards() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = preset.palette(for: scheme)
                for (name, type) in [("微信", 4), ("支付宝", 3), ("招商银行", 2), ("上海银行", 1), ("农业银行", 1), ("现金", 0)] {
                    let tint = AccountBrandColor.color(name: name, type: type, fallbackIndex: 0, palette: palette)
                    XCTAssertGreaterThanOrEqual(
                        AppThemePalette.contrastRatio(foreground: UIColor(tint), background: UIColor(palette.cardSurface)),
                        3.0, "\(preset.rawValue) \(scheme) \(name) symbol is not visible"
                    )
                }
            }
        }
    }

    func testCachedDateFormattersKeepBeijingTimeAcrossConcurrentCalls() {
        let timestamp: Int64 = 1_704_038_400_000
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            XCTAssertEqual(LedgerFormat.date(timestamp), "2024年1月1日")
            XCTAssertEqual(LedgerFormat.date(timestamp, time: true), "2024年1月1日 00:00")
            XCTAssertEqual(LedgerFormat.timeOnly(timestamp), "00:00")
            XCTAssertEqual(LedgerFormat.dayKey(timestamp), "2024-01-01")
        }
    }
}
