import SwiftUI
import XCTest
@testable import Jizhang

final class AppThemeTests: XCTestCase {
    func testAllSixPresetsProvideCompleteLightAndDarkPalettes() {
        XCTAssertEqual(AppThemePreset.allCases.count, 6)
        for preset in AppThemePreset.allCases {
            XCTAssertFalse(preset.displayName.isEmpty)
            XCTAssertFalse(preset.tagline.isEmpty)
            for scheme in [ColorScheme.light, ColorScheme.dark] {
                let palette = preset.palette(for: scheme)
                XCTAssertGreaterThanOrEqual(palette.headerGradient.count, 2)
                XCTAssertEqual(palette.chartPalette.count, 5)
                XCTAssertGreaterThanOrEqual(palette.widgetGradient.count, 2)
                for purpose in LedgerPurpose.allCases {
                    _ = palette.purposeColor(purpose)
                }
            }
        }
    }

    @MainActor
    func testThemeStorePersistsWithoutAppGroupContainer() {
        let suiteName = "AppThemeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var widgetReloads = 0
        let store = ThemeStore(defaults: defaults, sharedDefaults: nil, reloadWidgets: { widgetReloads += 1 })
        XCTAssertEqual(store.preset, .lime)
        XCTAssertEqual(store.appearance, .system)

        store.preset = .sunset
        store.appearance = .dark
        XCTAssertEqual(widgetReloads, 0, "No App Group means no spurious widget reload claim")

        let restored = ThemeStore(defaults: defaults, sharedDefaults: nil, reloadWidgets: {})
        XCTAssertEqual(restored.preset, .sunset)
        XCTAssertEqual(restored.appearance, .dark)
    }

    @MainActor
    func testThemeStoreMirrorsToSharedDefaultsAndReloadsWidgetsWhenAvailable() {
        let localSuite = "AppThemeTests.local.\(UUID().uuidString)"
        let sharedSuite = "AppThemeTests.shared.\(UUID().uuidString)"
        let local = UserDefaults(suiteName: localSuite)!
        let shared = UserDefaults(suiteName: sharedSuite)!
        defer {
            local.removePersistentDomain(forName: localSuite)
            shared.removePersistentDomain(forName: sharedSuite)
        }

        var reloads = 0
        let store = ThemeStore(defaults: local, sharedDefaults: shared, reloadWidgets: { reloads += 1 })
        store.preset = .lavender
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(AppTheme.sharedWidgetPreset(defaults: shared), .lavender)

        // Corrupted raw value must safely fall back to .lime.
        shared.set("unknown-preset", forKey: ThemeStore.presetStorageKey)
        XCTAssertEqual(AppTheme.sharedWidgetPreset(defaults: shared), .lime)
        XCTAssertEqual(AppTheme.sharedWidgetPreset(defaults: nil), .lime)
    }

    func testEnvironmentDefaultResolvesWithoutStore() {
        let values = EnvironmentValues()
        XCTAssertEqual(values.jizhangThemePreset, .lime)
        XCTAssertNil(AppAppearanceMode.system.colorScheme)
        XCTAssertEqual(AppAppearanceMode.light.colorScheme, .light)
        XCTAssertEqual(AppAppearanceMode.dark.colorScheme, .dark)
    }

    func testDataVisualizationClampingAndZeroSafety() {
        XCTAssertEqual(CursorProgressBar.normalizedProgress(.nan), 0)
        XCTAssertEqual(CursorProgressBar.normalizedProgress(.infinity), 0)
        XCTAssertEqual(CursorProgressBar.normalizedProgress(-0.5), 0)
        XCTAssertEqual(CursorProgressBar.normalizedProgress(0.42), 0.42, accuracy: 0.0001)
        XCTAssertEqual(CursorProgressBar.normalizedProgress(1.8), 1)

        XCTAssertEqual(SegmentedRatioBar.normalizedWeights([]), [])
        XCTAssertEqual(SegmentedRatioBar.normalizedWeights([0, 0, -10]), [])
        let weights = SegmentedRatioBar.normalizedWeights([30, 70, -5, .nan])
        XCTAssertEqual(weights.count, 4)
        XCTAssertEqual(weights[0], 0.3, accuracy: 0.0001)
        XCTAssertEqual(weights[1], 0.7, accuracy: 0.0001)
        XCTAssertEqual(weights[2], 0, accuracy: 0.0001)
        XCTAssertEqual(weights[3], 0, accuracy: 0.0001)

        // Skewed tiny slices must never overflow usableWidth, and zero width stays zero.
        let skewed = SegmentedRatioBar.segmentWidths(weights: [0.96, 0.01, 0.01, 0.01, 0.01], usableWidth: 300)
        XCTAssertEqual(skewed.count, 5)
        XCTAssertEqual(skewed.reduce(0, +), 300, accuracy: 0.01)
        XCTAssertTrue(skewed.allSatisfy { $0 >= 6 })

        let zeroWidth = SegmentedRatioBar.segmentWidths(weights: [0.5, 0.5], usableWidth: 0)
        XCTAssertEqual(zeroWidth, [0, 0])
    }

    func testSegmentedRatioWeightsDoNotOverflowForLargeFiniteValues() {
        let weights = SegmentedRatioBar.normalizedWeights([.greatestFiniteMagnitude, .greatestFiniteMagnitude, 0])
        XCTAssertEqual(weights.count, 3)
        XCTAssertEqual(weights[0], 0.5, accuracy: 0.0001)
        XCTAssertEqual(weights[1], 0.5, accuracy: 0.0001)
        XCTAssertEqual(weights[2], 0)
        XCTAssertEqual(SegmentedRatioBar.segmentWidths(weights: [0.5, 0.5], usableWidth: .infinity), [0, 0])
    }

    func testSemanticTextRemainsReadableOnElevatedRows() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = preset.palette(for: scheme)
                for tint in [palette.incomeTint, palette.expenseTint, palette.warningTint] {
                    XCTAssertGreaterThanOrEqual(
                        AppThemePalette.contrastRatio(foreground: UIColor(tint), background: UIColor(palette.elevatedRow)),
                        4.5, "\(preset.rawValue) \(scheme) semantic text is unreadable on elevated rows"
                    )
                }
            }
        }
    }

    func testReadableTintUsesTheActualBackgroundNotOnlyTheAppearance() {
        let palette = AppThemePreset.lime.palette(for: .light)
        let adjusted = palette.readableTint(.black, on: .black, minimumContrast: 4.5)
        XCTAssertGreaterThanOrEqual(
            AppThemePalette.contrastRatio(foreground: UIColor(adjusted), background: .black), 4.5
        )
    }

    func testChartColorHandlesIntMinSafely() {
        let palette = AppThemePreset.lime.palette(for: .light)
        _ = palette.chartColor(at: Int.min)
        _ = palette.chartColor(at: -1)
        _ = palette.chartColor(at: 0)
        _ = palette.chartColor(at: Int.max)
    }

    func testItemThumbnailCacheKeyIsolatesAccountAndRevision() {
        let accountA = UUID()
        let accountB = UUID()
        let keyA1 = ItemThumbnailCache.cacheKey(apiIdentity: accountA, itemID: "item-1", updatedAt: 100)
        let keyA2 = ItemThumbnailCache.cacheKey(apiIdentity: accountA, itemID: "item-1", updatedAt: 200)
        let keyB1 = ItemThumbnailCache.cacheKey(apiIdentity: accountB, itemID: "item-1", updatedAt: 100)
        XCTAssertNotEqual(keyA1, keyA2)
        XCTAssertNotEqual(keyA1, keyB1)
    }

    func testAllThemeButtonColorPairsMeetWCAGContrast() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, ColorScheme.dark] {
                let palette = preset.palette(for: scheme)
                let accentRatio = AppThemePalette.contrastRatio(
                    foreground: UIColor(palette.onAccent),
                    background: UIColor(palette.accent)
                )
                XCTAssertGreaterThanOrEqual(
                    accentRatio, 4.5,
                    "\(preset.rawValue) \(scheme) accent/onAccent contrast \(accentRatio) < 4.5"
                )

                let destructiveRatio = AppThemePalette.contrastRatio(
                    foreground: UIColor(palette.onDestructive),
                    background: UIColor(palette.destructiveFill)
                )
                XCTAssertGreaterThanOrEqual(
                    destructiveRatio, 4.5,
                    "\(preset.rawValue) \(scheme) destructive contrast \(destructiveRatio) < 4.5"
                )

                let pillRatio = AppThemePalette.contrastRatio(
                    foreground: UIColor(palette.pillActiveForeground),
                    background: UIColor(palette.pillActiveBackground)
                )
                XCTAssertGreaterThanOrEqual(
                    pillRatio, 4.5,
                    "\(preset.rawValue) \(scheme) pill contrast \(pillRatio) < 4.5"
                )

                for color in palette.chartPalette {
                    let ink = AppThemePalette.contrastingInk(on: color)
                    let ratio = AppThemePalette.contrastRatio(foreground: UIColor(ink), background: UIColor(color))
                    XCTAssertGreaterThanOrEqual(
                        ratio, 4.0,
                        "\(preset.rawValue) \(scheme) chart icon contrast \(ratio) < 4.0"
                    )
                }
            }
        }
    }

    func testCriticalAccentTokensKeepVisibleContrast() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, ColorScheme.dark] {
                let palette = preset.palette(for: scheme)
                let card = UIColor(palette.cardSurface)
                let canvas = UIColor(palette.canvas)
                let label = "\(preset.rawValue) \(scheme)"

                let highlightRatio = AppThemePalette.contrastRatio(
                    foreground: UIColor(palette.highlightBar),
                    background: canvas
                )
                XCTAssertGreaterThanOrEqual(
                    highlightRatio, 3.0,
                    "\(label) highlightBar on canvas \(highlightRatio) < 3.0"
                )

                let warningRatio = AppThemePalette.contrastRatio(
                    foreground: UIColor(palette.warningTint),
                    background: card
                )
                XCTAssertGreaterThanOrEqual(
                    warningRatio, 4.5,
                    "\(label) warningTint on card \(warningRatio) < 4.5"
                )

                let expenseRatio = AppThemePalette.contrastRatio(
                    foreground: UIColor(palette.expenseTint),
                    background: card
                )
                XCTAssertGreaterThanOrEqual(
                    expenseRatio, 4.5,
                    "\(label) expenseTint on card \(expenseRatio) < 4.5"
                )
            }
        }

        // The graphite primary chart tone previously disappeared into dark card surfaces.
        let graphiteDark = AppThemePreset.graphite.palette(for: .dark)
        let chartRatio = AppThemePalette.contrastRatio(
            foreground: UIColor(graphiteDark.chartPalette[0]),
            background: UIColor(graphiteDark.cardSurface)
        )
        XCTAssertGreaterThanOrEqual(chartRatio, 3.0, "graphite dark chartPalette[0] \(chartRatio) < 3.0")
    }

    func testReadableTintClampsUnreadableColors() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, ColorScheme.dark] {
                let palette = preset.palette(for: scheme)
                // A foreground identical to the card is the worst case: it must be pushed
                // just far enough toward the readable ink to clear the requested ratio.
                let adjusted = palette.readableTint(palette.cardSurface, minimumContrast: 3.2)
                let ratio = AppThemePalette.contrastRatio(
                    foreground: UIColor(adjusted),
                    background: UIColor(palette.cardSurface)
                )
                XCTAssertGreaterThanOrEqual(
                    ratio, 3.2,
                    "\(preset.rawValue) \(scheme) readableTint \(ratio) < 3.2"
                )

                // Colors that already pass must be returned unchanged.
                let readable = palette.isDark ? Color.white : Color.black
                XCTAssertEqual(
                    palette.readableTint(readable, minimumContrast: 3.2),
                    readable,
                    "\(preset.rawValue) \(scheme) readableTint changed an already-readable color"
                )
            }
        }
    }
}
