import Foundation

enum LedgerStatisticsPeriod: Hashable {
    case month(String?)
    case year(Int?)
    case last30
    case custom(start: String, end: String)

    var kind: String {
        switch self {
        case .month: return "month"
        case .year: return "year"
        case .last30: return "last30"
        case .custom: return "custom"
        }
    }

    var fields: [(String, String)] {
        switch self {
        case .month(let key?): return [("month", key)]
        case .year(let year?): return [("year", String(year))]
        case .custom(let start, let end): return [("start", start), ("end", end)]
        default: return []
        }
    }

    var comparisonTitle: String {
        switch self {
        case .month: return "月度环比"
        case .year: return "年度同比"
        case .last30: return "与前 30 天对比"
        case .custom: return "与上一等长区间对比"
        }
    }

    static func range(start: Date, end: Date) -> Self? {
        guard let bounds = LedgerBillDates.range(start: start, end: end) else { return nil }
        return .custom(start: LedgerFormat.dayKey(bounds.from), end: LedgerFormat.dayKey(bounds.to - 1))
    }

    func matches(_ window: LedgerStatsWindow) -> Bool {
        guard window.kind == kind, window.timeZone == "Asia/Shanghai", window.to > window.from,
              window.from >= 0, window.to <= 253_402_300_800_000,
              let clock = window.calculatedAt, (0...253_402_300_800_000).contains(clock) else { return false }
        let first = LedgerFormat.dayKey(window.from)
        let last = LedgerFormat.dayKey(window.to - 1)
        let today = LedgerFormat.dayKey(clock)
        let date = Date(timeIntervalSince1970: Double(window.from) / 1_000)
        switch self {
        case .month(let key):
            let month = LedgerBillDates.month(containing: date)
            return String(first.prefix(7)) == (key ?? String(today.prefix(7))) &&
                month.from == window.from && month.to == window.to
        case .year(let selected):
            let year = selected.map { String($0) } ?? String(today.prefix(4))
            return first == year + "-01-01" && last == year + "-12-31" && isWholeDays(window)
        case .last30:
            return window.to == clock && window.from == clock - 2_592_000_000
        case .custom(let start, let end):
            return first == start && last == end && isWholeDays(window)
        }
    }

    private func isWholeDays(_ window: LedgerStatsWindow) -> Bool {
        let bounds = LedgerBillDates.range(start: Date(timeIntervalSince1970: Double(window.from) / 1_000),
                                           end: Date(timeIntervalSince1970: Double(window.to - 1) / 1_000))
        return bounds?.from == window.from && bounds?.to == window.to
    }
}

struct LedgerStatisticsFilter: Hashable {
    var period: LedgerStatisticsPeriod = .month(nil)
    var accountID: String?

    var fields: [(String, String)] {
        var fields = [("kind", period.kind)] + period.fields
        if let accountID { fields.append(("accountId", accountID)) }
        return fields
    }

    var path: String { LedgerURL.path("/stats/report", fields) }

    /// Only an explicit drill-down changes the report period.
    mutating func selectMonth(_ proposed: String?, in points: [LedgerTrendPoint]) {
        guard let proposed, points.contains(where: { $0.month == proposed }) else { return }
        period = .month(proposed)
    }

    func highlighted(in points: [LedgerTrendPoint]) -> LedgerTrendPoint? {
        guard case .month(let key) = period else { return nil }
        return key == nil ? points.last : points.first { $0.month == key }
    }
}

extension LedgerTrend {
    func preview(month: String?, filter: LedgerStatisticsFilter) -> LedgerTrendPoint? {
        items.first { $0.month == month } ?? filter.highlighted(in: items) ?? items.last
    }

    var displayRange: String? {
        guard let first = items.first?.month, let last = items.last?.month else { return nil }
        if first == last { return LedgerFormat.monthDisplay(first) }
        return LedgerFormat.monthDisplay(first) + " 至 " + LedgerFormat.monthDisplay(last)
    }
}

struct LedgerStatisticsReport: Decodable {
    struct Category: Decodable, Identifiable {
        let categoryId: String
        let categoryName: String
        let amountCents: Int64
        let ratio: Double
        var id: String { categoryId }
    }

    struct Summary: Decodable {
        let incomeCents: Int64
        let expenseCents: Int64
        let surplusCents: Int64
        let salaryIncomeCents: Int64
        let refundIncomeCents: Int64
        let categorizedIncomeCents: Int64
        let incomeCount: Int
        let expenseCount: Int
        var ordinaryIncomeCents: Int64?
        var incomeExcludingRefundsCents: Int64?
        var netConsumptionCents: Int64?

        var breakdown: LedgerIncomeBreakdown? {
            LedgerIncomeBreakdown(income: incomeCents, expense: expenseCents,
                                  salary: salaryIncomeCents, refund: refundIncomeCents,
                                  ordinary: ordinaryIncomeCents, excludingRefunds: incomeExcludingRefundsCents,
                                  netConsumption: netConsumptionCents)
        }
    }

    struct Previous: Decodable {
        let incomeCents: Int64
        let expenseCents: Int64
        let surplusCents: Int64
        var refundIncomeCents: Int64?
    }

    struct Change: Decodable {
        let deltaCents: Int64
        let rate: Double?

        var description: String {
            guard deltaCents != 0 else { return "持平" }
            let prefix = deltaCents > 0 ? "增加 " : "减少 "
            let amount = LedgerFormat.wrappingMoney(deltaCents).replacingOccurrences(of: "-", with: "")
            guard let rate else { return prefix + amount }
            let percent = abs(rate) < 0.001 ? "不足 0.1%" : abs(rate).formatted(.percent.precision(.fractionLength(1)))
            return prefix + amount + " · " + percent
        }
    }

    struct Changes: Decodable {
        let income: Change
        let expense: Change
        let surplus: Change
    }

    let window: LedgerStatsWindow
    let previousWindow: LedgerStatsWindow
    let accountId: String?
    let summary: Summary
    let previous: Previous
    let changes: Changes
    let expenseCategories: [Category]
    let incomeCategories: [Category]
    let trend: LedgerTrend
    var annual: LedgerAnnualReport?

    func validated(for filter: LedgerStatisticsFilter) throws -> Self {
        guard filter.accountID == accountId, filter.period.matches(window),
              previousWindow.timeZone == window.timeZone, previousWindow.kind == window.kind,
              previousWindow.from < previousWindow.to, previousWindow.to == window.from,
              previousWindow.calculatedAt == window.calculatedAt,
              !trend.items.isEmpty, trend.items.count <= 12,
              Set(trend.items.map(\.month)).count == trend.items.count,
              trend.items.allSatisfy({ point in
                  point.incomeCents >= 0 && point.netExpenseCents >= 0 && point.surplusCents != nil &&
                  point.monthStart >= 0 && point.monthStart < 253_402_300_800_000 &&
                  LedgerFormat.dayKey(point.monthStart) == point.month + "-01"
              }),
              summary.expenseCount >= 0, summary.incomeCount >= 0,
              summary.incomeCents >= 0, summary.expenseCents >= 0,
              summary.categorizedIncomeCents >= 0, summary.salaryIncomeCents >= 0, summary.refundIncomeCents >= 0
        else { throw LedgerDataError.invalidResponse }
        if case .month = filter.period, filter.highlighted(in: trend.items)?.monthStart != window.from {
            throw LedgerDataError.invalidResponse
        }
        if case .year = filter.period {
            let year = LedgerFormat.dayKey(window.from).prefix(4)
            let months = (1...12).map { String(year) + String(format: "-%02d", $0) }
            guard trend.items.map(\.month) == months else { throw LedgerDataError.invalidResponse }
        }
        for items in [incomeCategories, expenseCategories] {
            guard Set(items.map(\.id)).count == items.count, items.allSatisfy({
                !$0.id.isEmpty && $0.amountCents >= 0 && (0...1).contains($0.ratio)
            }) else { throw LedgerDataError.invalidResponse }
        }
        try annual?.validate(self)
        return self
    }

    /// Use the displayed snapshot even when the user has just changed filters.
    func billQuery(categoryID: String, kind: LedgerBillKind) -> LedgerBillQuery {
        LedgerBillQuery(type: kind.rawValue, accountId: accountId, categoryId: categoryID, from: window.from, to: window.to)
    }
}

enum LedgerStatisticsMode: String, CaseIterable {
    case categories = "分类"
    case flow = "流向"
    case calendar = "日历"

    var symbol: String {
        switch self {
        case .categories: return "square.grid.2x2.fill"
        case .flow: return "arrow.triangle.branch"
        case .calendar: return "calendar"
        }
    }
}

/// A visual grouping only. Amounts, counts and drilldowns always come from the report.
struct StatisticsSlice: Identifiable {
    let id: Int
    let category: LedgerStatisticsReport.Category?
    let share: Double
    var title: String { category?.categoryName ?? "其余分类" }

    static func compactAmount(_ cents: Int64) -> String {
        let amount = LedgerFormat.money(cents)
        return cents.isMultiple(of: 100) ? String(amount.dropLast(3)) : amount
    }

    static func make(_ items: [LedgerStatisticsReport.Category]) -> [Self] {
        let positive = items.filter { $0.ratio.isFinite && $0.ratio > 0 }
        let limit = positive.count > 5 ? 4 : positive.count
        var slices = positive.prefix(limit).enumerated().map { index, item in
            Self(id: index, category: item, share: item.ratio)
        }
        if limit < positive.count {
            let rest = positive.dropFirst(limit).reduce(0.0) { $0 + $1.ratio }
            slices.append(Self(id: limit, category: nil, share: rest))
        }
        return slices
    }

    /// Divide each row in proportion to its share, without inflating small categories.
    static func rectangles(_ slices: [Self], size: CGSize) -> [CGRect] {
        let total = slices.reduce(0.0) { $0 + $1.share }
        guard total > 0, size.width > 0, size.height > 0 else { return [] }
        let split = slices.count <= 2 ? slices.count : (slices.count == 3 ? 1 : 2)
        var y: CGFloat = 0
        var result: [CGRect] = []
        for row in [slices.prefix(split), slices.dropFirst(split)] where !row.isEmpty {
            let weight = row.reduce(0.0) { $0 + $1.share }
            let height = size.height * CGFloat(weight / total)
            var x: CGFloat = 0
            for slice in row {
                let width = size.width * CGFloat(slice.share / weight)
                result.append(CGRect(x: x, y: y, width: width, height: height))
                x += width
            }
            y += height
        }
        return result
    }
}

struct StatisticsFlow {
    let income: Int64
    let expense: Int64
    let surplus: Int64

    init(_ summary: LedgerStatisticsReport.Summary) {
        income = summary.incomeCents
        expense = summary.expenseCents
        surplus = summary.surplusCents
    }

    var deficit: Bool { surplus < 0 }
    var rate: Double? { income > 0 ? Double(surplus) / Double(income) : nil }

    // In a deficit the two streams are income and the uncovered amount, joining at expense.
    var firstShare: Double {
        let scale = max(income, expense)
        guard scale > 0 else { return 0 }
        return min(1, max(0, Double(deficit ? income : surplus) / Double(scale)))
    }
}

/// Calendar cells share one signed, ungrouped format. The detail card and VoiceOver
/// always use the original cents, including when the grid uses a larger unit.
enum StatisticsCalendarAmount {
    static let abbreviationThreshold: Int64 = 1_000_000  // 1 万元

    static func label(_ cents: Int64, kind: LedgerBillKind) -> String {
        guard cents > 0 else { return "" }
        let sign = kind == .income ? "+" : "−"
        if cents < abbreviationThreshold {
            let amount = StatisticsSlice.compactAmount(cents).dropFirst()
            return sign + amount.replacingOccurrences(of: ",", with: "")
        }

        // Keep up to four digits and two decimal places. Promote 9999.5 万 to 1 亿.
        var unit = abbreviationThreshold
        var suffix = "万"
        for next in ["亿", "万亿"] {
            guard cents >= 9_999 * unit + unit / 2 else { break }
            unit *= 10_000
            suffix = next
        }
        let scale: Int64
        switch cents / unit {
        case 0..<100: scale = 100
        case 100..<1_000: scale = 10
        default: scale = 1
        }
        let step = unit / scale
        let rounded = cents / step + (cents % step >= step / 2 ? 1 : 0)
        let value = NSDecimalNumber(decimal: Decimal(rounded) / Decimal(scale))
        return sign + value.stringValue + suffix
    }
}

/// One Beijing calendar month, clipped to the report's exact half-open interval.
/// Moving the calendar cursor never changes the report filter.
struct StatisticsMonth {
    struct Day: Identifiable {
        let number: Int
        let id: String
        let from: Int64
        let to: Int64
        var included: Bool { from < to }
    }

    let title: String
    let firstWeekday: Int
    let days: [Day]
    let previous: Int64?
    let next: Int64?
    let from: Int64
    let to: Int64
    let accountID: String?

    init(window: LedgerStatsWindow, accountID: String?, cursor: Int64?) {
        let calendar = LedgerBillDates.calendar
        let instant = min(window.to - 1, max(window.from, cursor ?? window.calculatedAt ?? window.from))
        let date = Date(timeIntervalSince1970: Double(instant) / 1_000)
        let month = LedgerBillDates.month(containing: date)
        let start = Date(timeIntervalSince1970: Double(month.from) / 1_000)
        title = LedgerFormat.monthDisplay(String(LedgerFormat.dayKey(month.from).prefix(7)))
        firstWeekday = (calendar.component(.weekday, from: start) + 5) % 7
        previous = month.from > window.from ? month.from - 1 : nil
        next = month.to < window.to ? month.to : nil
        from = max(month.from, window.from)
        to = min(month.to, window.to)
        self.accountID = accountID
        var cells: [Day] = []
        var current = start
        while current < Date(timeIntervalSince1970: Double(month.to) / 1_000),
              let end = calendar.date(byAdding: .day, value: 1, to: current), end > current {
            let ms = LedgerBillDates.milliseconds(current)
            cells.append(Day(number: calendar.component(.day, from: current), id: LedgerFormat.dayKey(ms),
                             from: max(window.from, ms), to: min(window.to, LedgerBillDates.milliseconds(end))))
            current = end
        }
        days = cells
    }

    var path: String {
        var values = [("from", String(from)), ("to", String(to)), ("timeZone", LedgerBillDates.summaryTimeZone)]
        if let accountID { values.append(("accountId", accountID)) }
        return LedgerURL.path("/ledger-entries/daily-summary", values)
    }

    func query(for day: Day) -> LedgerEntriesQuery {
        let scope = LedgerBillQuery(accountId: accountID, from: day.from, to: day.to)
        return LedgerEntriesQuery(bills: scope, filter: .cashflow)
    }

    func summaries(_ page: LedgerDaySummaryPage) throws -> [String: LedgerDaySummary] {
        // The first day key is midnight even if a rolling window starts at 14:30.
        let start = LedgerBillDates.calendar.startOfDay(for: Date(timeIntervalSince1970: Double(from) / 1_000))
        let result = try page.validate(searching: false, expectedSearchRevision: nil,
                                       scope: (LedgerBillDates.milliseconds(start), to))
        guard result.values.allSatisfy({ $0.count > 0 && ($0.incomeCents > 0 || $0.expenseCents > 0) }) else {
            throw LedgerDataError.invalidResponse
        }
        return result
    }
}

extension LedgerDaySummary {
    /// Compare the full server totals, even when the preview only contains the latest rows.
    func preview(_ page: LedgerEntriesPage, for query: LedgerEntriesQuery) throws -> [LedgerEntry] {
        try page.validate(query: query, offset: 0, limit: 3)
        guard page.total == count, page.summary.incomeCents == incomeCents,
              page.summary.expenseCents == expenseCents else { throw LedgerDataError.changedPage }
        return page.items
    }
}
