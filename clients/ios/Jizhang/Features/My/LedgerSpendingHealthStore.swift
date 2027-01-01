import Combine
import Foundation

@MainActor final class LedgerSpendingHealthStore: ObservableObject {
    private let api: APIClient
    private let scope: String
    private let defaults: UserDefaults
    private let preference: String
    private var generation = 0
    private var revision = -1
    @Published private(set) var enabled: Bool
    @Published private(set) var error: String?
    @Published private var result: LedgerSpendingHealth?

    init(api: APIClient, scope: String, defaults: UserDefaults = .standard) {
        self.api = api
        self.scope = scope
        self.defaults = defaults
        preference = "jizhang.spendingHealth.enabled." + scope
        enabled = defaults.bool(forKey: preference)
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        reset()
        enabled = value
        defaults.set(value, forKey: preference)
    }

    private func reset() {
        generation += 1
        result = nil
        error = nil
    }

    func visible(month: String) -> LedgerSpendingHealth? {
        guard enabled, api.hasSession, revision == api.ledgerRevision, let result,
              result.month == month, scope == api.baseURL.absoluteString + "|" + result.userId else { return nil }
        return result
    }

    func load(month: String, hidden: Bool = false) async {
        guard !Task.isCancelled else { return }
        reset()
        guard enabled, !hidden else { return }
        let ticket = generation
        revision = api.ledgerRevision
        do {
            let prefix = api.baseURL.absoluteString + "|"
            guard scope.hasPrefix(prefix), scope.count > prefix.count else { throw APIError.invalidResponse }
            let path = LedgerURL.path("/stats/spending-health", [("month", month)])
            let report: LedgerSpendingHealth = try await api.request(path, expectedStatus: 200)
            guard ticket == generation, revision == api.ledgerRevision, !Task.isCancelled, api.hasSession else { return }
            try report.validate(month: month, user: String(scope.dropFirst(prefix.count)))
            result = report
        } catch {
            guard ticket == generation, revision == api.ledgerRevision, !Task.isCancelled else { return }
            self.error = (error as? APIError)?.status == 404
                ? "请升级服务端后再查看消费健康度。原收支统计仍可使用。" : error.localizedDescription
        }
    }
}
