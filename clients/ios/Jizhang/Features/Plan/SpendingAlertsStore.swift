import Combine
import Foundation

extension SpendingAlertsPage {
    @MainActor static func fetch(api: APIClient, scope: String, month: String? = nil,
                                 offset: Int = 0, user: String? = nil) async throws -> SpendingAlertsPage {
        // Let the server choose the current Beijing month, including after returning from background.
        let query = month.map { "?month=\($0)&offset=\(offset)" } ?? ""
        do {
            let page: SpendingAlertsPage = try await api.request(path + query, expectedStatus: 200)
            guard page.valid(month: month, user: user, offset: offset),
                  scope == api.baseURL.absoluteString + "|" + page.userId
            else { throw APIError.invalidResponse }
            return page
        } catch let error as APIError where error.status == 404 {
            throw APIError(status: 404, code: "UNAVAILABLE", message: "请升级服务端后查看消费异常提醒。")
        }
    }
}

@MainActor final class SpendingAlertsStore: ObservableObject {
    @Published private(set) var list: SpendingAlertsList?
    @Published private(set) var loading = false
    @Published private(set) var saving = false
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    private let api: APIClient
    private var user: String?
    private var scope = ""
    private var generation = 0
    private var ledgerRevision: Int?

    init(api: APIClient) { self.api = api }

    var busy: Bool { loading || saving }
    var writable: Bool { list != nil && !busy && error == nil && ledgerRevision == api.ledgerRevision && api.hasSession }

    func load(month: String?, scope: String, notice message: String? = nil) async {
        guard !saving else { return }
        generation += 1
        let ticket = generation
        let revision = api.ledgerRevision
        if self.scope != scope || (month != nil && list?.first.month != month) { list = nil }
        self.scope = scope
        loading = true
        notice = message
        error = nil
        defer { if ticket == generation { loading = false } }
        do {
            let page = try await SpendingAlertsPage.fetch(api: api, scope: scope, month: month, user: user)
            guard ticket == generation, !Task.isCancelled, revision == api.ledgerRevision else { return }
            user = page.userId
            list = SpendingAlertsList(page)
            ledgerRevision = revision
        } catch {
            guard ticket == generation, !Task.isCancelled else { return }
            list = nil
            self.error = error.localizedDescription
        }
    }

    func next() async {
        guard writable, var current = list, current.hasMore else { return }
        let ticket = generation
        loading = true
        defer { if ticket == generation { loading = false } }
        do {
            let page = try await SpendingAlertsPage.fetch(api: api, scope: scope, month: current.first.month,
                                                         offset: current.items.count, user: current.first.userId)
            guard ticket == generation, !Task.isCancelled, ledgerRevision == api.ledgerRevision else { return }
            guard current.append(page) else {
                await load(month: current.first.month, scope: scope, notice: "提醒已变化，请从第一条重新核对。")
                return
            }
            list = current
        } catch {
            guard ticket == generation, !Task.isCancelled else { return }
            self.error = error.localizedDescription
            list = nil
        }
    }

    /// Only preference changes and dismissals are sent here. A failed PUT is never replayed automatically.
    func submit(_ write: SpendingAlertWrite) async {
        guard writable, let current = list else { return }
        guard write.applies(to: current) else {
            notice = "提醒已变化，请重新核对后再操作。"
            return
        }
        saving = true
        notice = nil
        defer { saving = false }
        do {
            let updated: SpendingAlertsPage = try await api.request(write.path, method: "PUT", body: write.body,
                                                                    expectedStatus: 200)
            guard write.accepts(updated) else { throw APIError.invalidResponse }
            list = SpendingAlertsList(updated)
            api.notifyLedgerChanged()
            ledgerRevision = api.ledgerRevision
        } catch let failure as APIError where failure.status == 409 {
            saving = false
            await load(month: current.first.month, scope: scope, notice: "提醒或设置已变化，请重新核对后再操作。")
        } catch {
            list = nil
            if let failure = error as? APIError, failure.status == 404 {
                self.error = "请升级服务端后使用消费异常提醒。"
            } else if let failure = error as? APIError, failure.isDefinitiveWriteRejection {
                self.error = failure.localizedDescription
            } else {
                self.error = "保存结果尚未确认，请重新读取提醒和设置后核对。"
            }
        }
    }
}
