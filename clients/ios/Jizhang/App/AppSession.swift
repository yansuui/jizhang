import Combine
import Foundation

@MainActor
final class AppSession: ObservableObject {
    // The foreground App Intent and SwiftUI must use the exact same restored session.
    static let shared = AppSession()
    @Published var paymentCapture: PaymentCapture?
    @Published private(set) var api: APIClient?
    @Published private(set) var isBusy = false
    @Published private(set) var isRestoring = false
    @Published private(set) var canRetryRestore = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var username = ""
    @Published private(set) var user: AuthenticatedUser?
    /// Incremented whenever this session can no longer be used without a new login. The shell uses
    /// it to end account-scoped local state that does not belong to AppSession itself (the widget
    /// snapshot), including a cold start whose saved cookie was already gone or rejected.
    @Published private(set) var endedSessionCount = 0
    @Published private(set) var hasPendingRestore = false
    @Published private(set) var dismissedRestoreSplash = false

    private static let cachedUserKey = "jizhang.cachedUser"
    private static let cachedUserServerKey = "jizhang.cachedUserServer"

    private let preferences: UserDefaults
    private let credentialStore: SessionCredentialStore
    private let configuration: () -> URLSessionConfiguration
    private var operation = UUID()
    private var candidate: APIClient?
    private var attemptedRestore = false
    private var backgroundVerifyTask: Task<Void, Never>?

    init(preferences: UserDefaults = .standard, credentialStore: SessionCredentialStore = KeychainSessionStore(),
         configuration: @escaping () -> URLSessionConfiguration = { .ephemeral }) {
        self.preferences = preferences
        self.credentialStore = credentialStore
        self.configuration = configuration
        self.hasPendingRestore = Self.hasUsableStoredCookie(
            serverAddress: preferences.string(forKey: "jizhang.serverAddress") ?? ServerAddress.defaultAddress,
            credentialStore: credentialStore
        )
    }

    /// True while a stored session is pending or actively restoring (and the user hasn't chosen to
    /// switch to manual login), so cold launches never flash LoginView when already signed in.
    var isShowingRestoreSplash: Bool {
        api == nil && !dismissedRestoreSplash && (hasPendingRestore || isRestoring || canRetryRestore)
    }

    var savedServerAddress: String {
        preferences.string(forKey: "jizhang.serverAddress") ?? ServerAddress.defaultAddress
    }

    var savedUsername: String {
        preferences.string(forKey: "jizhang.username") ?? ""
    }

    func restore(force: Bool = false) async {
        guard !isBusy, api == nil, force || !attemptedRestore else { return }
        attemptedRestore = true
        hasPendingRestore = false
        dismissedRestoreSplash = false
        let ticket = begin(restoring: true)
        defer { finish(ticket) }
        do {
            let address = try ServerAddress.parse(savedServerAddress)
            let client = try APIClient(baseURL: address, credentialStore: credentialStore, configuration: configuration())
            candidate = client
            guard client.hasSession else {
                client.invalidate()
                canRetryRestore = false
                endSession()
                return
            }
            if let cachedUser = loadCachedUser(for: address) {
                guard operation == ticket, !Task.isCancelled else { client.invalidate(); return }
                try activate(client, user: cachedUser)
                scheduleBackgroundVerification(for: client)
                return
            }
            let user: AuthenticatedUser = try await client.request("/auth/me")
            guard operation == ticket, !Task.isCancelled else { client.invalidate(); return }
            try activate(client, user: user)
        } catch is CancellationError {
            // Cancellation belongs to this attempt; a newer attempt owns UI state.
        } catch {
            guard operation == ticket else { return }
            let hadClient = candidate != nil
            let retryable = candidate?.hasSession == true
            canRetryRestore = retryable
            errorMessage = error.localizedDescription
            candidate?.invalidate()
            // Only a client that was built and has no usable session proves the session is over. If
            // the client itself could not be created (for example a locked keychain), the saved
            // cookie may still be valid and account-scoped local data must survive.
            if hadClient, !retryable { endSession() }
        }
    }

    /// Awaits any silent post-restore `/auth/me` verification. Used by unit tests for determinism.
    func waitForBackgroundVerification() async {
        await backgroundVerifyTask?.value
    }

    func signIn(serverAddress: String, username: String, password: String) async {
        guard !isBusy else { return }
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUsername.isEmpty, !password.isEmpty else {
            errorMessage = "请输入账号和密码。"
            return
        }
        await authenticate(serverAddress: serverAddress, path: "/auth/login", body: .object([
            "username": .string(trimmedUsername), "password": .string(password)
        ]))
    }

    func register(serverAddress: String, draft: RegistrationDraft) async {
        guard !isBusy else { return }
        do {
            let body = try draft.payload()
            await authenticate(serverAddress: serverAddress, path: "/auth/register", body: body)
        } catch { errorMessage = error.localizedDescription }
    }

    func clearError() { if !isBusy { errorMessage = nil } }

    private func authenticate(serverAddress: String, path: String, body: JSONValue) async {
        let ticket = begin(restoring: false)
        defer { finish(ticket) }
        do {
            let address = try ServerAddress.parse(serverAddress)
            // Login and registration never send a previous account's cookie.
            let client = try APIClient(baseURL: address, credentialStore: credentialStore, restoreSession: false,
                                       configuration: configuration())
            candidate = client
            let user: AuthenticatedUser = try await client.request(path, method: "POST", body: body)
            guard operation == ticket, !Task.isCancelled else { client.invalidate(); return }
            guard path != "/auth/register" || user.id != nil else { throw APIError.invalidResponse }
            try activate(client, user: user)
        } catch is CancellationError {
        } catch {
            guard operation == ticket else { return }
            errorMessage = error.localizedDescription
            candidate?.invalidate()
        }
    }

    func cancelRestore() {
        guard isRestoring || hasPendingRestore || canRetryRestore else { return }
        if isRestoring {
            operation = UUID()
            candidate?.invalidate()
            candidate = nil
            isBusy = false
            isRestoring = false
        }
        hasPendingRestore = false
        dismissedRestoreSplash = true
        canRetryRestore = true
        errorMessage = nil
    }

    func signOut() async {
        guard !isBusy, let client = api else { return }
        client.endFamilySession()
        client.offlineBills?.deactivate()
        backgroundVerifyTask?.cancel()
        backgroundVerifyTask = nil
        paymentCapture = nil
        client.assistantImageUploads?.deactivate(apiIdentity: client.identity)
        let ticket = begin(restoring: false)
        var logoutNotice: String?
        do {
            let _: EmptyResponse = try await client.request("/auth/logout", method: "POST")
        } catch is CancellationError {
        } catch {
            logoutNotice = "已退出本机登录。服务器会话暂未注销，将按服务器有效期到期。"
        }
        guard operation == ticket else { return }
        do { try client.clearStoredSession() }
        catch { logoutNotice = "无法清除设备安全存储，请解锁设备后再次登录并退出。" }
        client.invalidate()
        api = nil
        username = ""
        user = nil
        hasPendingRestore = false
        dismissedRestoreSplash = false
        canRetryRestore = false
        errorMessage = logoutNotice
        endSession()
        finish(ticket)
    }

    private func endSession() {
        paymentCapture = nil
        backgroundVerifyTask?.cancel()
        backgroundVerifyTask = nil
        clearCachedUser()
        hasPendingRestore = false
        dismissedRestoreSplash = false
        AssistantImageUploadCoordinator.shared.deactivate()
        endedSessionCount &+= 1
    }

    private func begin(restoring: Bool) -> UUID {
        backgroundVerifyTask?.cancel()
        backgroundVerifyTask = nil
        candidate?.invalidate()
        candidate = nil
        operation = UUID()
        errorMessage = nil
        isBusy = true
        isRestoring = restoring
        return operation
    }

    private func finish(_ ticket: UUID) {
        guard operation == ticket else { return }
        if candidate?.identity != api?.identity { candidate?.invalidate() }
        candidate = nil
        isBusy = false
        isRestoring = false
    }

    private func activate(_ client: APIClient, user: AuthenticatedUser) throws {
        guard client.hasSession, user.expiresAt > Int64(Date().timeIntervalSince1970 * 1_000) else {
            throw APIError.sessionMissing
        }
        backgroundVerifyTask?.cancel()
        backgroundVerifyTask = nil
        paymentCapture = nil
        api?.invalidate()
        let uploads = AssistantImageUploadCoordinator.shared
        try uploads.activate(api: client, user: user)
        client.assistantImageUploads = uploads
        client.activateOfflineBills(userID: user.id)
        let identity = client.identity
        client.onUnauthorized = { [weak self] in
            guard let self, self.api?.identity == identity else { return }
            self.operation = UUID()
            self.api = nil
            self.username = ""
            self.user = nil
            self.isBusy = false
            self.isRestoring = false
            self.canRetryRestore = false
            self.errorMessage = APIError.unauthorized.localizedDescription
            self.endSession()
        }
        preferences.set(client.baseURL.absoluteString, forKey: "jizhang.serverAddress")
        preferences.set(user.username, forKey: "jizhang.username")
        saveCachedUser(user, server: client.baseURL)
        username = user.username
        self.user = user
        hasPendingRestore = false
        dismissedRestoreSplash = false
        canRetryRestore = false
        errorMessage = nil
        api = client
    }

    private func scheduleBackgroundVerification(for client: APIClient) {
        let identity = client.identity
        backgroundVerifyTask = Task { [weak self] in
            do {
                let refreshed: AuthenticatedUser = try await client.request("/auth/me")
                guard let self, !Task.isCancelled, self.api?.identity == identity else { return }
                guard refreshed.expiresAt > Int64(Date().timeIntervalSince1970 * 1_000),
                      self.user?.id == refreshed.id else {
                    try? client.clearStoredSession()
                    client.invalidate()
                    self.operation = UUID()
                    self.api = nil
                    self.username = ""
                    self.user = nil
                    self.canRetryRestore = false
                    self.errorMessage = APIError.unauthorized.localizedDescription
                    self.endSession()
                    return
                }
                self.username = refreshed.username
                self.user = refreshed
                self.preferences.set(refreshed.username, forKey: "jizhang.username")
                self.saveCachedUser(refreshed, server: client.baseURL)
            } catch {
                // 401 is already handled inside APIClient.checkStatus -> onUnauthorized.
                // Transient offline/timeout failures keep the restored session usable.
            }
        }
    }

    private func saveCachedUser(_ user: AuthenticatedUser, server: URL) {
        guard let data = try? JSONEncoder().encode(user) else { return }
        preferences.set(data, forKey: Self.cachedUserKey)
        preferences.set(server.absoluteString, forKey: Self.cachedUserServerKey)
    }

    private func loadCachedUser(for server: URL) -> AuthenticatedUser? {
        guard preferences.string(forKey: Self.cachedUserServerKey) == server.absoluteString,
              let data = preferences.data(forKey: Self.cachedUserKey),
              let user = try? JSONDecoder().decode(AuthenticatedUser.self, from: data),
              user.expiresAt > Int64(Date().timeIntervalSince1970 * 1_000) else {
            return nil
        }
        return user
    }

    private func clearCachedUser() {
        preferences.removeObject(forKey: Self.cachedUserKey)
        preferences.removeObject(forKey: Self.cachedUserServerKey)
    }

    private static func hasUsableStoredCookie(serverAddress: String, credentialStore: SessionCredentialStore) -> Bool {
        guard let address = try? ServerAddress.parse(serverAddress),
              let saved = try? credentialStore.load(server: address.absoluteString),
              let authURL = try? ServerAddress.endpoint(baseURL: address, path: "/auth/me") else {
            return false
        }
        return saved.matches(authURL)
    }
}
