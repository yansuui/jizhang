# iOS 全应用「有数风格 + iOS 26 原生液态玻璃」UI、布局与动效重构 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Overhaul the entire iOS client (`clients/ios/`) with a curated 6-theme Youshu-inspired visual/layout/motion system, native iOS 26 collapsible Liquid Glass tab navigation (with iOS 17–18 graceful fallback), synchronized home-screen widget theming, and a `macos-26` + Xcode 26 CI pipeline.

**Architecture:** Build a zero-dependency shared Theme Engine (`Shared/AppTheme.swift`) bridged via a safe SwiftUI `EnvironmentKey` (`\.jizhangThemePreset`, default `.lime`) so standalone tests, sheets, and widgets can never crash on missing environment objects. Layer modular Design System primitives under `Jizhang/Core/DesignSystem/` (motion curves, iOS 26 `.glassEffect`/`GlassEffectContainer` wrappers, elastic atmospheric headers, sliding filter bars, cursor progress bars, segmented ratio bars), upgrade `MainTabView` and `.github/workflows/ios.yml` to Xcode 26 / iOS 26 SDK, and refactor every top-level and secondary SwiftUI view without altering any accounting invariant, API contract, or session isolation store.

**Tech Stack:** Swift 5, SwiftUI (iOS 17.0 deployment floor, iOS 26 SDK features guarded by `#available(iOS 26.0, *)`), Swift Charts, WidgetKit, XCTest, Python 3 (`clients/ios/scripts/generate_project.py`), GitHub Actions (`macos-26`).

**Spec:** `docs/superpowers/specs/2026-12-23-ios-youshu-liquid-glass-redesign-design.md`

## Global Constraints

- Minimum iOS deployment target stays **iOS 17.0**; every iOS 26 API (`Tab` + `.tabBarMinimizeBehavior(.onScrollDown)`, `.glassEffect`, `GlassEffectContainer`, `.glassEffectID`, `.scrollEdgeEffectStyle`) MUST be guarded with `if #available(iOS 26.0, *)`.
- Zero third-party dependencies (Apple system frameworks only).
- Every monetary value stays `Int64` cents and every date stays epoch milliseconds; never compute balances, daily summaries, category ratios, or four-purpose totals client-side to replace server responses.
- Preserve `APIClient.identity` session isolation (including any in-memory item thumbnail cache), `ledgerRevision` refresh broadcasts, `NativePresentationQueue`, `JizhangDeepLink`, and all existing `accessibilityIdentifier` strings (`bill-filters`, `bill-day-summary`, `bill-detail-card`, `bill-detail-close`, `plan.addIncome`, `plan.history`, `plan.editRatios`).
- Never require a paid Apple Developer App Group entitlement for app functionality: persist theme state in `UserDefaults.standard`, mirroring to `group.com.yansuu1.jizhang.ios` only when available.
- Respect `@Environment(\.accessibilityReduceMotion)` in all custom animations.
- After adding, removing, or moving any `.swift` file under `clients/ios/`, run `python3 clients/ios/scripts/generate_project.py` to keep `Jizhang.xcodeproj/project.pbxproj` in sync.
- Local host is Windows (`win32`), so `xcodebuild` cannot run locally; local verification validates Swift syntax/project generation (`generate_project.py`, static symbol checks) and full XCTest + `Release-iphoneos` IPA + iOS 26 simulator `launch.png` runs on GitHub Actions (`macos-26`).

## Review Focus

1. **Standalone preview/test rendering without root `ThemeStore` injection** (e.g., `LedgerBillStatisticsPreviewTests` renders `LedgerDaySummaryHeader` inside a bare `UIHostingController`): views must read `@Environment(\.jizhangThemePreset)` with a safe `.lime` default instead of force-requiring `@EnvironmentObject`, preventing runtime crashes. Pinned in Task 1 (`AppThemeTests.testEnvironmentDefaultResolvesWithoutStore`) and verified in `LedgerBillStatisticsPreviewTests`.
2. **Free Sideloadly signing with no App Group entitlement**: `ThemeStore` must still persist and restore selected preset + appearance mode via `UserDefaults.standard` when the App Group suite is `nil`, and widget theme loading must fall back cleanly to `.lime`. Pinned in Task 1 (`AppThemeTests.testThemeStorePersistsWithoutAppGroupContainer`).
3. **Cross-account item photo leakage in `LedgerItemsView` thumbnail cache**: switching accounts (different `api.identity`) or updating an item photo (`updatedAt` change) must never display a stale or another user's cached photo. Pinned in Task 7 (`AppThemeTests.testItemThumbnailCacheKeyIsolatesAccountAndRevision`).
4. **Zero-denominator / negative-balance rendering in `SegmentedRatioBar` and `CursorProgressBar`**: empty data, all-zero balances, negative four-purpose balances, or `heldDays == 0` must never produce `NaN`, negative widths, or SwiftUI layout assertions. Pinned in Task 2 (`AppThemeTests.testDataVisualizationClampingAndZeroSafety`).
5. **Bills single-toolbar & daily-summary error integrity after moving from `List` to `ScrollView`**: `BillsView` must keep its single non-conflicting toolbar (leading「识图」+ trailing「+」when `onRecord != nil`; trailing「识图」when pushed), retain `dailySummaryStatus` error/unavailable messaging, and keep pagination (`加载更多`) disabled during loading. Pinned in Task 5.

---

### Task 1: Theme Engine, 6 Curated Palettes, Widget Sync & `AppThemeTests`

**Files:**
- Modify: `clients/ios/Shared/AppTheme.swift`
- Modify: `clients/ios/Shared/LedgerWidgetViews.swift`
- Create: `clients/ios/JizhangTests/AppThemeTests.swift`

**Interfaces:**
- Consumes: `LedgerWidgetSnapshotStore.appGroupIdentifier` (`Shared/LedgerWidgetSnapshot.swift`), `LedgerPurpose` (`Shared/LedgerPurpose.swift`)
- Produces:
  - `enum AppThemePreset: String, CaseIterable, Identifiable, Codable` (`.lime`, `.sky`, `.sunset`, `.lavender`, `.berry`, `.graphite`)
  - `enum AppAppearanceMode: String, CaseIterable, Identifiable, Codable` (`.system`, `.light`, `.dark`) with `var colorScheme: ColorScheme?`
  - `struct AppThemePalette` with `headerGradient: [Color]`, `headerInk: Color`, `canvas: Color`, `cardSurface: Color`, `cardBorder: Color`, `elevatedRow: Color`, `accent: Color`, `accentSoft: Color`, `pillActiveBackground: Color`, `pillActiveForeground: Color`, `chartPalette: [Color]` (count == 5), `incomeTint: Color`, `expenseTint: Color`, `warningTint: Color`, `widgetGradient: [Color]`, `func purposeColor(_ purpose: LedgerPurpose) -> Color`
  - `@MainActor final class ThemeStore: ObservableObject` (`static let shared`, `@Published var preset: AppThemePreset`, `@Published var appearance: AppAppearanceMode`, `init(defaults:sharedDefaults:reloadWidgets:)`)
  - `EnvironmentValues.jizhangThemePreset: AppThemePreset` (default `.lime`)
  - `AppTheme.accent: Color` (backwards-compatible static accessor) and `AppTheme.sharedWidgetPreset(defaults:)`

- [ ] **Step 1: Write `clients/ios/JizhangTests/AppThemeTests.swift` covering theme palettes, persistence without App Group, environment default, and Review Focus items 1 & 2**

```swift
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
}
```

- [ ] **Step 2: Implement `clients/ios/Shared/AppTheme.swift`**

Write full `AppThemePreset` (all 6 themes with exact light/dark hex-calibrated RGB tokens from spec Section 3.1.1), `AppAppearanceMode`, `AppThemePalette`, `ThemeStore` (with `WidgetCenter` `#if canImport(WidgetKit)` reload when `sharedDefaults != nil`), `EnvironmentValues.jizhangThemePreset`, and backwards-compatible `AppTheme.accent` + `AppTheme.sharedWidgetPreset(defaults:)`.

Key implementation details to preserve:
- `AppTheme.swift` is compiled into BOTH `Jizhang` AND `JizhangWidgets` targets (see `generate_project.py` lines 94–95), so it MUST only import `SwiftUI`, `UIKit`, `Foundation`, and `#if canImport(WidgetKit) import WidgetKit #endif`, and MUST NOT reference app-only types like `APIClient` or `LedgerItem`.
- `AppTheme.accent` reads `ThemeStore.currentAccentColor` (falling back to `.lime` accent) so every legacy call site automatically follows the active theme.

- [ ] **Step 3: Update `clients/ios/Shared/LedgerWidgetViews.swift` to follow `AppTheme.sharedWidgetPreset()`**

Update `LedgerWidgetBackground` and `LedgerWidgetPalette.color(_:)` to pull `widgetGradient` and `purposeColor(_:)` from `AppTheme.sharedWidgetPreset().palette(for: .dark)` while keeping zero-argument `LedgerWidgetBackground()` and `LedgerWidgetPalette.color(_:)` signatures intact so `LedgerWidgetTests` compiles and passes unchanged.

- [ ] **Step 4: Sync Xcode project and verify clean generation**

Run: `python3 clients/ios/scripts/generate_project.py`
Expected: Exits 0, registers `JizhangTests/AppThemeTests.swift` in `Jizhang.xcodeproj/project.pbxproj`.

---

### Task 2: Design System Core — Motion, Liquid Glass, Atmospheric Header & Data Viz Components

**Files:**
- Create: `clients/ios/Jizhang/Core/DesignSystem/MotionSystem.swift`
- Create: `clients/ios/Jizhang/Core/DesignSystem/LiquidGlass.swift`
- Create: `clients/ios/Jizhang/Core/DesignSystem/AtmosphericHeader.swift`
- Create: `clients/ios/Jizhang/Core/DesignSystem/DataVisualizationComponents.swift`
- Modify: `clients/ios/JizhangTests/AppThemeTests.swift` (add data visualization math clamping tests for Review Focus item 4)

**Interfaces:**
- Consumes: `AppThemePreset`, `AppThemePalette`, `EnvironmentValues.jizhangThemePreset` (Task 1)
- Produces:
  - `enum AppMotion` (`snappy`, `smooth`, `gentle`, `func animation(_:reduceMotion:)`)
  - `struct RollingMoneyText: View` (`init(_ text: String, font: Font, color: Color)`)
  - `struct SpringCardButtonStyle: ButtonStyle`
  - `View.staggeredAppear(index: Int, visible: Bool)`
  - `View.jizhangGlassSurface<S: InsettableShape>(in: S, tint: Color? = nil, interactive: Bool = true)`
  - `struct JizhangGlassGroup<Content: View>: View` (`init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content)`)
  - `View.jizhangGlassID<ID: Hashable>(_ id: ID, in namespace: Namespace.ID)`
  - `View.jizhangSoftScrollEdge()`
  - `struct AtmosphericHeaderBackdrop: View` (`init(height: CGFloat = 176)`)
  - `struct HeroOverviewCard<Content: View>: View` (`init(topOverlap: CGFloat = -74, @ViewBuilder content: () -> Content)`)
  - `struct SlidingFilterOption<Value: Hashable>: Identifiable`
  - `enum SlidingFilterStyle { case blackPill, underline }`
  - `struct SlidingFilterBar<Value: Hashable>: View`
  - `struct CursorProgressBar: View` (`static func normalizedProgress(_ value: Double) -> Double`)
  - `struct RatioSegment: Identifiable`
  - `struct SegmentedRatioBar: View` (`static func normalizedWeights(_ values: [Double]) -> [Double]`)
  - `struct StatusBadgePill: View`

- [ ] **Step 1: Add pure-logic math tests for `CursorProgressBar` and `SegmentedRatioBar` in `AppThemeTests.swift` (Review Focus item 4)**

```swift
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
    }
```

- [ ] **Step 2: Create `clients/ios/Jizhang/Core/DesignSystem/MotionSystem.swift`**

Implement `AppMotion` (`snappy`, `smooth`, `gentle`), `RollingMoneyText` (using `.contentTransition(.numericText())` + `.monospacedDigit()` + Reduce Motion guard), `SpringCardButtonStyle` (scale `0.97` on press + soft `.sensoryFeedback` on tap), and `StaggeredAppearModifier` (capped delay `min(Double(index) * 0.035, 0.28)`).

- [ ] **Step 3: Create `clients/ios/Jizhang/Core/DesignSystem/LiquidGlass.swift`**

Implement `jizhangGlassSurface(in:tint:interactive:)`, `JizhangGlassGroup(spacing:content:)`, `jizhangGlassID(_:in:)`, and `jizhangSoftScrollEdge()` with `#available(iOS 26.0, *)` native Liquid Glass APIs (`glassEffect`, `GlassEffectContainer`, `glassEffectID`, `scrollEdgeEffectStyle`) and refined `.ultraThinMaterial` + bright specular rim fallback on iOS 17–18.

- [ ] **Step 4: Create `clients/ios/Jizhang/Core/DesignSystem/AtmosphericHeader.swift`**

Implement `AtmosphericHeaderBackdrop` (reads `GeometryReader` global/scroll-coordinate `minY` to stretch smoothly on pull-down and softly fade/blend into `palette.canvas` at the bottom edge) and `HeroOverviewCard` (pure white / dark elevated `26pt` rounded card with subtle border and ambient shadow designed to overlap the header backdrop cleanly).

- [ ] **Step 5: Create `clients/ios/Jizhang/Core/DesignSystem/DataVisualizationComponents.swift`**

Implement:
- `SlidingFilterBar` with `.blackPill` and `.underline` styles using `@Namespace` + `matchedGeometryEffect` + `.sensoryFeedback(.selection, trigger: selection)`;
- `CursorProgressBar` with animated width fill and top downward triangle cursor (`▼`) using `Canvas` or `Path` triangle;
- `SegmentedRatioBar` with rounded horizontal segments (3pt spacing, zero-safe `normalizedWeights`) and vertical-bar legend rows (`3pt × 12pt` colored indicator + title + percent + formatted amount);
- `StatusBadgePill` with `6pt` glowing dot + tinted capsule background.

- [ ] **Step 6: Sync Xcode project**

Run: `python3 clients/ios/scripts/generate_project.py`
Expected: Exits 0, registers all 4 files under `Jizhang/Core/DesignSystem/`.

---

### Task 3: CI Upgrade (`macos-26` + Xcode 26), Shared `LedgerUI` Theme Upgrade & iOS 26 Collapsible Liquid Glass `MainTabView`

**Files:**
- Modify: `.github/workflows/ios.yml`
- Modify: `clients/ios/Jizhang/App/JizhangApp.swift`
- Modify: `clients/ios/Jizhang/Features/Home/LedgerUI.swift`

**Interfaces:**
- Consumes: `ThemeStore.shared`, `AppThemePreset`, `EnvironmentValues.jizhangThemePreset`, `AppMotion`, `jizhangGlassSurface` (Tasks 1–2)
- Produces:
  - Root injection of `@StateObject private var themeStore = ThemeStore.shared`, `.environmentObject(themeStore)`, `.environment(\.jizhangThemePreset, themeStore.preset)`, `.preferredColorScheme(themeStore.appearance.colorScheme)`, `.tint(themeStore.activeAccent)`
  - iOS 26 `TabView(selection: $selectedTab)` using `Tab(..., value:)` + `.tabBarMinimizeBehavior(.onScrollDown)` with iOS 17–18 fallback
  - Theme-aware `LedgerCard`, `LedgerSymbol`, `LedgerMetric`, `LedgerErrorView`, `LedgerEmptyView`, `LedgerLoadingView`, `LedgerSectionHeading`

- [ ] **Step 1: Upgrade `.github/workflows/ios.yml` to `macos-26`**

Update `runs-on: macos-15-intel` to `runs-on: macos-26` and remove the `Select Xcode 16.4` step so the workflow uses `macos-26`'s default Xcode 26.x + iOS 26 SDK + iOS 26 simulator runtimes. Keep all artifact upload steps and permissions unchanged.

- [ ] **Step 2: Upgrade `clients/ios/Jizhang/Features/Home/LedgerUI.swift`**

Update `LedgerCard` (reads `@Environment(\.jizhangThemePreset)` & `colorScheme` to use `palette.cardSurface`, `palette.cardBorder`, subtle ambient light-mode shadow, `RoundedRectangle(cornerRadius: 24, style: .continuous)`), `LedgerSymbol` (continuous `14pt` squircle with crisp tinted soft background), `LedgerMetric` (uses `RollingMoneyText`), `LedgerEmptyView`, `LedgerErrorView`, and `LedgerLoadingView` while preserving every existing initializer signature so no call site breaks.

- [ ] **Step 3: Upgrade `clients/ios/Jizhang/App/JizhangApp.swift`**

1. In `JizhangApp`, observe `@StateObject private var themeStore = ThemeStore.shared`, inject `.environmentObject(themeStore)`, `.environment(\.jizhangThemePreset, themeStore.preset)`, `.preferredColorScheme(themeStore.appearance.colorScheme)`, and `.tint(themeStore.preset.palette(for: .light).accent)` (adaptive via dynamic `AppTheme.accent`).
2. In `MainTabView`, split `body`'s tab shell via `if #available(iOS 26.0, *)`:
   - iOS 26 branch: `TabView(selection: $selectedTab)` with 5 declarative `Tab("首页", systemImage: "house", value: JizhangTab.home)` ... `Tab("我的", systemImage: "person.crop.circle", value: JizhangTab.my)` + `.tabBarMinimizeBehavior(.onScrollDown)`.
   - iOS 17–18 branch: preserve existing `TabView(selection: $selectedTab)` + `.tabItem` + `.tag(...)`.
   - Keep `recordButton`, `reminders`, `presentation`, `workspaceCompletions`, `assistantLaunch`, `ledgerWidgetSnapshot`, and `safeAreaInset` banners completely intact (upgrading the notice banner background to `jizhangGlassSurface`).

- [ ] **Step 4: Sync Xcode project**

Run: `python3 clients/ios/scripts/generate_project.py`
Expected: Exits 0.

---

### Task 4: `HomeView` Redesign — Atmospheric Header, Overlapping Asset Overview, Monthly Ratio Bar & 2×2 Quick Grid

**Files:**
- Modify: `clients/ios/Jizhang/Features/Home/HomeView.swift`

**Interfaces:**
- Consumes: `AtmosphericHeaderBackdrop`, `HeroOverviewCard`, `RollingMoneyText`, `CursorProgressBar`, `SegmentedRatioBar`, `SpringCardButtonStyle`, `StaggeredAppearModifier`, `jizhangSoftScrollEdge` (Tasks 1–2); `LedgerItemsView`, `LedgerStatisticsView`, `PlanView`, `BillImageImportView`, `LedgerAccountsView`, `BillsView`
- Produces: Redesigned `HomeView` preserving `init(api: APIClient)` and all server data loading (`balances`, `month`, `recent`) + `ledgerRevision` refresh.

- [ ] **Step 1: Redesign `HomeView.swift`**

Implement:
- `ScrollView` over `palette.canvas` with `.jizhangSoftScrollEdge()` and `.refreshable`.
- `AtmosphericHeaderBackdrop(height: 184)` with subtle tagline ("把每一笔，记在心里。") and theme-coordinated typography.
- `HeroOverviewCard` overlapping the header:
  - Top row: "资产总览" + eye toggle button (with haptic feedback + `accessibilityLabel`) to hide/show balances.
  - Primary balance: `RollingMoneyText` (`font: .system(size: 34, weight: .bold, design: .rounded)`) with `.privacySensitive()`.
  - Divider + 2-column Assets (`总资产`) & Liabilities (`总负债`) with mini `CursorProgressBar` showing asset/liability share.
  - Up to 3 main accounts rendered inside `palette.elevatedRow` rounded inner rows (`cornerRadius: 14`) + "查看全部账户" navigation link.
- Monthly Cashflow Card (`monthSection`): large `RollingMoneyText` for income and expense + 2-color `SegmentedRatioBar` showing income vs expense ratio + server-rule footnote ("收入包含工资与退款").
- 2×2 Colorful Quick Action Grid (`LazyVGrid` 2 columns):
  1. **图片识账** (`BillImageImportView`, `doc.text.viewfinder`, `chartPalette[0]`)
  2. **四用途资金** (`PlanView`, `square.grid.2x2.fill`, `chartPalette[1]`)
  3. **收支统计** (`LedgerStatisticsView`, `chart.bar.fill`, `chartPalette[2]`)
  4. **物品陈列** (`LedgerItemsView`, `shippingbox.fill`, `chartPalette[3]`)
  Each tile uses `SpringCardButtonStyle` and staggered appear animation.
- Recent Bills Card (`recentSection`): elevated white/dark card with colorful category badges, divider rhythm, and spring detail card trigger (`selectBill`).

- [ ] **Step 2: Verify project generation & symbol consistency**

Run: `python3 clients/ios/scripts/generate_project.py`
Expected: Exits 0.

---

### Task 5: `BillsView` & `LedgerBillDetailCard` Redesign — Black-Pill Sliding Filter, Per-Day Cards & Glass Detail Actions

**Files:**
- Modify: `clients/ios/Jizhang/Features/Bills/BillsView.swift`
- Modify: `clients/ios/Jizhang/Features/Bills/LedgerBillDetailCard.swift`

**Interfaces:**
- Consumes: `AtmosphericHeaderBackdrop`, `SlidingFilterBar`, `RollingMoneyText`, `StatusBadgePill`, `SpringCardButtonStyle`, `JizhangGlassGroup`, `jizhangGlassSurface`, `jizhangSoftScrollEdge`
- Produces: Redesigned `BillsView`, `LedgerDaySummaryHeader`, and `LedgerBillDetailCard` preserving all public initializers, `LedgerBillsStore` pagination/validation, single toolbar (`识图` + `+`), and accessibility IDs (`bill-filters`, `bill-day-summary`, `bill-detail-card`, `bill-detail-close`).

- [ ] **Step 1: Redesign `BillsView.swift` (Review Focus item 5)**

Keep `LedgerBillsStore`, `LedgerTransactionPage`, `BillsView.init`, `.toolbar` (leading `识图` + trailing `+` when `onRecord != nil`, trailing `识图` when pushed), `.searchable`, `.sheet`, and `.task` unchanged.
Replace the inner `List` with a `ScrollView` + `LazyVStack(spacing: 14)` over `palette.canvas` with `.jizhangSoftScrollEdge()`:
- Subtle top atmospheric wash (`AtmosphericHeaderBackdrop(height: 112)`).
- Compact filter card (`accessibilityIdentifier("bill-filters")`):
  - `SlidingFilterBar(.blackPill)` for `全部 / 支出 / 收入`;
  - Quick date preset chips (`本月 / 上月 / 全部 / 自定义…`) + Account menu pill styled with `palette.elevatedRow`;
  - Active category/tag removable pill banner;
  - Preserve `dailySummaryStatus` verbatim (unavailable hint & server summary error).
- Per-day elevated card (`RoundedRectangle(cornerRadius: 22, style: .continuous)`):
  - Top section renders `LedgerDaySummaryHeader` (upgraded to sleek theme-aware card header while still working standalone in `LedgerBillStatisticsPreviewTests` without `ThemeStore`!);
  - Transaction rows inside the same day card separated by thin inset dividers, each wrapped in `SpringCardButtonStyle`.
- Pagination footer card with `加载更多` button (disabled while `store.loading || store.loadingMore`) and `已显示 X / Y 笔` caption.

- [ ] **Step 2: Upgrade `LedgerBillDetailCard.swift`**

Apply `@Environment(\.jizhangThemePreset)` + `colorScheme`:
- Card surface uses `palette.cardSurface` + `palette.cardBorder` + subtle top accent gradient wash behind the category symbol and `RollingMoneyText` amount;
- Attributes container uses `palette.elevatedRow`;
- Bottom action buttons (编辑 / 记退款 / 分配收入 / 删除) wrapped in `JizhangGlassGroup` with `jizhangGlassSurface(in: Capsule())` and `SpringCardButtonStyle`;
- Preserve `accessibilityIdentifier("bill-detail-card")` and `"bill-detail-close"`, drag-to-dismiss gesture, `readOnly` mode, and all confirmation dialogs.

- [ ] **Step 3: Sync Xcode project**

Run: `python3 clients/ios/scripts/generate_project.py`
Expected: Exits 0.

---

### Task 6: `PlanView` Redesign — Four-Purpose Overview Card, Smart-Discovery Coverage Card & 2×2 Colorful Grid

**Files:**
- Modify: `clients/ios/Jizhang/Features/Plan/PlanView.swift`

**Interfaces:**
- Consumes: `AtmosphericHeaderBackdrop`, `HeroOverviewCard`, `SegmentedRatioBar`, `CursorProgressBar`, `RollingMoneyText`, `SpringCardButtonStyle`, `StatusBadgePill`, `jizhangGlassSurface`, `jizhangSoftScrollEdge`
- Produces: Redesigned `PlanView` preserving `accessibilityIdentifier("plan.addIncome")`, `"plan.history"`, `"plan.editRatios"`, and all server-sourced `LedgerFundSummary` & `LedgerFundConfiguration` flows.

- [ ] **Step 1: Redesign `PlanView.swift`**

Implement:
- `ScrollView` over `palette.canvas` with `AtmosphericHeaderBackdrop(height: 176)` + `.jizhangSoftScrollEdge()`.
- `HeroOverviewCard`:
  - Header: "四用途资金池" + pill badge "余额持续结转，不按月清零";
  - Total combined balance (`RollingMoneyText` using sum of the 4 server-reported `summary.balances` for display overview, with each individual pool's authoritative balance shown in the legend and 2×2 grid);
  - 4-color `SegmentedRatioBar` showing positive balances across `.growth`, `.reserve`, `.essentials`, `.joy` with `palette.purposeColor(_:)` + vertical-bar legend;
  - Two prominent action pills side-by-side: `+ 收入分配` (`accessibilityIdentifier("plan.addIncome")`, `palette.pillActiveBackground`) and `分配记录` (`accessibilityIdentifier("plan.history")`, `palette.elevatedRow`).
- Smart-Discovery Coverage Notice (`!value.coverage.complete`):
  - Youshu "智能发现" card aesthetic: sparkle/warning icon + collapsible chevron + rounded tinted inner rows (`cornerRadius: 14`) for unallocated salary, unassigned transactions, and invalid refunds with trailing chevrons.
- 2×2 Four-Purpose Colorful Grid (`LazyVGrid` 2 columns):
  - Each card shows colored squircle icon (`palette.purposeColor(purpose)`), purpose title, coverage status dot, `RollingMoneyText` balance (orange when `< 0`), funded/spent captions, and `CursorProgressBar` showing remaining ratio (`funded > 0 ? max(0, Double(balance) / Double(funded)) : 0`).
  - Tapping pushes `LedgerFundDetailView` with `SpringCardButtonStyle`.
- Allocation Ratios Card:
  - 4-color `SegmentedRatioBar` preview of `ratiosBps` + clean rows + capsule button `修改分配比例` (`accessibilityIdentifier("plan.editRatios")`).
- History Reference Card (旧月计划 / 旧分类预算) styled with `palette.elevatedRow` inner navigation rows.

- [ ] **Step 2: Sync Xcode project**

Run: `python3 clients/ios/scripts/generate_project.py`
Expected: Exits 0.

---

### Task 7: `LedgerItemsView` (Youshu Cards + Sticker Showcase) & `LedgerStatisticsView` (Insights Charts) Redesign

**Files:**
- Modify: `clients/ios/Jizhang/Features/My/LedgerItemsView.swift`
- Modify: `clients/ios/Jizhang/Features/My/LedgerStatisticsView.swift`
- Modify: `clients/ios/JizhangTests/AppThemeTests.swift` (add Review Focus item 3 test for `ItemThumbnailCache.cacheKey`)

**Interfaces:**
- Consumes: `AtmosphericHeaderBackdrop`, `HeroOverviewCard`, `SlidingFilterBar`, `CursorProgressBar`, `SegmentedRatioBar`, `StatusBadgePill`, `RollingMoneyText`, `JizhangGlassGroup`, `jizhangGlassSurface`, `SpringCardButtonStyle`; `APIClient.binary(_:accept:maximumBytes:)`
- Produces:
  - `ItemThumbnailCache` (`static func cacheKey(apiIdentity: UUID, itemID: String, updatedAt: Int64) -> String`, authenticated thumbnail loader with `NSCache` & session-isolated keys)
  - `LedgerItemsView` with 2-column card mode & 3-column white-border sticker showcase mode + upgraded `LedgerItemDetailView`
  - `LedgerStatisticsView` with black-pill range toggle, multi-color `SegmentedRatioBar`, colored category ranking bars, and themed Swift Charts with interactive selection tooltip

- [ ] **Step 1: Add Review Focus item 3 test to `AppThemeTests.swift`**

```swift
    func testItemThumbnailCacheKeyIsolatesAccountAndRevision() {
        let accountA = UUID()
        let accountB = UUID()
        let keyA1 = ItemThumbnailCache.cacheKey(apiIdentity: accountA, itemID: "item-1", updatedAt: 100)
        let keyA2 = ItemThumbnailCache.cacheKey(apiIdentity: accountA, itemID: "item-1", updatedAt: 200)
        let keyB1 = ItemThumbnailCache.cacheKey(apiIdentity: accountB, itemID: "item-1", updatedAt: 100)
        XCTAssertNotEqual(keyA1, keyA2)
        XCTAssertNotEqual(keyA1, keyB1)
    }
```

- [ ] **Step 2: Redesign `clients/ios/Jizhang/Features/My/LedgerItemsView.swift`**

Implement:
- `ItemThumbnailCache`: `@MainActor final class` backed by `NSCache<NSString, UIImage>` (limit 60 images) keyed by `cacheKey(apiIdentity:itemID:updatedAt:)`, loading via `api.binary("/items/" + LedgerURL.segment(itemID) + "/photo", accept: "image/*", maximumBytes: 2 * 1_024 * 1_024)` only when `item.photoUrl != nil`, silently caching misses per key revision so 404 doesn't spam requests.
- `LedgerItemsView`:
  - `AtmosphericHeaderBackdrop(height: 176)` + `HeroOverviewCard`:
    - Top 2-column KPI: `累计购入金额` + `当前每日成本` (`RollingMoneyText`);
    - Divider + 4-column status strip (`在用` / `闲置` / `售出` / `退役`) with item counts and mini colored horizontal progress bars relative to `value.totalItems`.
  - Controls bar:
    - Left: `SlidingFilterBar(.underline)` for status filter (`全部`, `在用`, `闲置`, `已售出`, `已退役`);
    - Right: `JizhangGlassGroup` segmented icon switcher toggling `.grid` (2-col cards) ↔ `.stickers` (3-col cyber sticker showcase) with `matchedGeometryEffect` & `AppMotion.smooth`.
  - **Grid Mode (`LazyVGrid` 2 columns)**:
    - Pure white/dark `22pt` rounded card; top row has `54×54` authenticated photo thumbnail (with subtle white border if photo exists, else colorful category symbol) + top-right `StatusBadgePill`;
    - Item name (2 lines max), price & held days (`¥xxxx · xxx 天`), bold daily cost (`¥xx.xx/天`), and `CursorProgressBar` (smoothly visualizes service duration progress toward 365-day milestone `min(1, Double(max(0, item.heldDays)) / 365.0)`).
  - **Sticker Mode (`LazyVGrid` 3 columns)**:
    - Clean airy canvas; each item's cutout/photo renders with thick white sticker border (`overlay` / layered shadow contour effect so transparent PNG cutouts get a real crisp white sticker halo!) + soft floating drop shadow + compact translucent name/daily-cost pill below.
  - Keep pagination (`加载更多`) and count footer.
- `LedgerItemDetailView`:
  - Top showcase stage over subtle atmospheric radial glow showing large white-bordered photo/sticker (loaded via `ItemThumbnailCache`), centered item name, status pill, and oversized `RollingMoneyText` daily cost (`¥xx.xx/天`) + total price & held days;
  - Elevated "持有与成本" card with 3-column metrics (`购入金额` / `持有天数` / `净成本`) + `CursorProgressBar` + sale recovery block if sold;
  - Elevated "物品档案", "关联账单" (opening `LedgerBillDetailSheet`), and "物品照片与 AI 抠图" cards.

- [ ] **Step 3: Redesign `clients/ios/Jizhang/Features/My/LedgerStatisticsView.swift`**

Implement:
- `ScrollView` over `palette.canvas` with `AtmosphericHeaderBackdrop(height: 118)` + `.jizhangSoftScrollEdge()`.
- Top `SlidingFilterBar(.blackPill)` replacing system segmented `Picker` (`本月` / `近 30 天`).
- Summary & Category Structure Card:
  - Large `RollingMoneyText` for `原始支出` & `退款收入` + transaction count pill;
  - Multi-color `SegmentedRatioBar` visualizing top 4 expense categories + aggregated "其他" slice using `palette.chartPalette`;
  - Detailed category ranking rows with colored dot, category name, amount, percent, and smooth `CursorProgressBar` (without cursor triangle or with minimal bar style) tinted by each category's assigned palette color.
- 6-Month Trend Card:
  - Swift Charts `BarMark` with `cornerRadius(6)` tinted by `palette.incomeTint` and `palette.chartPalette[1]`;
  - Interactive tap/selection highlight (`selectedMonth: String?`) showing a floating summary pill above the chart when a month is tapped;
  - Compact rounded inner rows (`palette.elevatedRow`) listing monthly income, expense, salary, and refund breakdown.

- [ ] **Step 4: Sync Xcode project**

Run: `python3 clients/ios/scripts/generate_project.py`
Expected: Exits 0.

---

### Task 8: `ThemeSettingsView`, `MyView` & `AssistantView` Redesign

**Files:**
- Create: `clients/ios/Jizhang/Core/DesignSystem/ThemeSettingsView.swift`
- Modify: `clients/ios/Jizhang/Features/My/MyView.swift`
- Modify: `clients/ios/Jizhang/Features/Assistant/AssistantView.swift`
- Modify: `clients/ios/Jizhang/Features/Assistant/AssistantWorkspaceViews.swift`
- Modify: `clients/ios/Jizhang/Features/Assistant/AssistantResultPresentation.swift`

**Interfaces:**
- Consumes: `ThemeStore`, `AppThemePreset`, `AppAppearanceMode`, `AtmosphericHeaderBackdrop`, `HeroOverviewCard`, `SlidingFilterBar`, `CursorProgressBar`, `JizhangGlassGroup`, `jizhangGlassSurface`, `SpringCardButtonStyle`
- Produces:
  - `ThemeSettingsView(theme: ThemeStore = .shared)` with live mini preview card, 2×3 color-swatch preset grid, and 3-way appearance mode switcher
  - Redesigned `MyView` (including upgraded `LedgerAccountsView`) and `AssistantView` (plus workspace cards & input bar)

- [ ] **Step 1: Create `clients/ios/Jizhang/Core/DesignSystem/ThemeSettingsView.swift`**

Implement:
- Live Mini Preview Card at top: miniature Youshu-style preview showing the active theme's `headerGradient`, floating white card with sample `¥12,880.00` (`RollingMoneyText`), mini `CursorProgressBar`, and 5-color `SegmentedRatioBar` — animates live with `AppMotion.smooth` whenever the user taps a theme or appearance pill.
- Appearance Mode selector: `SlidingFilterBar(.blackPill)` for `跟随系统 / 浅色 / 深色`.
- 2×3 Curated Theme Grid (`LazyVGrid` 2 columns): each card renders the preset's top gradient header strip, theme name + tagline, 5 circular color dots (`chartPalette`), and a spring-animated checkmark badge + border ring when selected, with `.sensoryFeedback(.selection, trigger: theme.preset)`.
- Subtle footnote noting that home-screen widgets follow the selected theme when App Group sync is available.

- [ ] **Step 2: Redesign `clients/ios/Jizhang/Features/My/MyView.swift`**

Replace the stock `List` with a `ScrollView` + `AtmosphericHeaderBackdrop(height: 168)` + `HeroOverviewCard`:
- Profile Hero Card: avatar symbol, `user.username`, optional `管理员` `StatusBadgePill`, server host text, and an inline tappable **"主题与外观" swatch bar** showing the current preset's name + 5 color dots + chevron navigating directly to `ThemeSettingsView(theme: themeStore)`.
- Grouped elevated white/dark cards preserving 100% of existing navigation links and `confirmationDialog` for logout:
  - `AI 助手` (`助手配置`, `每日提醒`, `修改密码`)
  - `账号管理` (if `user.canManageInvitations`: `邀请码管理`)
  - `账本资料` (`账户`, `分类`, `标签`, `收支统计`, `物品`)
  - `计划与记录` (`工资记录`, `周期账单`, `待确认账单`, `账户转账`, `回收站`)
  - `数据管理` (`导入账本 CSV`, `微信 / 支付宝文件`, `图片识账`, `导出 CSV`, `备份`)
  - `手机` (`桌面小组件`)
  - Destructive `退出登录` card button.
- Also upgrade `LedgerAccountsView` (in the same file) to use the new atmospheric hero balance card + colorful account cards with `SpringCardButtonStyle`.

- [ ] **Step 3: Upgrade `AssistantView.swift`, `AssistantWorkspaceViews.swift`, and `AssistantResultPresentation.swift`**

- `AssistantView`:
  - Keep `AssistantConversationGroup`, `AssistantReviewNavigation`, `launch` daily-review task, and `store` state machine 100% untouched;
  - Upgrade `conversationList` from plain `List` to `ScrollView` over `palette.canvas` with top atmospheric "智能发现" welcome card (sparkle badge + capability summary + provider warning pill if disabled), grouped rounded cards (`今天` / `昨天` / `更早`) with `palette.elevatedRow` conversation rows, swipe/context archive actions, and a bottom-trailing floating `jizhangGlassSurface(in: Capsule())` "新对话" action button.
- `AssistantWorkspaceViews` & `AssistantResultPresentation`:
  - Read `@Environment(\.jizhangThemePreset)` & `colorScheme`;
  - Apply theme canvas background, theme-accent user message bubbles, elevated card AI replies & confirmation draft cards, and a `jizhangGlassSurface` floating composer bar while keeping all SSE streaming, attachment picking, confirmation buttons, and trace links intact.

- [ ] **Step 4: Sync Xcode project**

Run: `python3 clients/ios/scripts/generate_project.py`
Expected: Exits 0, registers `Jizhang/Core/DesignSystem/ThemeSettingsView.swift`.

---

### Task 9: Secondary Views & Auth Visual Polish, `PROJECT.md` Sync & Final Verification

**Files:**
- Modify: `clients/ios/Jizhang/App/LoginView.swift`
- Modify: `clients/ios/Jizhang/App/RegistrationView.swift`
- Modify: `clients/ios/Jizhang/Features/My/LedgerCatalogViews.swift`
- Modify: `clients/ios/Jizhang/Features/Bills/LedgerTransactionEditor.swift`
- Modify: `clients/ios/Jizhang/Features/Bills/BillImageImportView.swift`
- Modify: `PROJECT.md`

**Interfaces:**
- Consumes: `AppThemePreset`, `EnvironmentValues.jizhangThemePreset`, `AtmosphericHeaderBackdrop`, `HeroOverviewCard`, `SpringCardButtonStyle`, `jizhangGlassSurface`
- Produces: Cohesive visual polish across auth, catalog, editor, and OCR review views + updated `PROJECT.md`.

- [ ] **Step 1: Polish `LoginView.swift` and `RegistrationView.swift`**

Add subtle `AtmosphericHeaderBackdrop` + `palette.canvas` + `HeroOverviewCard` form card + themed primary CTA button (`SpringCardButtonStyle`), keeping all form validation, server URL handling, and auth flows untouched.

- [ ] **Step 2: Polish `LedgerCatalogViews.swift`, `LedgerTransactionEditor.swift`, and `BillImageImportView.swift`**

Apply `@Environment(\.jizhangThemePreset)` canvas/card surface/accent highlights and `jizhangSoftScrollEdge()` cleanly across catalog views, transaction editor, and bill OCR review cards without modifying any validation, calculator expression logic, OCR parsing, or batch creation contracts.

- [ ] **Step 3: Sync Xcode project and run local static verification**

Run:
```bash
python3 clients/ios/scripts/generate_project.py
git status --short
```
Verify:
- `generate_project.py` exits 0 with zero missing references;
- Every `#available(iOS 26.0, *)` usage has a safe `else` branch for iOS 17–18;
- No view in `Shared/` imports app-only types;
- No Swift file uses force-unwrapped `@EnvironmentObject` for `ThemeStore` in views that can render standalone.

- [ ] **Step 4: Update `PROJECT.md`**

Update Section 2.2 (`iOS 客户端`) and Section 5 (`变更记录`) of `PROJECT.md` to document:
- The new 6-theme Youshu-inspired UI, layout, and animation design system (`ThemeStore`, `Core/DesignSystem/`, live theme switcher, synchronized widget palettes);
- Native iOS 26 collapsible Liquid Glass tab navigation (`.tabBarMinimizeBehavior(.onScrollDown)` + `.glassEffect`) with iOS 17–18 fallback;
- GitHub Actions `macos-26` + Xcode 26 CI runner upgrade.
