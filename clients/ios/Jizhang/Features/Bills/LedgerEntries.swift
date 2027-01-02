import Foundation
import Combine

/// The combined ledger carries only dates and account from Bills. Category, tag and
/// transaction search have no equivalent on independent salaries and transfers.
struct LedgerEntriesQuery: Hashable {
    enum Filter: String, CaseIterable {
        case all, cashflow, income, expense, salary, ordinary, refund, transfer
        case standaloneIncome, categorizedIncome, incomeExcludingRefunds, netConsumption, fixedExpense
        var title: String {
            switch self {
            case .all: return "全部流水"
            case .cashflow: return "全部收支"
            case .income: return "全部收入"
            case .expense: return "支出"
            case .salary: return "工资"
            case .ordinary: return "普通收入"
            case .refund: return "退款"
            case .transfer: return "转账"
            case .standaloneIncome: return "独立登记的收入"
            case .categorizedIncome: return "收入分类合计"
            case .incomeExcludingRefunds: return "不含退款收入"
            case .netConsumption: return "净消费"
            case .fixedExpense: return "已核对固定支出"
            }
        }
    }

    var filter: Filter
    var scope: LedgerBillQuery

    init(bills: LedgerBillQuery, filter: Filter = .all) {
        self.filter = filter
        scope = LedgerBillQuery(accountId: bills.accountId, from: bills.from, to: bills.to)
    }

    init(window: LedgerStatsWindow, account: String?, filter: Filter) {
        self.init(bills: LedgerBillQuery(accountId: account, from: window.from, to: window.to), filter: filter)
    }

    func path(offset: Int = 0, limit: Int = 50) -> String {
        var values = [("kind", filter.rawValue), ("limit", String(limit)), ("offset", String(offset))]
        if let account = scope.accountId { values.append(("accountId", account)) }
        if let from = scope.from { values.append(("from", String(from))) }
        if let to = scope.to { values.append(("to", String(to))) }
        return LedgerURL.path("/ledger-entries", values)
    }
}

extension LedgerTrendPoint {
    func ledgerQuery(_ filter: LedgerEntriesQuery.Filter) -> LedgerEntriesQuery? {
        guard (0..<253_402_300_800_000).contains(monthStart),
              LedgerFormat.dayKey(monthStart) == month + "-01" else { return nil }
        let date = Date(timeIntervalSince1970: Double(monthStart) / 1000)
        let bills = LedgerBillDates.monthQuery(containing: date)
        guard bills.from == monthStart else { return nil }
        return LedgerEntriesQuery(bills: bills, filter: filter)
    }
}

struct LedgerEntry: Decodable, Identifiable {
    enum Source: String, Decodable { case transaction, salary, transfer }
    struct ID: Hashable {
        let source: Source
        let record: String
    }
    enum Destination {
        case bill(category: String, account: String)
        case salary(account: String)
        case transfer(LedgerTransfer)
    }
    let id: ID
    let kind: LedgerEntriesQuery.Filter
    let date: Int64
    let amountCents: Int64
    let note: String
    let destination: Destination

    private enum CodingKeys: CodingKey {
        case id, source, kind, date, amountCents, note, accountId, categoryId
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        id = try ID(source: data.decode(Source.self, forKey: .source), record: data.decode(String.self, forKey: .id))
        date = try data.decode(Int64.self, forKey: .date)
        amountCents = try data.decode(Int64.self, forKey: .amountCents)
        note = try data.decode(String.self, forKey: .note)
        let raw = try data.decode(String.self, forKey: .kind)
        guard !id.record.isEmpty, amountCents > 0, let kind = LedgerEntriesQuery.Filter(rawValue: raw) else {
            throw LedgerDataError.invalidResponse
        }
        self.kind = kind
        switch (id.source, kind) {
        case (.transaction, .expense), (.transaction, .ordinary), (.transaction, .refund), (.transaction, .salary):
            destination = try .bill(category: data.decode(String.self, forKey: .categoryId),
                                    account: data.decode(String.self, forKey: .accountId))
        case (.salary, .salary):
            destination = try .salary(account: data.decode(String.self, forKey: .accountId))
        case (.transfer, .transfer):
            destination = try .transfer(LedgerTransfer(from: decoder))
        default:
            throw LedgerDataError.invalidResponse
        }
    }

    var direction: LedgerBillKind? {
        switch kind {
        case .expense: return .expense
        case .transfer: return nil
        default: return .income
        }
    }

    func matches(_ query: LedgerEntriesQuery) -> Bool {
        let scope = query.scope
        if let from = scope.from, date < from { return false }
        if let to = scope.to, date >= to { return false }
        switch query.filter {
        case .all: break
        case .cashflow: guard direction != nil else { return false }
        case .income: guard direction == .income else { return false }
        case .standaloneIncome: guard id.source == .salary else { return false }
        case .categorizedIncome: guard id.source == .transaction, direction == .income else { return false }
        case .incomeExcludingRefunds: guard kind == .ordinary || kind == .salary else { return false }
        case .netConsumption: guard kind == .expense || kind == .refund else { return false }
        case .fixedExpense: guard kind == .expense else { return false }
        default: guard query.filter == kind else { return false }
        }
        guard let account = scope.accountId else { return true }
        switch destination {
        case .bill(_, let id), .salary(let id): return id == account
        case .transfer(let item): return item.fromAccountId == account || item.toAccountId == account
        }
    }

    func precedes(_ other: Self) -> Bool {
        if date != other.date { return date > other.date }
        if id.source != other.id.source { return id.source.rawValue < other.id.source.rawValue }
        return id.record.utf8.lexicographicallyPrecedes(other.id.record.utf8)
    }
}

struct LedgerEntriesPage: Decodable {
    struct Summary: Decodable, Equatable {
        let incomeCents: Int64
        let salaryIncomeCents: Int64
        let refundIncomeCents: Int64
        let expenseCents: Int64
        let surplusCents: Int64
        let transferCents: Int64
        var netConsumptionCents: Int64?

        func amount(for filter: LedgerEntriesQuery.Filter) -> Int64? {
            switch filter {
            case .all, .cashflow: return surplusCents
            case .netConsumption: return netConsumptionCents
            case .expense, .fixedExpense: return expenseCents
            case .transfer: return transferCents
            default: return incomeCents
            }
        }

        func matches(_ filter: LedgerEntriesQuery.Filter) -> Bool {
            if filter != .all && filter != .transfer && transferCents != 0 { return false }
            if let netConsumptionCents, netConsumptionCents != expenseCents - refundIncomeCents { return false }
            switch filter {
            case .all, .cashflow: return true
            case .transfer: return incomeCents == 0 && expenseCents == 0
            case .expense, .fixedExpense: return incomeCents == 0
            case .netConsumption: return netConsumptionCents != nil && incomeCents == refundIncomeCents
            case .salary, .standaloneIncome: return expenseCents == 0 && incomeCents == salaryIncomeCents
            case .refund: return expenseCents == 0 && incomeCents == refundIncomeCents
            case .incomeExcludingRefunds: return expenseCents == 0 && refundIncomeCents == 0
            case .ordinary: return expenseCents == 0 && refundIncomeCents == 0 && salaryIncomeCents == 0
            case .income, .categorizedIncome: return expenseCents == 0
            }
        }
    }
    let items: [LedgerEntry]
    let total: Int
    let limit: Int
    let offset: Int
    let revision: String
    let summary: Summary

    /// Compare the server's full result with the original link, never a partial page or a new filter.
    func changeNotice(query: LedgerEntriesQuery, original: LedgerEntriesQuery,
                      expectedCents: Int64?, expectedCount: Int?) -> String? {
        guard query == original else { return nil }
        if let expectedCount, total != expectedCount {
            return "已核对原单笔数与月报不同，请返回刷新后核对。"
        }
        if let expectedCents, summary.amount(for: query.filter) != expectedCents {
            return "最新合计与入口摘要不同，请返回刷新后核对。"
        }
        return nil
    }

    func validate(query: LedgerEntriesQuery, offset expected: Int, limit pageSize: Int) throws {
        guard limit == pageSize, offset == expected, total >= offset, offset >= 0,
              items.count == min(pageSize, total - offset), !revision.isEmpty,
              Set(items.map(\.id)).count == items.count, items.allSatisfy({ $0.matches(query) }),
              zip(items, items.dropFirst()).allSatisfy({ $0.0.precedes($0.1) }),
              summary.incomeCents >= 0, summary.expenseCents >= 0, summary.transferCents >= 0,
              summary.salaryIncomeCents >= 0, summary.refundIncomeCents >= 0,
              summary.salaryIncomeCents <= summary.incomeCents - summary.refundIncomeCents,
              summary.surplusCents == summary.incomeCents - summary.expenseCents,
              summary.matches(query.filter)
        else { throw LedgerDataError.invalidResponse }
    }
}

@MainActor final class LedgerEntriesStore: ObservableObject {
    struct ReadKey: Hashable {
        let identity: UUID
        let revision: Int
        let query: LedgerEntriesQuery
    }

    @Published private(set) var metadata = LedgerMetadata.empty
    @Published private(set) var items: [LedgerEntry] = []
    @Published private(set) var first: LedgerEntriesPage?
    @Published private(set) var error: String?
    @Published private(set) var loading = false
    private var key: ReadKey?
    private var generation = 0
    private let pageSize: Int
    var hasMore: Bool { items.count < (first?.total ?? 0) }

    init(pageSize: Int = 50) { self.pageSize = pageSize }

    func reload(api: APIClient, query: LedgerEntriesQuery, force: Bool = true) async {
        let request = ReadKey(identity: api.identity, revision: api.ledgerRevision, query: query)
        if !force, request == key, first != nil, error == nil { return }
        generation += 1
        let ticket = generation
        if key?.identity != request.identity { metadata = .empty }
        if key != request { first = nil; items = [] }
        key = request
        loading = true
        error = nil
        defer { if generation == ticket { loading = false } }
        do {
            let page: LedgerEntriesPage
            do {
                page = try await api.request(query.path(limit: pageSize))
            } catch let failure as APIError where failure.status == 400 &&
                [.standaloneIncome, .categorizedIncome, .incomeExcludingRefunds, .netConsumption, .fixedExpense].contains(query.filter) {
                if generation == ticket && !Task.isCancelled {
                    error = "服务端未接受此筛选，请检查日期、账户和服务端版本。可切回全部收支核对。"
                }
                return
            } catch let failure as APIError where failure.status == 404 {
                if generation == ticket && !Task.isCancelled {
                    error = "请升级服务端以查看统一流水。普通账单、工资记录和账户转账仍可分别查看。"
                }
                return
            }
            try page.validate(query: query, offset: 0, limit: pageSize)
            let metadata = try await LedgerMetadata.load(api: api)
            guard generation == ticket, !Task.isCancelled, api.ledgerRevision == request.revision else { return }
            self.metadata = metadata
            first = page
            items = page.items
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func next(api: APIClient, query: LedgerEntriesQuery) async {
        let request = ReadKey(identity: api.identity, revision: api.ledgerRevision, query: query)
        guard key == request, let first, hasMore, !loading, error == nil else { return }
        let ticket = generation
        let offset = items.count
        loading = true
        defer { if generation == ticket { loading = false } }
        do {
            let page: LedgerEntriesPage = try await api.request(query.path(offset: offset, limit: pageSize))
            guard generation == ticket, !Task.isCancelled, api.ledgerRevision == request.revision else { return }
            guard first.revision == page.revision, first.total == page.total, first.summary == page.summary else {
                throw LedgerDataError.changedPage
            }
            try page.validate(query: query, offset: offset, limit: pageSize)
            guard let last = items.last, let next = page.items.first, last.precedes(next),
                  Set(items.map(\.id)).isDisjoint(with: page.items.map(\.id)) else { throw LedgerDataError.changedPage }
            items.append(contentsOf: page.items)
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}
