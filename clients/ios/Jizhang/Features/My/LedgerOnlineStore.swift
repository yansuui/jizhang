import Foundation
import Combine

/// An online confirmation is saved before sending. Only explicit retries can
/// send it again, after checking the original receipt and the current user.
protocol LedgerOnlineWrite: Codable, Equatable, Identifiable where ID == UUID {
    static var checkpointName: String { get }
    var body: JSONValue { get }
    var path: String { get }
    var targetsExisting: Bool { get }
    var method: String { get }
    var expectedStatus: Int { get }
    var receiptPath: String { get }
    func rejection(_ error: APIError) -> String?
    func matches(_ response: JSONValue) -> Bool
}

extension LedgerOnlineWrite {
    var operationID: String { id.uuidString.lowercased() }

    var method: String { "POST" }
    var expectedStatus: Int { 201 }
    var receiptPath: String { "/financial-planning/operations/" + operationID }

    func rejection(_ error: APIError) -> String? {
        if error.status == 400 && error.code == "VALIDATION" {
            return "未保存，请核对金额、日期和分类后重新录入。"
        }
        if (error.status == 409 && error.code == "CONFLICT") ||
            (error.status == 404 && error.code == "NOT_FOUND" && targetsExisting) {
            return "未保存，账户或关联记录已变化。请刷新后重新核对。"
        }
        return nil
    }

    func matchesReceipt(_ receipt: JSONValue) -> Bool {
        receipt["operationId"] == .string(operationID) && receipt["method"] == .string(method) &&
        receipt["resource"] == .string("/api/v1" + path) && receipt["statusCode"] == .integer(Int64(expectedStatus)) &&
        matches(receipt["response"])
    }
}

protocol LedgerOnlineBook: Decodable {
    associatedtype Write: LedgerOnlineWrite
    static var path: String { get }
    static var title: String { get }
    var userId: String { get }
    var valid: Bool { get }
}

@MainActor final class LedgerOnlineStore<Book: LedgerOnlineBook>: ObservableObject {
    typealias Write = Book.Write
    @Published private(set) var book: Book?
    @Published private(set) var busy = false
    @Published private(set) var pending: Write?
    @Published private(set) var notice: String?
    @Published private(set) var canRetry = false
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    var writable: Bool { book != nil && pending == nil && !busy && notice == nil }

    private func storage() throws -> LedgerOfflineBills {
        guard let store = api.offlineBills, store.current(api) else { throw LedgerOfflineError.unavailable }
        return store
    }

    private func refresh() async throws {
        let page: Book
        do {
            page = try await api.request(Book.path, expectedStatus: 200)
        } catch let error as APIError where error.status == 404 {
            throw APIError(status: 404, code: "UNAVAILABLE", message: "请升级服务端后再使用" + Book.title + "。")
        }
        guard page.valid else { throw LedgerDataError.invalidResponse }
        pending = try storage().onlineCheckpoint(Write.self, api: api, for: page.userId)
        book = page
    }

    func load(retry: Bool = false) async {
        guard !busy, !retry || canRetry else { return }
        let previous = pending
        busy = true
        notice = nil
        canRetry = false
        defer { busy = false }
        do {
            try await refresh()
            if let pending {
                await lookup(pending, retry: retry && previous == pending)
            }
        } catch {
            notice = error.localizedDescription
            if api.offlineBills?.current(api) != true { book = nil; pending = nil }
        }
    }

    func confirm(_ write: Write) async {
        guard writable, let book else { return }
        busy = true
        defer { busy = false }
        do {
            try storage().replaceOnlineCheckpoint(nil, with: write, api: api, for: book.userId)
            pending = write
            await send(write)
        } catch {
            notice = "未提交。请解锁设备、检查存储空间并重新读取记录。"
        }
    }

    private func send(_ write: Write) async {
        guard let user = book?.userId else { return }
        do {
            guard try storage().onlineCheckpoint(Write.self, api: api, for: user) == write else {
                throw LedgerOfflineError.unavailable
            }
            let response: JSONValue = try await api.request(write.path, method: write.method, body: write.body,
                                                            expectedStatus: write.expectedStatus)
            guard write.matches(response) else { throw LedgerDataError.invalidResponse }
            await finish(write)
        } catch let error as APIError {
            guard let reason = write.rejection(error) else {
                await lookup(write, retry: false)
                return
            }
            do {
                try storage().replaceOnlineCheckpoint(write, with: nil, api: api, for: user)
                pending = nil
                notice = reason
            } catch {
                notice = "请重新打开「" + Book.title + "」核对本机记录。"
            }
        } catch {
            await lookup(write, retry: false)
        }
    }

    private func lookup(_ write: Write, retry: Bool) async {
        do {
            let receipt: JSONValue = try await api.request(write.receiptPath, expectedStatus: 200)
            guard write.matchesReceipt(receipt) else {
                notice = "回执与提交内容不一致，请核对关联记录和账户。"
                return
            }
            await finish(write)
        } catch let error as APIError where error.status == 404 {
            if retry {
                await send(write)
            } else {
                canRetry = true
                notice = "暂未查到回执。请稍后核对，或用原编号和原内容重试。"
            }
        } catch {
            notice = "提交结果未确认。请联网后核对回执，避免重复记录。"
        }
    }

    private func finish(_ write: Write) async {
        guard let user = book?.userId else { return }
        // Notify after the refresh. A revision change restarts the view's loading task.
        defer { api.notifyLedgerChanged() }
        do {
            try storage().replaceOnlineCheckpoint(write, with: nil, api: api, for: user)
            pending = nil
            try await refresh()
        } catch {
            notice = "已保存，请刷新核对最新记录。"
        }
    }
}
