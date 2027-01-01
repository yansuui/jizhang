import Combine
import Foundation

/// Lives with a single API client. Only opaque unresolved operation identifiers may survive
/// hiding this screen, and only until online discovery no longer confirms the same grant.
@MainActor final class FamilySession: ObservableObject, Identifiable {
    private weak var api: APIClient?
    private let apiIdentity: UUID
    let server: URL
    let userId: String
    let billReceipts = FamilyBillReceipts()
    private let now: () -> ContinuousClock.Instant
    private var deadline: ContinuousClock.Instant?
    private var expiryTask: Task<Void, Never>?
    private var requests: [UUID: Task<FamilyDownload, Error>] = [:]
    private var cleanups: [UUID: @MainActor () -> Void] = [:]
    private var checking: UUID?
    private var active = false
    private var ended = false

    @Published private(set) var generation = UUID()
    @Published private(set) var current: FamilyScope?
    @Published private(set) var directory: FamilyDirectory?
    @Published private(set) var online = false
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var dismissal = UUID()

    private static let lost = "共享授权已变化，请重新选择账本。若刚提交了操作，请先核对记录。"
    private static let disconnected = "无法核实共享权限，已关闭共享内容。如有提交，结果尚未确认，请重新联网后核对。"

    init(api: APIClient, userId: String, now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.api = api
        self.apiIdentity = api.identity
        self.server = api.baseURL
        self.userId = userId
        self.now = now
    }

    private var connected: Bool {
        active && !ended && online && api?.identity == apiIdentity && api?.baseURL == server
            && api?.hasSession == true && !userId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var authorized: Bool { connected && deadline.map { now() < $0 } == true }

    func isCurrent(_ scope: FamilyScope) -> Bool {
        authorized && scope.generation == generation && current == scope && scope.userId == userId
    }

    func begin() {
        guard !ended else { return }
        active = true
        online = false
        lock("正在检查网络…")
    }

    func setOnline(_ value: Bool) async {
        guard active, !ended else { return }
        let previous = online
        online = value
        if !value { lock(Self.disconnected) }
        else if !previous { await returnToList("") }
    }

    func suspend() {
        active = false
        online = false
        lock("共享内容已关闭。请重新联网核对。")
    }

    func end() {
        ended = true
        close()
        billReceipts.retainAuthorized([])
    }

    func close() {
        suspend()
        dismissal = UUID()
    }

    @discardableResult func onClear(_ cleanup: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        if authorized { cleanups[id] = cleanup } else { cleanup() }
        return id
    }

    func removeCleanup(_ id: UUID) { cleanups[id] = nil }

    /// Invalidate the selection before cancelling requests. A late callback, including a 401,
    /// cannot affect a new selection even when the user has returned to the same ledger.
    func lock(_ reason: String) {
        generation = UUID()
        deadline = nil
        current = nil
        directory = nil
        busy = false
        checking = nil
        message = reason
        expiryTask?.cancel()
        expiryTask = nil
        for task in requests.values { task.cancel() }
        requests.removeAll()
        let callbacks = cleanups.values
        cleanups.removeAll()
        for cleanup in callbacks { cleanup() }
    }

    func expireIfNeeded() {
        if deadline != nil && !authorized { lock(Self.disconnected) }
    }

    /// Start the 30-second lease at the request, never at delivery of a slow response.
    private func verified(_ list: FamilyDirectory, since start: ContinuousClock.Instant) throws {
        var until = start.advanced(by: .seconds(30))
        // Stop rendering at local session expiry even if the next membership check is later.
        if let expiry = api?.sessionExpiresAt {
            until = min(until, now().advanced(by: .seconds(expiry.timeIntervalSinceNow)))
        }
        guard connected, now() < until else { throw APIError.invalidResponse }
        deadline = until
        let ticket = generation
        billReceipts.retainAuthorized(list.spaces.map { $0.scope(for: userId, generation: ticket) })
        expiryTask?.cancel()
        expiryTask = Task { [weak self, until] in
            do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
            if self?.generation == ticket, self?.deadline == until { self?.expireIfNeeded() }
        }
    }

    func returnToList(_ reason: String) async {
        await discover(selecting: nil, reason: reason)
    }

    func select(_ space: FamilyDirectory.Space, generation ticket: UUID) async {
        guard ticket == generation, authorized, !busy, directory?.spaces.contains(space) == true else { return }
        await discover(selecting: space, reason: "")
    }

    private func discover(selecting selected: FamilyDirectory.Space?, reason: String) async {
        guard active, !ended, !Task.isCancelled else { return }
        lock(reason)
        guard connected else { message = Self.disconnected; return }
        let ticket = generation
        let start = now()
        busy = true
        defer { if ticket == generation { busy = false } }
        do {
            let list = try await fetchDirectory(ticket)
            guard ticket == generation else { return }
            try verified(list, since: start)
            if let selected {
                guard list.spaces.contains(selected) else { lock(Self.lost); return }
                current = selected.scope(for: userId, generation: ticket)
            } else {
                directory = list
            }
        } catch {
            guard ticket == generation else { return }
            let oldVersion = (error as? APIError)?.status == 404
            lock(oldVersion ? "当前服务器尚未启用家庭共享账本，请先升级服务端。" : Self.disconnected)
        }
    }

    private func fetchDirectory(_ ticket: UUID) async throws -> FamilyDirectory {
        let result = try await send("/spaces", ticket: ticket)
        try require(ticket)
        return try result.decode(FamilyDirectory.self).validated(for: userId)
    }

    @discardableResult func revalidate() async -> Bool {
        expireIfNeeded()
        guard authorized, !busy, !Task.isCancelled else { return false }
        let ticket = generation
        let check = UUID()
        checking = check
        let start = now()
        do {
            let list = try await fetchDirectory(ticket)
            guard generation == ticket, checking == check, !busy else { return false }
            guard authorized else { lock(Self.disconnected); return false }
            if let current {
                guard list.spaces.contains(where: { $0.scope(for: userId, generation: ticket) == current }) else {
                    billReceipts.retainAuthorized(list.spaces.map { $0.scope(for: userId, generation: ticket) })
                    lock(Self.lost)
                    return false
                }
            } else if list != directory {
                lock("账本或邀请已更新，请重新核对。")
                directory = list
            }
            try verified(list, since: start)
            return true
        } catch {
            if generation == ticket, checking == check { lock(Self.disconnected) }
            return false
        }
    }

    func create(name: String, generation ticket: UUID) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FamilyScope.validName(name) else { return }
        await changeDirectory(ticket, path: "/spaces", fields: ["name": .string(name)], status: 201,
                              success: "已创建共享账本，请从列表选择。") { value in
            value["name"] == .string(name) && value["role"] == .string("owner")
                && value["spaceId"].stringValue.map(FamilyScope.isID) == true
                && value["grantId"].stringValue.map(FamilyScope.isID) == true
        }
    }

    func respond(to invitation: FamilyDirectory.Invitation, accept: Bool, generation ticket: UUID) async {
        guard ticket == generation, directory?.invitations.contains(invitation) == true, !busy else { return }
        guard !invitation.isExpired else { await returnToList("邀请已到期，请联系所有者重新邀请。"); return }
        let path = "/spaces/\(invitation.spaceId)/invitations/\(invitation.invitationId)/actions"
        await changeDirectory(ticket, path: path, fields: ["spaceId": .string(invitation.spaceId),
            "invitationId": .string(invitation.invitationId), "action": .string(accept ? "accept" : "decline")],
            status: 200, success: accept ? "已加入，请从列表选择共享账本。" : "已拒绝邀请。") { value in
            guard value["spaceId"] == .string(invitation.spaceId) else { return false }
            if accept {
                return value["role"] == .string(invitation.role.rawValue)
                    && value["grantId"].stringValue.map(FamilyScope.isID) == true
            }
            return value["state"] == .string("declined") && value["invitationId"] == .string(invitation.invitationId)
        }
    }

    private func changeDirectory(_ ticket: UUID, path: String, fields: [String: JSONValue], status: Int,
                                 success: String, matches: (JSONValue) -> Bool) async {
        guard generation == ticket, authorized, directory != nil, !busy, !Task.isCancelled else { return }
        busy = true
        checking = nil
        var values = fields
        values["expectedUserId"] = .string(userId)
        values["operationId"] = .string(UUID().uuidString.lowercased())
        let notice: String
        do {
            let result = try await send(path, ticket: ticket, method: "POST", fields: values, status: status)
            try require(ticket)
            let reply = try result.decode(JSONValue.self)
            guard reply["userId"] == .string(userId), matches(reply) else { throw APIError.invalidResponse }
            notice = success
        } catch {
            guard generation == ticket else { return }
            guard let error = error as? APIError, [400, 404, 409].contains(error.status),
                  error.code != "SPACE_USER_CHANGED" else { lock(Self.disconnected); return }
            notice = "未能完成操作，请核对最新账本与邀请。"
        }
        guard ticket == generation else { return }
        guard !Task.isCancelled else { lock(Self.disconnected); return }
        await returnToList(notice)
    }

    func get<T: Decodable>(_ path: String, in scope: FamilyScope, query: [String: String] = [:]) async throws -> T {
        guard isCurrent(scope) else { throw CancellationError() }
        let paged = path == "/transactions" || path == "/audit"
        guard Self.allows(path, method: "GET", role: scope.role),
              query.isEmpty || (paged && query.count == 1 && query["cursor"]?.isEmpty == false) else {
            throw APIError.invalidPath
        }
        var components = URLComponents()
        components.path = "/spaces/\(scope.spaceId)" + path
        components.queryItems = [URLQueryItem(name: "grantId", value: scope.grantId)]
            + query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.string else { throw APIError.invalidPath }
        let response = try await scoped(url, in: scope, path: path, method: "GET", fields: nil, status: 200)
        return try payload(response, in: scope, checkGrant: true)
    }

    func write<T: Decodable>(_ path: String, in scope: FamilyScope, method: String = "POST",
                             fields: [String: JSONValue], operationId: String, status: Int = 200) async throws -> T {
        guard isCurrent(scope) else { throw CancellationError() }
        guard method != "GET", FamilyScope.isID(operationId),
              Self.allows(path, method: method, role: scope.role) else { throw APIError.invalidPath }
        let body = try scopedFields(fields, in: scope, operationId: operationId)
        let response = try await scoped("/spaces/\(scope.spaceId)" + path, in: scope, path: path,
                                        method: method, fields: body, status: status)
        // Member and transfer actions can replace or revoke the caller's grant.
        return try payload(response, in: scope, checkGrant: path.hasPrefix("/transactions"))
    }

    func export(in scope: FamilyScope, fields: [String: JSONValue], operationId: String) async throws -> FamilyDownload {
        guard isCurrent(scope), scope.role == .owner else { throw CancellationError() }
        let body = try scopedFields(fields, in: scope, operationId: operationId)
        let result = try await scoped("/spaces/\(scope.spaceId)/exports", in: scope, path: "/exports",
                                      method: "POST", fields: body, status: 200)
        guard isCurrent(scope), !Task.isCancelled else { throw CancellationError() }
        if result.mimeType == "text/csv" {
            guard result.headers["x-space-id"] == scope.spaceId, result.headers["x-grant-id"] == scope.grantId,
                  result.headers["x-user-id"] == userId, result.headers["x-operation-id"] == operationId else {
                lock(Self.lost)
                throw APIError.invalidResponse
            }
        } else {
            let _: JSONValue = try payload(result, in: scope, checkGrant: true)
        }
        return result
    }

    private static func allows(_ path: String, method: String, role: FamilyRole) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.first == "", parts.count >= 2 else { return false }
        let id = parts.count >= 3 && FamilyScope.isID(String(parts[2]))
        switch method {
        case "GET":
            if ["/accounts", "/categories", "/transactions"].contains(path) { return true }
            if ["/audit", "/members"].contains(path) { return role == .owner }
            return role != .viewer && parts.count == 3 && parts[1] == "operations" && id
        case "POST":
            if path == "/transactions" { return role != .viewer }
            if path == "/actions" { return true }
            return role == .owner && (path == "/invitations" || (parts.count == 4 && id
                && ["members", "invitations"].contains(String(parts[1])) && parts[3] == "actions"))
        case "PATCH", "DELETE": return role == .owner && parts.count == 3 && parts[1] == "transactions" && id
        default: return false
        }
    }

    private func scopedFields(_ fields: [String: JSONValue], in scope: FamilyScope, operationId: String) throws -> [String: JSONValue] {
        let common: [String: JSONValue] = ["expectedUserId": .string(userId), "spaceId": .string(scope.spaceId),
                                           "grantId": .string(scope.grantId), "operationId": .string(operationId)]
        guard FamilyScope.isOperationID(operationId), fields["userId"] == nil,
              common.keys.allSatisfy({ fields[$0] == nil }) else {
            throw APIError.invalidPath
        }
        return fields.merging(common) { _, new in new }
    }

    private struct Payload<T: Decodable>: Decodable {
        let userId: String
        let spaceId: String
        let grantId: String?
        let value: T
        private enum CodingKeys: CodingKey { case userId, spaceId, grantId }
        init(from decoder: Decoder) throws {
            let keys = try decoder.container(keyedBy: CodingKeys.self)
            userId = try keys.decode(String.self, forKey: .userId)
            spaceId = try keys.decode(String.self, forKey: .spaceId)
            grantId = try keys.decodeIfPresent(String.self, forKey: .grantId)
            value = try T(from: decoder)
        }
    }

    private func payload<T: Decodable>(_ result: FamilyDownload, in scope: FamilyScope, checkGrant: Bool) throws -> T {
        guard isCurrent(scope), !Task.isCancelled else { throw CancellationError() }
        guard let data = try? result.decode(Payload<T>.self), data.userId == userId,
              data.spaceId == scope.spaceId, !checkGrant || data.grantId == scope.grantId else {
            lock(Self.lost)
            throw APIError.invalidResponse
        }
        return data.value
    }

    private func scoped(_ route: String, in scope: FamilyScope, path: String, method: String,
                        fields: [String: JSONValue]?, status: Int) async throws -> FamilyDownload {
        guard isCurrent(scope) else { throw CancellationError() }
        do {
            let result = try await send(route, ticket: scope.generation, method: method, fields: fields,
                                        status: status, download: path == "/exports")
            guard isCurrent(scope) else { throw CancellationError() }
            return result
        } catch {
            guard generation == scope.generation, !Task.isCancelled else { throw CancellationError() }
            if error is CancellationError { expireIfNeeded(); throw error }
            let failure = error as? APIError ?? .invalidResponse
            let ambiguity = path.hasPrefix("/operations/") || (method == "POST" && !["/transactions", "/exports"].contains(path))
            if failure.status == 404 && ambiguity {
                // The service deliberately hides the distinction between a missing item and
                // revoked membership. Keep a pending receipt only under a verified grant.
                guard await revalidate(), isCurrent(scope) else { throw CancellationError() }
            } else if failure.status == 403 || failure.status == 404 ||
                        ["SPACE_USER_CHANGED", "SPACE_CHANGED", "SPACE_GRANT_CHANGED"].contains(failure.code) {
                billReceipts.revoke(scope)
                lock(Self.lost)
            } else if ![400, 409, 429].contains(failure.status) {
                lock(Self.disconnected)
            }
            throw failure
        }
    }

    private func require(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard ticket == generation, connected else { throw CancellationError() }
        if deadline != nil, !authorized { lock(Self.disconnected); throw CancellationError() }
    }

    private func send(_ path: String, ticket: UUID, method: String = "GET", fields: [String: JSONValue]? = nil,
                      status: Int = 200, download: Bool = false) async throws -> FamilyDownload {
        try require(ticket)
        guard let api else { throw CancellationError() }
        let id = UUID()
        let task = Task { @MainActor in
            try self.require(ticket)
            return try await api.familyRequest(path, method: method, body: fields.map(JSONValue.object),
                                              status: status, download: download)
        }
        requests[id] = task
        defer { requests[id] = nil }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        try require(ticket)
        return result
    }
}
