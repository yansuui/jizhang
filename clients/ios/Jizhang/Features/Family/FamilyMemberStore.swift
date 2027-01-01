import Combine
import Foundation

@MainActor protocol FamilyMemberAccess: AnyObject {
    func isCurrent(_ scope: FamilyScope) -> Bool
    func get<T: Decodable>(_ path: String, in scope: FamilyScope, query: [String: String]) async throws -> T
    func write<T: Decodable>(_ path: String, in scope: FamilyScope, method: String,
                             fields: [String: JSONValue], operationId: String, status: Int) async throws -> T
    func lock(_ message: String)
    func returnToList(_ message: String) async
    func onClear(_ cleanup: @escaping @MainActor () -> Void) -> UUID
    func removeCleanup(_ id: UUID)
}

extension FamilySession: FamilyMemberAccess {}

@MainActor final class FamilyMemberStore: ObservableObject {
    private let session: any FamilyMemberAccess
    private var cleanup: UUID?
    private var sending = false
    private var pendingOperation: String?
    private static let unknownResult = "成员操作的结果尚未确认，请重新连接后核对账本列表和成员状态。"
    let scope: FamilyScope
    @Published private(set) var directory: FamilyMemberDirectory?
    @Published private(set) var busy = false
    @Published private(set) var notice: String?

    init(session: any FamilyMemberAccess, scope: FamilyScope) {
        self.session = session
        self.scope = scope
    }

    private var active: Bool { !Task.isCancelled && session.isCurrent(scope) }

    func load() async {
        guard active, !busy else { return }
        if cleanup == nil {
            cleanup = session.onClear { [weak self] in self?.clear() }
        }
        guard let token = cleanup, scope.role == .owner else { return }
        pendingOperation = nil
        busy = true
        defer { if cleanup == token { busy = false } }
        notice = nil
        await readDirectory(token)
    }

    func close() {
        guard let cleanup else { return }
        session.removeCleanup(cleanup)
        // Leaving, archiving or accepting ownership may already have retired this grant.
        // Do not leave the previous selection usable while the write result is unknown.
        let unresolved = sending && session.isCurrent(scope)
        clear()
        if unresolved { session.lock(Self.unknownResult) }
    }

    private func clear() {
        cleanup = nil
        pendingOperation = nil
        sending = false
        directory = nil
        notice = nil
        busy = false
    }

    func refresh() async {
        guard active, cleanup != nil, !busy else { return }
        pendingOperation = nil
        if scope.role == .owner {
            await load()
        } else {
            // Nonowners receive transfer proposals via discovery only.
            await session.returnToList("请重新选择共享账本，核对你的角色和待处理的转让。")
        }
    }

    private func readDirectory(_ token: UUID) async {
        directory = nil
        do {
            let page: FamilyMemberDirectory = try await session.get("/members", in: scope, query: [:])
            guard active, cleanup == token else { return }
            guard page.valid(in: scope) else { throw APIError.invalidResponse }
            directory = page
        } catch {
            guard active, cleanup == token else { return }
            session.lock("无法核对共享账本成员，请重新连接后查看。")
        }
    }

    func prepare(_ action: FamilyMemberAction) -> FamilyMemberRequest? {
        guard active, cleanup != nil, !busy else { return nil }
        let request = FamilyMemberRequest(action, in: scope, directory: directory)
        pendingOperation = request?.operationId
        return request
    }

    func cancelConfirmation() { pendingOperation = nil }

    /// Read back the server's roster after writes. An ambiguous result never becomes an automatic retry.
    func confirm(_ request: FamilyMemberRequest) async {
        guard active, let token = cleanup, !busy, pendingOperation == request.operationId,
              request.applies(to: scope, directory: directory) else { return }
        pendingOperation = nil
        busy = true
        sending = true
        defer { if cleanup == token { sending = false; busy = false } }
        notice = nil
        directory = nil
        let message: String
        do {
            let response: JSONValue = try await session.write(request.path, in: scope, method: "POST",
                fields: request.fields, operationId: request.operationId, status: request.status)
            guard cleanup == token, session.isCurrent(scope) else { return }
            try Task.checkCancellation()
            guard request.accepts(response) else { throw APIError.invalidResponse }
            message = request.action.successMessage
        } catch let failure as APIError where !Task.isCancelled && [400, 404, 409].contains(failure.status) {
            guard active, cleanup == token else { return }
            if case .invite = request.action, failure.status == 404 {
                message = "无法邀请此账号。请核对对方在当前服务器上的账号编号。"
            } else {
                message = "本次操作未通过，请核对最新成员和邀请状态。"
            }
        } catch {
            guard cleanup == token, session.isCurrent(scope) else { return }
            session.lock(Self.unknownResult)
            return
        }
        sending = false
        if request.returnsToList {
            await session.returnToList(message)
        } else {
            await readDirectory(token)
            if active, cleanup == token { notice = message }
        }
    }
}

private extension FamilyMemberAction {
    var successMessage: String {
        switch self {
        case .invite: return "邀请已发送，等待对方接受。"
        case .revoke: return "已撤回邀请。"
        case .changeRole: return "已更改成员角色。"
        case .remove: return "已移除成员，原有收支仍保留。"
        case .transfer: return "转让请求已发送，等待对方接受。"
        case .cancelTransfer: return "已取消转让。"
        case .acceptTransfer: return "你已成为所有者，请重新选择账本。"
        case .declineTransfer: return "已拒绝转让，你的角色保持不变。"
        case .leave: return "已退出共享账本。"
        case .archive: return "共享账本已归档，所有在线入口都已关闭。"
        }
    }
}
