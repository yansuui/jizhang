import XCTest
@testable import Jizhang

final class AppShellAndPersistenceTests: XCTestCase {
    override func tearDown() {
        CoreMockURLProtocol.setHandler(nil)
        super.tearDown()
    }

    // MARK: - 1. Manually Collapsible Floating Tab Bar

    @MainActor
    func testFloatingTabBarSupportsManualCollapseExpandAndSwipeGestures() {
        let state = FloatingTabBarState()
        XCTAssertFalse(state.isCollapsed)

        // Small downward drag does not accidentally collapse the bar.
        XCTAssertFalse(state.handleVerticalDrag(translationY: 12, predictedEndY: 20))
        XCTAssertFalse(state.isCollapsed)

        // Clear downward drag manually collapses the bar.
        XCTAssertTrue(state.handleVerticalDrag(translationY: 28, predictedEndY: 48))
        XCTAssertTrue(state.isCollapsed)

        // Downward drag while already collapsed is a no-op.
        XCTAssertFalse(state.handleVerticalDrag(translationY: 40, predictedEndY: 60))
        XCTAssertTrue(state.isCollapsed)

        // Small upward drag does not expand yet.
        XCTAssertFalse(state.handleVerticalDrag(translationY: -10, predictedEndY: -15))
        XCTAssertTrue(state.isCollapsed)

        // Clear upward drag expands back.
        XCTAssertTrue(state.handleVerticalDrag(translationY: -24, predictedEndY: -40))
        XCTAssertFalse(state.isCollapsed)

        // Direct button actions work deterministically.
        state.collapse()
        XCTAssertTrue(state.isCollapsed)
        state.collapse()
        XCTAssertTrue(state.isCollapsed)
        state.expand()
        XCTAssertFalse(state.isCollapsed)
        state.toggle()
        XCTAssertTrue(state.isCollapsed)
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
