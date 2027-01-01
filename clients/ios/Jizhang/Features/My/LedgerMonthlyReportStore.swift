import Combine
import Foundation

@MainActor final class LedgerMonthlyReportStore: ObservableObject {
    private let api: APIClient
    private var generation = 0
    private var ledgerRevision = -1
    @Published private var report: LedgerMonthlyReport?
    @Published private(set) var error: String?
    @Published private(set) var reviewing = false
    @Published private(set) var highlights: [String] = []
    @Published private(set) var reviewError: String?

    init(api: APIClient) { self.api = api }

    func visible(month: String, account: String?, scope: String) -> LedgerMonthlyReport? {
        guard api.hasSession, ledgerRevision == api.ledgerRevision, let report,
              report.month == month, report.accountId == account,
              scope == api.baseURL.absoluteString + "|" + report.userId else { return nil }
        return report
    }

    func reset() {
        generation += 1
        report = nil
        error = nil
        reviewing = false
        highlights = []
        reviewError = nil
    }

    func load(month: String, account: String?, scope: String) async {
        guard !Task.isCancelled else { return }
        reset()
        let ticket = generation
        ledgerRevision = api.ledgerRevision
        do {
            var fields = [("month", month)]
            if let account { fields.append(("accountId", account)) }
            let path = LedgerURL.path("/stats/monthly-report", fields)
            let value: LedgerMonthlyReport = try await api.request(path, expectedStatus: 200)
            guard generation == ticket, !Task.isCancelled, ledgerRevision == api.ledgerRevision else { return }
            let prefix = api.baseURL.absoluteString + "|"
            guard scope.hasPrefix(prefix) else { throw APIError.invalidResponse }
            try value.validate(month: month, account: account, user: String(scope.dropFirst(prefix.count)))
            report = value
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            self.error = (error as? APIError)?.status == 404
                ? "请升级服务端后再打开月报。原收支统计仍可使用。" : error.localizedDescription
        }
    }

    func review(month: String, account: String?, scope: String, confirmedRevision: String) async {
        guard !Task.isCancelled, !reviewing, let value = visible(month: month, account: account, scope: scope),
              value.canReview, confirmedRevision == value.revision else { return }
        let ticket = generation
        reviewing = true
        reviewError = nil
        defer { if generation == ticket { reviewing = false } }
        do {
            let result: LedgerMonthlyReview = try await api.request("/ai/monthly-report", method: "POST",
                                                                  body: value.confirmation, expectedStatus: 200)
            guard generation == ticket, !Task.isCancelled, visible(month: month, account: account, scope: scope) != nil else { return }
            highlights = try result.descriptions(for: value)
        } catch {
            guard generation == ticket, !Task.isCancelled, visible(month: month, account: account, scope: scope) != nil else { return }
            if (error as? APIError)?.status == 409 {
                reset()
                self.error = "月报数据或账号已变化。请重新读取，再确认要选读的月份。"
            } else {
                reviewError = "AI 选读未完成。" + error.localizedDescription
            }
        }
    }
}
