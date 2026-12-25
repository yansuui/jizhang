import SwiftUI
import UIKit
import XCTest
@testable import Jizhang

final class AppShellAndPersistenceTests: XCTestCase {
    override func tearDown() {
        CoreMockURLProtocol.setHandler(nil)
        super.tearDown()
    }

    // MARK: - 1. Transaction Row Deduplication, Month Format & Brand Colors

    func testTransactionRowDeduplicatesRefundAndCategoryLabels() throws {
        let metadata = LedgerMetadata(
            categories: [
                LedgerCategory(id: "cat-refund", name: "退款", type: 1, parentId: nil, icon: "arrow.uturn.backward", color: 0, isBuiltin: true),
                LedgerCategory(id: "cat-food", name: "餐饮", type: 0, parentId: nil, icon: "fork.knife", color: 0, isBuiltin: true)
            ],
            accounts: [
                LedgerAccount(id: "acc-wx", name: "微信", type: 4, initialBalanceCents: 0, isBuiltin: true)
            ]
        )
        let timestamp: Int64 = 1_766_537_580_000 // 2025-12-24 08:53 +08:00

        // Case A: Refund with empty note & "退款" category -> never repeats "退款" 3 times.
        let bareRefund = try Self.makeTransaction(id: "r1", type: 1, categoryId: "cat-refund", accountId: "acc-wx", date: timestamp, note: "", isRefund: true)
        let bareDisplay = LedgerTransactionRowDisplay.make(transaction: bareRefund, metadata: metadata)
        XCTAssertEqual(bareDisplay.title, "退款")
        XCTAssertFalse(bareDisplay.subtitleParts.contains("退款"))
        XCTAssertEqual(bareDisplay.subtitleParts.first, "微信")
        XCTAssertFalse(bareDisplay.showsRefundBadge)

        // Case B: Refund with descriptive note -> shows note as title, skips duplicate "退款" category, keeps single badge.
        let namedRefund = try Self.makeTransaction(id: "r2", type: 1, categoryId: "cat-refund", accountId: "acc-wx", date: timestamp, note: "淘宝退货", isRefund: true)
        let namedDisplay = LedgerTransactionRowDisplay.make(transaction: namedRefund, metadata: metadata)
        XCTAssertEqual(namedDisplay.title, "淘宝退货")
        XCTAssertFalse(namedDisplay.subtitleParts.contains("退款"))
        XCTAssertTrue(namedDisplay.showsRefundBadge)

        // Case C: Ordinary expense with note -> keeps category + account + time.
        let expenseWithNote = try Self.makeTransaction(id: "e1", type: 0, categoryId: "cat-food", accountId: "acc-wx", date: timestamp, note: "面", isRefund: false)
        let expenseDisplay = LedgerTransactionRowDisplay.make(transaction: expenseWithNote, metadata: metadata)
        XCTAssertEqual(expenseDisplay.title, "面")
        XCTAssertEqual(Array(expenseDisplay.subtitleParts.prefix(2)), ["餐饮", "微信"])
        XCTAssertFalse(expenseDisplay.showsRefundBadge)

        // Case D: Ordinary expense without note -> title falls back to category, subtitle omits duplicate category.
        let bareExpense = try Self.makeTransaction(id: "e2", type: 0, categoryId: "cat-food", accountId: "acc-wx", date: timestamp, note: "", isRefund: false)
        let bareExpenseDisplay = LedgerTransactionRowDisplay.make(transaction: bareExpense, metadata: metadata)
        XCTAssertEqual(bareExpenseDisplay.title, "餐饮")
        XCTAssertFalse(bareExpenseDisplay.subtitleParts.contains("餐饮"))
    }

    func testMonthDisplayMatchesChineseYearMonthConvention() {
        XCTAssertEqual(LedgerFormat.monthDisplay("2026-12"), "2026年12月")
        XCTAssertEqual(LedgerFormat.monthDisplay("2026-04"), "2026年4月")
        XCTAssertEqual(LedgerFormat.monthDisplay("invalid"), "invalid")

        // Chart axes need a compact label that still follows the app's Chinese month order.
        XCTAssertEqual(LedgerFormat.shortMonthDisplay("2026-12"), "12月")
        XCTAssertEqual(LedgerFormat.shortMonthDisplay("2026-04"), "4月")
        XCTAssertEqual(LedgerFormat.shortMonthDisplay("2026-04", showYear: true), "26/4")
        XCTAssertEqual(LedgerFormat.shortMonthDisplay("2026-13"), "2026-13")
        XCTAssertEqual(LedgerFormat.shortMonthDisplay("invalid"), "invalid")
    }

    func testAccountBrandColorsAlignWithChinesePaymentChannelMentalModels() {
        let palette = AppThemePreset.lime.palette(for: .light)
        let alipay = UIColor(AccountBrandColor.color(name: "支付宝", type: 3, fallbackIndex: 0, palette: palette))
        let wechat = UIColor(AccountBrandColor.color(name: "微信", type: 4, fallbackIndex: 1, palette: palette))
        let shBank = UIColor(AccountBrandColor.color(name: "上海银行", type: 1, fallbackIndex: 2, palette: palette))

        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        alipay.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
        XCTAssertGreaterThan(ab, ar + 0.5, "Alipay should be unmistakably blue")

        var wr: CGFloat = 0, wg: CGFloat = 0, wb: CGFloat = 0, wa: CGFloat = 0
        wechat.getRed(&wr, green: &wg, blue: &wb, alpha: &wa)
        XCTAssertGreaterThan(wg, wr + 0.5, "WeChat should be unmistakably green")
        XCTAssertGreaterThan(wg, wb + 0.2, "WeChat should be green, not blue")

        XCTAssertNotEqual(alipay, shBank, "Bank card color should stay distinct from Alipay blue")
    }

    // MARK: - 2. Cold-Start Session Restoration & Cookie Expiry Persistence

    @MainActor
    func testColdStartWithCachedUserRestoresImmediatelyWithoutWaitingForNetwork() async throws {
        let suite = "app-session-fast-restore-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let store = CoreMemoryCredentialStore()

        // First launch: sign in normally to persist cookie + cached user.
        let initial = AppSession(preferences: preferences, credentialStore: store, configuration: Self.configuration)
        XCTAssertFalse(initial.isShowingRestoreSplash)
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/api/v1/auth/login")
            return try Self.response(request, json: Self.memberJSON, cookie: "persisted-token")
        }
        await initial.signIn(serverAddress: "https://example.com", username: "member", password: "password8")
        XCTAssertNotNil(initial.api)
        initial.api?.invalidate()

        // Simulated force-quit + cold launch: /auth/me is blocked on a gate to prove UI restores BEFORE network returns.
        let verifyStarted = expectation(description: "Background /auth/me started")
        let releaseVerify = DispatchSemaphore(value: 0)
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/api/v1/auth/me")
            verifyStarted.fulfill()
            _ = releaseVerify.wait(timeout: .now() + 5)
            return try Self.response(request, json: Self.upgradedAdminJSON)
        }

        let relaunched = AppSession(preferences: preferences, credentialStore: store, configuration: Self.configuration)
        // Frame 1 never shows LoginView because a valid stored cookie is detected synchronously.
        XCTAssertTrue(relaunched.isShowingRestoreSplash)

        await relaunched.restore()
        // Immediately authenticated from cached user + valid Keychain cookie while /auth/me is still blocked!
        XCTAssertNotNil(relaunched.api)
        XCTAssertEqual(relaunched.user?.username, "member")
        XCTAssertFalse(relaunched.user?.canManageInvitations ?? true)
        XCTAssertFalse(relaunched.isShowingRestoreSplash)

        await fulfillment(of: [verifyStarted], timeout: 5)
        releaseVerify.signal()
        await relaunched.waitForBackgroundVerification()

        // Background /auth/me silently refreshed role & capabilities.
        XCTAssertEqual(relaunched.user?.role, "admin")
        XCTAssertTrue(relaunched.user?.canManageInvitations ?? false)
        relaunched.api?.invalidate()
    }

    @MainActor
    func testColdStartFastRestoreStaysSignedInWhenBackgroundVerifyIsOffline() async throws {
        let suite = "app-session-offline-restore-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let store = CoreMemoryCredentialStore()

        let initial = AppSession(preferences: preferences, credentialStore: store, configuration: Self.configuration)
        CoreMockURLProtocol.setHandler { request in
            try Self.response(request, json: Self.memberJSON, cookie: "offline-token")
        }
        await initial.signIn(serverAddress: "https://example.com", username: "member", password: "password8")
        initial.api?.invalidate()

        // Simulate launching with no internet connection.
        CoreMockURLProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
        let relaunched = AppSession(preferences: preferences, credentialStore: store, configuration: Self.configuration)
        await relaunched.restore()
        await relaunched.waitForBackgroundVerification()

        XCTAssertNotNil(relaunched.api, "Transient offline launch must keep the valid session active")
        XCTAssertEqual(relaunched.user?.username, "member")
        XCTAssertEqual(relaunched.endedSessionCount, 0)
        XCTAssertNotNil(try store.load(server: "https://example.com"))
        relaunched.api?.invalidate()
    }

    @MainActor
    func testColdStartFastRestoreSignsOutCleanlyWhenServerRevokesSessionWith401() async throws {
        let suite = "app-session-revoked-restore-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let store = CoreMemoryCredentialStore()

        let initial = AppSession(preferences: preferences, credentialStore: store, configuration: Self.configuration)
        CoreMockURLProtocol.setHandler { request in
            try Self.response(request, json: Self.memberJSON, cookie: "revoked-token")
        }
        await initial.signIn(serverAddress: "https://example.com", username: "member", password: "password8")
        initial.api?.invalidate()

        // Server rejects the revoked cookie with 401.
        CoreMockURLProtocol.setHandler { request in
            try Self.response(request, status: 401, json: #"{"error":{"code":"UNAUTHORIZED"}}"#)
        }
        let relaunched = AppSession(preferences: preferences, credentialStore: store, configuration: Self.configuration)
        await relaunched.restore()
        await relaunched.waitForBackgroundVerification()

        XCTAssertNil(relaunched.api)
        XCTAssertNil(relaunched.user)
        XCTAssertEqual(relaunched.endedSessionCount, 1)
        XCTAssertNil(try store.load(server: "https://example.com"))
        XCTAssertFalse(relaunched.isShowingRestoreSplash)
    }

    @MainActor
    func testColdStartWithCookieButNoCachedUserShowsRestoreSplashInsteadOfLogin() async throws {
        let suite = "app-session-legacy-cookie-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set("https://example.com", forKey: "jizhang.serverAddress")

        let store = CoreMemoryCredentialStore()
        try store.save(
            SessionCookie(value: "legacy-cookie", domain: "example.com", path: "/", secure: true,
                          hostOnly: true, expiresAt: Date().addingTimeInterval(3_600)),
            server: "https://example.com"
        )

        let session = AppSession(preferences: preferences, credentialStore: store, configuration: Self.configuration)
        XCTAssertTrue(session.isShowingRestoreSplash, "A stored cookie without cached user must show restore splash, not LoginView")

        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/api/v1/auth/me")
            return try Self.response(request, json: Self.memberJSON)
        }
        await session.restore()
        XCTAssertNotNil(session.api)
        XCTAssertEqual(session.user?.username, "member")

        // Signing out clears cached user and cookie so the next cold launch goes directly to LoginView.
        CoreMockURLProtocol.setHandler { request in
            try Self.response(request, json: #"{"ok":true}"#)
        }
        await session.signOut()
        let afterLogout = AppSession(preferences: preferences, credentialStore: store, configuration: Self.configuration)
        XCTAssertFalse(afterLogout.isShowingRestoreSplash)
    }

    @MainActor
    func testLoginCookieWithoutMaxAgeFallsBackToAuthenticatedUserExpiresAt() async throws {
        let store = CoreMemoryCredentialStore()
        let client = try APIClient(
            baseURL: ServerAddress.parse("https://example.com"),
            credentialStore: store,
            restoreSession: false,
            configuration: Self.configuration()
        )
        defer { client.invalidate() }

        CoreMockURLProtocol.setHandler { request in
            // Set-Cookie intentionally omits Max-Age and Expires (e.g. stripped by an intermediary).
            let headers = [
                "Content-Type": "application/json",
                "Set-Cookie": "jizhang_session=session-without-max-age; Path=/; Secure; HttpOnly"
            ]
            let response = try XCTUnwrap(HTTPURLResponse(
                url: XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: headers
            ))
            return (response, Data(Self.memberJSON.utf8))
        }

        let _: AuthenticatedUser = try await client.request(
            "/auth/login",
            method: "POST",
            body: .object(["username": .string("member"), "password": .string("in-memory")])
        )
        let saved = try XCTUnwrap(try store.load(server: "https://example.com"))
        XCTAssertEqual(saved.value, "session-without-max-age")
        XCTAssertNotNil(saved.expiresAt, "Fallback expiresAt from AuthenticatedUser prevents silent Keychain deletion")
    }

    // MARK: - 3. Home Balance Privacy Persistence

    @MainActor
    func testHomeBalanceHiddenStatePersistsAcrossAppRestarts() throws {
        let suite = "home-privacy-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let firstLaunch = HomePrivacyStore(defaults: defaults)
        XCTAssertFalse(firstLaunch.isBalanceHidden)

        firstLaunch.toggleBalanceHidden()
        XCTAssertTrue(firstLaunch.isBalanceHidden)

        // Fresh store instance simulates force-quit and cold relaunch.
        let secondLaunch = HomePrivacyStore(defaults: defaults)
        XCTAssertTrue(secondLaunch.isBalanceHidden)

        secondLaunch.toggleBalanceHidden()
        XCTAssertFalse(secondLaunch.isBalanceHidden)

        let thirdLaunch = HomePrivacyStore(defaults: defaults)
        XCTAssertFalse(thirdLaunch.isBalanceHidden)
    }

    // MARK: - Helpers

    private static func makeTransaction(
        id: String,
        type: Int,
        categoryId: String,
        accountId: String,
        date: Int64,
        note: String,
        isRefund: Bool
    ) throws -> LedgerTransaction {
        let json: [String: Any] = [
            "id": id,
            "type": type,
            "amountCents": 1290,
            "categoryId": categoryId,
            "accountId": accountId,
            "date": date,
            "note": note,
            "tags": [],
            "isRefund": isRefund,
            "updatedAt": date
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(LedgerTransaction.self, from: data)
    }

    private static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CoreMockURLProtocol.self]
        return configuration
    }

    private static func response(
        _ request: URLRequest,
        status: Int = 200,
        json: String,
        cookie: String? = nil
    ) throws -> (HTTPURLResponse, Data) {
        var headers = ["Content-Type": "application/json"]
        if let cookie {
            headers["Set-Cookie"] = "jizhang_session=\(cookie); Path=/; Max-Age=3600; Secure; HttpOnly"
        }
        let response = try XCTUnwrap(HTTPURLResponse(
            url: XCTUnwrap(request.url), statusCode: status, httpVersion: nil, headerFields: headers
        ))
        return (response, Data(json.utf8))
    }

    private static let memberJSON = #"{"id":"member-id","username":"member","role":"member","capabilities":[],"expiresAt":4102444800000}"#
    private static let upgradedAdminJSON = #"{"id":"member-id","username":"member","role":"admin","capabilities":["manageInvitations"],"expiresAt":4102444800000}"#
}
