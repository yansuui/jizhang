import Foundation

// Wire models mirror the read APIs. Financial totals are never rebuilt from a page of rows.
struct LedgerPage<Item: Decodable>: Decodable {
    let items: [Item]
    let total: Int?
    let limit: Int?
    let offset: Int?
}

enum LedgerDataError: LocalizedError {
    case invalidResponse
    case changedPage
    case unsupportedSearch

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "服务器返回的数据不完整，请刷新重试。"
        case .changedPage: return "账单数据已变化，请下拉刷新后继续浏览。"
        case .unsupportedSearch: return "当前服务器尚不支持完整账单搜索，请升级服务后重试。仍可清空搜索并按账户、分类浏览。"
        }
    }
}

enum LedgerBillKind: Int, Codable, CaseIterable {
    case expense = 0
    case income = 1
    var title: String { self == .expense ? "支出" : "收入" }
}

struct LedgerTransaction: Codable, Identifiable {
    let id: String
    let type: LedgerBillKind
    let amountCents: Int64
    let categoryId: String
    let accountId: String
    let date: Int64
    let note: String
    let tags: [String]
    let isRefund: Bool
    let fundPurpose: LedgerPurpose?
    /// Present only when the server confirmed this income into the four-purpose split by ratio.
    let fundIncomeAllocated: Bool?
    let refundSummary: LedgerRefundSummary?
    var refundDetails: [LedgerRefundDetail]?
    let refundLinkedTxIds: [String]?
    let updatedAt: Int64

    var fundPurposeRevision: Int64?
    var offlineEdit: LedgerOfflineEdit?
    var loanId: String? = nil
    var installmentId: String? = nil

    /// Splits can change without touching the expense's own updatedAt. Keep hydrated
    /// details only while the list still describes the same refund amounts and state.
    func refundSource(replacing cached: LedgerTransaction?) -> LedgerTransaction {
        guard refundDetails == nil, let cached, cached.refundDetails != nil, id == cached.id,
              installmentId == cached.installmentId, updatedAt == cached.updatedAt, amountCents == cached.amountCents,
              refundSummary == cached.refundSummary else { return self }
        return cached
    }

    var kindTitle: String { isRefund ? "退款收入" : type.title }
    var sign: String { type == .income ? "+" : "−" }
}

struct LedgerRefundSummary: Codable, Equatable {
    /// The gross value of the linked receipts, never the amount refunded to this expense.
    let totalRefundCents: Int64
    let refundCount: Int
    let hasSharedRefund: Bool?
    let attributedRefundCents: Int64?
    let remainingRefundableCents: Int64?

    var receiptText: String {
        "\(refundCount) 笔 · 整笔合计 " + LedgerFormat.money(totalRefundCents)
    }

    func originalText(wrapping: Bool = false) -> String {
        let money = wrapping ? LedgerFormat.wrappingMoney : LedgerFormat.money
        guard let attributedRefundCents else { return "本单退款待核对，请升级服务端" }
        guard let remainingRefundableCents else {
            let status = hasSharedRefund == true ? "多单共享，待核对" : "退款待核对"
            return attributedRefundCents > 0 ? status + " · 本单已确认 " + money(attributedRefundCents) : status
        }
        let label = hasSharedRefund == true ? "本单已退 " : "已退 "
        return label + money(attributedRefundCents) + " · 剩余 " + money(remainingRefundableCents)
    }
}

struct LedgerRefundDetail: Codable, Identifiable {
    let id: String
    let amountCents: Int64
    let date: Int64
    let note: String
    let originalCount: Int?
    let attribution: String?
    let attributedCents: Int64?

    var originalAmount: Int64? {
        guard attribution == "direct" || attribution == "split",
              let attributedCents, attributedCents >= 0, attributedCents <= amountCents else { return nil }
        return attributedCents
    }

    var receiptText: String {
        let receipt = "整笔 " + LedgerFormat.wrappingMoney(amountCents)
        guard let originalAmount else { return receipt + " · 待核对" }
        if attribution == "direct" { return "+" + LedgerFormat.wrappingMoney(originalAmount) }
        return receipt + " · 本单 " + LedgerFormat.wrappingMoney(originalAmount)
    }
}

struct LedgerCategory: Codable, Identifiable {
    let id: String
    let name: String
    let type: Int
    let parentId: String?
    let icon: String
    let color: Int64
    let isBuiltin: Bool

    var updatedAt: Int64? = nil

    static func bookable(in categories: [LedgerCategory]) -> [LedgerCategory] {
        let parents = Set(categories.compactMap(\.parentId))
        return categories.filter { !parents.contains($0.id) }
    }

    static func defaultIncome(in categories: [LedgerCategory]) -> LedgerCategory? {
        let ordinary = categories.filter {
            $0.type == LedgerBillKind.income.rawValue && $0.id != "builtin-income-salary"
                && $0.id != "builtin-income-refund" && !$0.name.contains("工资") && !$0.name.contains("退款")
        }
        return ordinary.first { $0.id == "builtin-income-other" } ?? ordinary.first
    }
}

struct LedgerAccount: Decodable, Identifiable {
    let id: String
    let name: String
    let type: Int
    let initialBalanceCents: Int64
    let isBuiltin: Bool
    var disabled: Bool?
    var isDefaultPayment: Bool? = nil
    var icon: String? = nil
    var color: Int64? = nil
    var includeInAssets: Bool? = nil
    var updatedAt: Int64? = nil
}

struct LedgerAccountBalance: Decodable, Identifiable {
    let accountId: String
    let name: String
    let type: Int
    let balanceCents: Int64
    let initialBalanceCents: Int64
    let incomeCents: Int64
    let expenseCents: Int64
    let salaryCents: Int64
    var adjustmentCents: Int64? = nil
    var loanPrincipalCents: Int64? = nil
    var investmentCashCents: Int64? = nil
    let transferInCents: Int64
    let transferOutCents: Int64
    // Older servers still provide readable balances, without status management.
    var isBuiltin: Bool?
    var disabled: Bool?
    var updatedAt: Int64?
    var isDefaultPayment: Bool? = nil
    var icon: String? = nil
    var color: Int64? = nil
    var includeInAssets: Bool? = nil
    var id: String { accountId }
}

struct LedgerBalances: Decodable {
    let items: [LedgerAccountBalance]
    let totalBalanceCents: Int64
    let totalAssetsCents: Int64
    let totalLiabilitiesCents: Int64
    var receivableCents: Int64? = nil
    var payableCents: Int64? = nil
    var investmentValueCents: Int64? = nil
    var missingPriceCount: Int? = nil
}

struct LedgerMetadata {
    let categories: [LedgerCategory]
    let accounts: [LedgerAccount]

    static let empty = LedgerMetadata(categories: [], accounts: [])

    func categoryName(_ id: String) -> String {
        categories.first { $0.id == id }?.name ?? "历史分类"
    }

    func accountName(_ id: String) -> String {
        accounts.first { $0.id == id }?.name ?? "历史账户"
    }

    @MainActor static func load(api: APIClient) async throws -> LedgerMetadata {
        let categories: LedgerPage<LedgerCategory> = try await api.request("/categories?includeDeleted=true")
        let accounts: LedgerPage<LedgerAccount> = try await api.request("/accounts?includeDeleted=true")
        return LedgerMetadata(categories: categories.items, accounts: accounts.items)
    }
}

/// Only present the complete server breakdown for one scope. Never fill missing amounts
/// from a page of transactions, or assume missing values on a legacy server mean zero.
struct LedgerIncomeBreakdown: Equatable {
    let ordinaryIncomeCents: Int64
    let salaryIncomeCents: Int64
    let refundIncomeCents: Int64
    let incomeExcludingRefundsCents: Int64
    let netConsumptionCents: Int64

    init?(income: Int64, expense: Int64, salary: Int64?, refund: Int64?,
          ordinary: Int64?, excludingRefunds: Int64?, netConsumption: Int64?) {
        guard let salary, let refund, let ordinary, let excludingRefunds, let netConsumption,
              income >= 0, expense >= 0, salary >= 0, refund >= 0, ordinary >= 0,
              refund <= income, excludingRefunds == income - refund,
              ordinary == excludingRefunds - salary, netConsumption == expense - refund else { return nil }
        ordinaryIncomeCents = ordinary
        salaryIncomeCents = salary
        refundIncomeCents = refund
        incomeExcludingRefundsCents = excludingRefunds
        netConsumptionCents = netConsumption
    }
}

struct LedgerTrendPoint: Decodable, Identifiable {
    let month: String
    let monthStart: Int64
    let incomeCents: Int64
    let netExpenseCents: Int64
    let salaryIncomeCents: Int64?
    let refundIncomeCents: Int64?
    var surplusCents: Int64?
    var ordinaryIncomeCents: Int64?
    var incomeExcludingRefundsCents: Int64?
    var netConsumptionCents: Int64?
    var id: String { month }

    var breakdown: LedgerIncomeBreakdown? {
        // netExpenseCents is the historical name of the *gross* expense field.
        LedgerIncomeBreakdown(income: incomeCents, expense: netExpenseCents,
                              salary: salaryIncomeCents, refund: refundIncomeCents,
                              ordinary: ordinaryIncomeCents, excludingRefunds: incomeExcludingRefundsCents,
                              netConsumption: netConsumptionCents)
    }
}

struct LedgerTrendRange: Decodable {
    let from: Int64
    let to: Int64
    let months: Int
    let endMonth: String
    let label: String
}

struct LedgerTrend: Decodable {
    let items: [LedgerTrendPoint]
    let range: LedgerTrendRange?
    var truncated: Bool?
}

struct LedgerStatsWindow: Decodable {
    let kind: String
    let from: Int64
    let to: Int64
    let timeZone: String
    let label: String
    var calculatedAt: Int64?
}

struct LedgerBillQuery: Equatable, Hashable {
    var text = ""
    var type: Int? = nil
    var accountId: String? = nil
    var categoryId: String? = nil
    var tag: String? = nil
    // Inclusive start / exclusive end, matching the server's date predicates.
    var from: Int64? = nil
    var to: Int64? = nil

    func path(offset: Int = 0, limit: Int = 50) -> String {
        var values: [(String, String)] = [("limit", String(limit)), ("offset", String(offset))]
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { values.append(("search", trimmed)) }
        if let type { values.append(("type", String(type))) }
        if let accountId { values.append(("accountId", accountId)) }
        if let categoryId { values.append(("categoryId", categoryId)) }
        if let tag { values.append(("tag", tag)) }
        if let from { values.append(("from", String(from))) }
        if let to { values.append(("to", String(to))) }
        return LedgerURL.path("/transactions", values)
    }
}

enum LedgerURL {
    static func path(_ path: String, _ values: [(String, String)]) -> String {
        var components = URLComponents()
        components.path = path
        components.queryItems = values.map { URLQueryItem(name: $0.0, value: $0.1) }
        // '+' is legal in a query but many servers interpret it as a space.
        let query = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return path + (query.map { "?" + $0 } ?? "")
    }

    static func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? ""
    }
}
