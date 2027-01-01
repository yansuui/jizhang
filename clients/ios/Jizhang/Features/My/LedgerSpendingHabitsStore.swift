import Combine
import Foundation

@MainActor final class LedgerSpendingHabitsStore: ObservableObject {
    private let api: APIClient
    private var generation = 0
    private(set) var revision = -1
    private(set) var filter = LedgerStatisticsFilter()
    @Published private(set) var report: LedgerSpendingHabits?
    @Published private(set) var review: LedgerHabitReview?
    @Published private(set) var loading = false
    @Published private(set) var analyzing = false
    @Published private(set) var error: String?
    @Published private(set) var reviewError: String?

    init(api: APIClient) { self.api = api }

    func visible(scope: String) -> LedgerSpendingHabits? {
        guard let report, api.hasSession, revision == api.ledgerRevision,
              scope == api.baseURL.absoluteString + "|" + report.userId else { return nil }
        return report
    }

    func reset() {
        generation += 1
        report = nil
        review = nil
        error = nil
        reviewError = nil
        analyzing = false
        loading = false
    }

    func load(filter: LedgerStatisticsFilter, source: LedgerStatisticsReport?, scope: String) async {
        guard !Task.isCancelled else { return }
        reset()
        self.filter = filter
        revision = api.ledgerRevision
        let ticket = generation
        var fields = filter.fields
        let anchor = source?.window.calculatedAt
        if let anchor { fields.append(("at", String(anchor))) }
        loading = true
        defer { if generation == ticket { loading = false } }
        do {
            let path = LedgerURL.path(LedgerSpendingHabits.path, fields)
            let value: LedgerSpendingHabits = try await api.request(path, expectedStatus: 200)
            guard ticket == generation, !Task.isCancelled, revision == api.ledgerRevision else { return }
            let prefix = api.baseURL.absoluteString + "|"
            guard scope.hasPrefix(prefix) else { throw APIError.invalidResponse }
            try value.validate(for: filter, anchor: anchor, user: String(scope.dropFirst(prefix.count)))
            if let source, !value.matches(source) {
                self.error = "支出或退款与刚才的收支统计不一致。点重试读取最新数据，或返回统计页刷新。"
                return
            }
            report = value
        } catch {
            guard ticket == generation, !Task.isCancelled else { return }
            self.error = (error as? APIError)?.status == 404
                ? "请升级服务端后查看消费习惯。原收支统计仍可使用。" : error.localizedDescription
        }
    }

    /// Only an explicit tap can send a request. Never replay it after refreshing, changing scopes or reconnecting.
    func analyze(scope: String, confirmedRevision: String) async {
        guard !analyzing, let value = visible(scope: scope), value.canAnalyze,
              value.revision == confirmedRevision else { return }
        let ticket = generation
        review = nil
        reviewError = nil
        analyzing = true
        defer { if generation == ticket { analyzing = false } }
        do {
            let body = try value.confirmation(filter)
            let result: LedgerHabitReview = try await api.request("/ai/spending-habits", method: "POST",
                                                                  body: body, expectedStatus: 200)
            guard ticket == generation, !Task.isCancelled, visible(scope: scope) != nil else { return }
            try result.validate(value)
            review = result
        } catch {
            guard ticket == generation, !Task.isCancelled, visible(scope: scope) != nil else { return }
            if (error as? APIError)?.status == 409 {
                report = nil
                self.error = "账单或账号已变化，请重新读取后再选择。"
            } else {
                reviewError = "AI 选读未完成。" + error.localizedDescription
            }
        }
    }
}

struct LedgerHabitPage: Decodable {
    struct Item: Identifiable, Decodable {
        let id: String
        let date: Int64
        let accountId: String
        let accountName: String
        let categoryId: String
        let categoryName: String
        let amountCents: Int64

        func belongs(to group: String) -> Bool {
            if group == "all" { return true }
            if group.hasPrefix("category:") { return group == "category:" + categoryId }
            let instant = Date(timeIntervalSince1970: Double(date) / 1000)
            let parts = LedgerBillDates.calendar.dateComponents([.hour, .minute, .second], from: instant)
            guard let hour = parts.hour, (0...23).contains(hour) else { return false }
            if hour == 0, parts.minute == 0, parts.second == 0, date % 1000 == 0 { return group == "unknown" }
            return group == LedgerSpendingHabits.slotIDs[hour / 6]
        }
    }

    let userId: String
    let revision: String
    let group: String
    let side: LedgerSpendingHabits.Side
    let total: Int
    let amountCents: Int64
    let offset: Int
    let limit: Int
    let items: [Item]

    func validate(report: LedgerSpendingHabits, selected: LedgerSpendingHabits.Group,
                  period: LedgerSpendingHabits.Side, prior: [Item]) throws {
        let expected = selected.sample(period)
        let window = report.range(period)
        guard userId == report.userId, revision == report.revision, group == selected.id, side == period,
              total == expected.count, amountCents == expected.amountCents, offset == prior.count, limit == 50,
              items.count == min(limit, total - offset) else { throw LedgerDataError.changedPage }
        var ids = Set(prior.map(\.id))
        var last = prior.last
        var remaining = amountCents
        let categories = Dictionary(uniqueKeysWithValues: report.categories.filter {
            $0.sample(period).count > 0
        }.map { ($0.id, $0.title) })
        for item in prior { remaining -= item.amountCents }
        for item in items {
            guard !item.id.isEmpty, ids.insert(item.id).inserted, item.date >= window.from, item.date < window.to,
                  !item.accountId.isEmpty, !item.categoryId.isEmpty, item.amountCents >= 0, item.amountCents <= remaining,
                  categories["category:" + item.categoryId] == item.categoryName,
                  report.accountId == nil || report.accountId == item.accountId, item.belongs(to: group)
            else { throw LedgerDataError.changedPage }
            if let last, !(last.date > item.date || (last.date == item.date && last.id.utf8.lexicographicallyPrecedes(item.id.utf8))) {
                throw LedgerDataError.changedPage
            }
            last = item
            remaining -= item.amountCents
        }
        if ids.count == total {
            let days = Set((prior + items).lazy.map { LedgerFormat.dayKey($0.date) })
            guard remaining == 0, days.count == expected.activeDays else { throw LedgerDataError.changedPage }
        }
    }
}

@MainActor final class LedgerHabitEntriesStore: ObservableObject {
    typealias Side = LedgerSpendingHabits.Side
    private var generation = 0
    @Published private(set) var items: [LedgerHabitPage.Item] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    private(set) var side: Side?

    func load(api: APIClient, filter: LedgerStatisticsFilter, report: LedgerSpendingHabits,
              group: LedgerSpendingHabits.Group, period: Side, more: Bool = false) async {
        guard !Task.isCancelled, let at = report.window.calculatedAt else { return }
        if more {
            guard side == period, !loading, items.count < group.sample(period).count else { return }
        } else {
            side = period
            items = []
        }
        generation += 1
        let ticket = generation
        let revision = api.ledgerRevision
        error = nil
        loading = true
        defer { if ticket == generation { loading = false } }
        let fields = filter.fields + [
            ("at", String(at)), ("revision", report.revision), ("group", group.id),
            ("side", period.rawValue), ("offset", String(items.count))
        ]
        let path = LedgerURL.path(LedgerSpendingHabits.path + "/entries", fields)
        do {
            let page: LedgerHabitPage = try await api.request(path, expectedStatus: 200)
            guard ticket == generation, !Task.isCancelled, api.ledgerRevision == revision else { return }
            try page.validate(report: report, selected: group, period: period, prior: items)
            items += page.items
        } catch {
            guard ticket == generation, !Task.isCancelled else { return }
            items = []
            self.error = (error as? APIError)?.status == 409 || error is LedgerDataError
                ? "明细与报表不一致，请返回消费习惯下拉刷新。" : error.localizedDescription
        }
    }
}
