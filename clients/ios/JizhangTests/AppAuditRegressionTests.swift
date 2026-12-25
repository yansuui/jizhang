import SwiftUI
import UIKit
import WidgetKit
import XCTest
@testable import Jizhang

/// Runtime behavior only: focus routing, presentation policy, real UIKit privacy cover lifecycle,
/// and widget display colors/help. These do not inspect or assert on Swift source text.
final class AppAuditRegressionTests: XCTestCase {
    func testVisibilitySwitchKeepsTheSameCredentialFocused() {
        XCTAssertEqual(AuthenticationField.password.forPasswordVisibility(true), .passwordVisible)
        XCTAssertEqual(AuthenticationField.passwordVisible.forPasswordVisibility(false), .password)
        XCTAssertEqual(AuthenticationField.confirmation.forPasswordVisibility(true), .confirmationVisible)
        XCTAssertEqual(AuthenticationField.confirmationVisible.forPasswordVisibility(false), .confirmation)
    }

    func testVisibilitySwitchDoesNotStealFocusFromOtherFields() {
        for field in [AuthenticationField.username, .invitation, .server] {
            XCTAssertEqual(field.forPasswordVisibility(true), field)
            XCTAssertEqual(field.forPasswordVisibility(false), field)
        }
        let unfocused: AuthenticationField? = nil
        XCTAssertNil(unfocused?.forPasswordVisibility(true))
    }

    func testNextCredentialUsesTheVisibleFirstResponder() {
        XCTAssertEqual(AuthenticationField.password.forPasswordVisibility(false), .password)
        XCTAssertEqual(AuthenticationField.password.forPasswordVisibility(true), .passwordVisible)
        XCTAssertEqual(AuthenticationField.confirmation.forPasswordVisibility(false), .confirmation)
        XCTAssertEqual(AuthenticationField.confirmation.forPasswordVisibility(true), .confirmationVisible)
    }

    func testBusyAuthenticationSpinnerContrastsWithItsDisabledSurface() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = preset.palette(for: scheme)
                let appearance = AuthenticationAppearance(palette: palette)
                XCTAssertGreaterThanOrEqual(
                    contrast(appearance.spinnerTint, on: palette.elevatedRow), 4.5,
                    "\(preset) / \(scheme): a busy button is disabled, not accent-filled"
                )
            }
        }
    }

    func testAuthenticationErrorsAreReadableInsideAndOutsideTheFormCard() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = preset.palette(for: scheme)
                let appearance = AuthenticationAppearance(palette: palette)
                for surface in [palette.cardSurface, palette.canvas] {
                    XCTAssertGreaterThanOrEqual(contrast(appearance.errorTint, on: surface), 4.5)
                }
            }
        }
    }

    func testRecordingAndWorkspacePresentationsKeepTheCurrentTab() {
        let owner = UUID()
        let targets: [NativePresentationTarget] = [
            .recording(DailyRecordingIntent(apiIdentity: owner)),
            .workspace(NativeWorkspaceRoute(destination: .reminders))
        ]
        for tab in [JizhangTab.home, .bills, .plan, .assistant, .my] {
            for target in targets {
                XCTAssertEqual(AppPresentationSelection.selectedTab(for: target, current: tab), tab)
            }
        }
    }

    func testAReviewStillSelectsTheAssistantTab() {
        let intent = AssistantLaunchIntent(
            id: "audit-review", apiIdentity: UUID(), date: "2026-12-24", timeZone: "Asia/Shanghai",
            clientRequestID: "audit-request", conversationID: "audit-conversation", mayStart: false
        )
        XCTAssertEqual(AppPresentationSelection.selectedTab(for: .review(intent), current: .plan), .assistant)
    }

    @MainActor
    func testThemedRootOverridesEnglishLocaleAndAnOverseasDatePickerTimeZone() async throws {
        let ready = expectation(description: "The themed root supplies its display environment")
        var observed: (Locale, Calendar, TimeZone)?
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 640)
        let controller = UIHostingController(rootView:
            AppAuditEnvironmentProbe { locale, calendar, timeZone in
                observed = (locale, calendar, timeZone)
                ready.fulfill()
            }
            .modifier(AppLedgerDisplayEnvironment())
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.calendar, Calendar(identifier: .gregorian))
            .environment(\.timeZone, try XCTUnwrap(TimeZone(secondsFromGMT: -8 * 3_600)))
        )
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previousWindow?.makeKeyAndVisible() }
        controller.view.layoutIfNeeded()
        await fulfillment(of: [ready], timeout: 3)
        let (locale, calendar, timeZone) = try XCTUnwrap(observed)
        XCTAssertEqual(locale.identifier, "zh_CN")
        XCTAssertEqual(calendar.identifier, .gregorian)
        XCTAssertEqual(calendar.timeZone.identifier, "Asia/Shanghai")
        XCTAssertEqual(timeZone.identifier, "Asia/Shanghai")
        // 16:00 UTC is already the next calendar day in Beijing, not the device's previous day.
        let parts = calendar.dateComponents([.day, .hour], from: Date(timeIntervalSince1970: 57_600))
        XCTAssertEqual(parts.day, 2)
        XCTAssertEqual(parts.hour, 0)
    }

    @MainActor
    func testInactiveAndBackgroundCoverTheWholeWindowWithoutInterceptingTouches() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
        let navigation = UINavigationController(rootViewController: UIViewController())
        let detail = UIViewController()
        let draft = UITextField(frame: CGRect(x: 20, y: 100, width: 200, height: 44))
        draft.text = "35.60"
        detail.view.addSubview(draft)
        navigation.pushViewController(detail, animated: false)
        window.rootViewController = navigation
        window.isHidden = false
        defer { window.isHidden = true }

        let anchor = AppPrivacyCoverAnchor(frame: .zero)
        navigation.view.addSubview(anchor)
        for phase in [ScenePhase.inactive, .background] {
            anchor.update(phase: phase, preset: .sky, colorScheme: .dark)
            // Modal presentations live above the SwiftUI root, but must stay below the cover.
            let modalSurface = UIView(frame: window.bounds)
            window.addSubview(modalSurface)
            anchor.update(phase: phase, preset: .sky, colorScheme: .dark)
            let cover = try XCTUnwrap(anchor.coverView)
            XCTAssertTrue(cover.superview === window)
            XCTAssertEqual(cover.frame, window.bounds)
            XCTAssertGreaterThan(cover.layer.zPosition, modalSurface.layer.zPosition)
            XCTAssertFalse(cover.isUserInteractionEnabled)
            XCTAssertNil(cover.hitTest(CGPoint(x: 30, y: 120), with: nil))
            modalSurface.removeFromSuperview()
        }

        anchor.update(phase: .active, preset: .sky, colorScheme: .dark)
        XCTAssertNil(anchor.coverView)
        XCTAssertTrue(window.rootViewController === navigation)
        XCTAssertTrue(navigation.topViewController === detail)
        XCTAssertEqual(draft.text, "35.60")
    }

    @MainActor
    func testCoverRequestedBeforeWindowAttachmentAppearsAndCleansUpOnDetach() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let anchor = AppPrivacyCoverAnchor(frame: .zero)
        anchor.update(phase: .background, preset: .graphite, colorScheme: .light)
        XCTAssertNil(anchor.coverView)
        root.view.addSubview(anchor)
        let cover = try XCTUnwrap(anchor.coverView)
        XCTAssertTrue(cover.superview === window)
        anchor.removeFromSuperview()
        XCTAssertNil(anchor.coverView)
        XCTAssertNil(cover.superview)
    }

    @MainActor
    func testActiveSceneDoesNotInstallAPrivacyCover() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let anchor = AppPrivacyCoverAnchor(frame: .zero)
        root.view.addSubview(anchor)
        anchor.update(phase: .active, preset: .lime, colorScheme: .light)
        XCTAssertNil(anchor.coverView)
    }

    func testPurposeDotsContrastWithEveryDarkWidgetGradientIncludingGraphite() {
        for preset in AppThemePreset.allCases {
            for purpose in LedgerPurpose.allCases {
                let color = LedgerWidgetPalette.color(purpose, preset: preset)
                for stop in preset.palette(for: .dark).widgetGradient {
                    XCTAssertGreaterThanOrEqual(contrast(color, on: stop), 3.2, "\(preset) / \(purpose)")
                }
            }
        }
    }

    func testWidgetSecondaryTextRemainsReadableOnTheBrandBackground() throws {
        let ink = UIColor(LedgerWidgetPalette.foreground(for: .fullColor, secondary: true))
        for preset in AppThemePreset.allCases {
            for stop in preset.palette(for: .dark).widgetGradient {
                let background = UIColor(stop)
                let composited = try composite(ink, over: background)
                XCTAssertGreaterThanOrEqual(
                    AppThemePalette.contrastRatio(foreground: composited, background: background), 4.5
                )
            }
        }
    }

    func testTintedAndVibrantWidgetsDoNotDrawAnOpaqueBrandBackground() {
        XCTAssertTrue(LedgerWidgetPalette.backgroundColors(for: .accented, preset: .graphite).isEmpty)
        XCTAssertTrue(LedgerWidgetPalette.backgroundColors(for: .vibrant, preset: .graphite).isEmpty)
        XCTAssertFalse(LedgerWidgetPalette.backgroundColors(for: .fullColor, preset: .graphite).isEmpty)
    }

    func testPurposeEmptyStateIdentifiesItsContentAndTheSignatureFallback() {
        let unsynced = LedgerWidgetEmptyView(
            size: .small, symbol: "square.grid.2x2.fill", content: .purposes
        )
        XCTAssertEqual(unsynced.heading, "四用途")
        XCTAssertTrue(unsynced.message.contains("四用途余额"))
        let unavailable = LedgerWidgetEmptyView(
            size: .small, symbol: "square.grid.2x2.fill", sharedContainerAvailable: false, content: .purposes
        )
        XCTAssertTrue(unavailable.message.contains("共享权限"))
        XCTAssertTrue(unavailable.message.contains("App"))
        XCTAssertFalse(unavailable.message.contains("刷新"), "Refreshing cannot grant a missing entitlement")
    }

    func testCompactActivityAlwaysHasStatusAndOnlyUsesUploadPercent() {
        let expectations: [(AssistantImagePhase, Int?, String)] = [
            (.preparing, nil, "准备"), (.uploading, nil, "上传"), (.uploading, 37, "37%"),
            (.recognizing, nil, "识别"), (.readyForReview, nil, "核对"),
            (.failed, nil, "失败"), (.cancelled, nil, "取消")
        ]
        for (phase, percent, expected) in expectations {
            let state = AssistantImageActivityAttributes.ContentState(phase: phase, percent: percent)
            XCTAssertEqual(AssistantImageActivityPresentation.compactText(for: state), expected)
        }
        let recognizing = AssistantImageActivityAttributes.ContentState(phase: .recognizing, percent: 37)
        XCTAssertEqual(AssistantImageActivityPresentation.compactText(for: recognizing), "识别")
    }

    func testActivitySemanticColorsContrastOnLockScreenAndBlackIsland() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = preset.palette(for: scheme)
                for phase in AssistantImagePhase.allCases {
                    let lockColor = AssistantImageActivityPresentation.phaseTint(
                        phase, palette: palette, on: [palette.cardSurface]
                    )
                    XCTAssertGreaterThanOrEqual(contrast(lockColor, on: palette.cardSurface), 4.5)
                    let islandColor = AssistantImageActivityPresentation.phaseTint(
                        phase, palette: preset.palette(for: .dark), on: [.black]
                    )
                    XCTAssertGreaterThanOrEqual(contrast(islandColor, on: .black), 4.5)
                }
            }
        }
    }

    private func contrast(_ foreground: Color, on background: Color) -> Double {
        AppThemePalette.contrastRatio(foreground: UIColor(foreground), background: UIColor(background))
    }

    private func composite(_ foreground: UIColor, over background: UIColor) throws -> UIColor {
        var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        XCTAssertTrue(foreground.getRed(&fr, green: &fg, blue: &fb, alpha: &fa))
        XCTAssertTrue(background.getRed(&br, green: &bg, blue: &bb, alpha: &ba))
        return UIColor(red: fr * fa + br * (1 - fa), green: fg * fa + bg * (1 - fa),
                       blue: fb * fa + bb * (1 - fa), alpha: 1)
    }
}

private struct AppAuditEnvironmentProbe: View {
    let capture: (Locale, Calendar, TimeZone) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        Color.clear.onAppear { capture(locale, calendar, timeZone) }
    }
}
