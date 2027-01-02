import Foundation

struct LedgerMonthlyReport: Decodable {
    enum Phase: String, Decodable { case open, closed, future }

    struct FixedExpenses: Decodable {
        let pendingCount: Int
        let missingCount: Int
        let postedCount: Int
    }

    struct PendingScope {
        let userId: String
        let month: String
        let accountId: String?
        let window: LedgerStatsWindow
        let count: Int

        func contains(plannedDate: Int64, account: String) -> Bool {
            (accountId == nil || accountId == account) && (window.from..<window.to).contains(plannedDate)
        }

        func pending(in book: FixedExpenseBook) -> [FixedExpenseOccurrence] {
            guard book.userId == userId else { return [] }
            return book.occurrences.filter {
                $0.status == .pending && contains(plannedDate: $0.plannedDate, account: $0.accountId)
            }
        }
    }

    struct Peak: Decodable {
        let day: String
        let expenseCents: Int64
    }

    struct Budget: Decodable {
        let revision: Int64
        let limitCents: Int64
        let usedCents: Int64
        let remainingCents: Int64
        let categories: [MonthlyBudgetSnapshot.Category]

        static func deviation(_ cents: Int64) -> String {
            if cents == 0 { return "刚好用完" }
            return (cents < 0 ? "超出 " : "剩余 ") + LedgerFormat.wrappingMoney(abs(cents))
        }
    }

    struct CategoryChange: Identifiable, Decodable {
        let categoryId: String
        let categoryName: String
        let previousCents: Int64
        let amountCents: Int64
        let deltaCents: Int64
        var id: String { categoryId }
        var title: String { categoryName + " · " + LedgerMonthlyReport.difference(deltaCents) }
    }

    let userId: String
    let revision: String
    let month: String
    let accountId: String?
    let comparable: Bool
    let phase: Phase
    let window: LedgerStatsWindow
    let previousWindow: LedgerStatsWindow
    let summary: LedgerStatisticsReport.Summary
    let previous: LedgerStatisticsReport.Previous
    let changes: LedgerStatisticsReport.Changes
    let activeDays: Int
    let peakDay: Peak?
    let budget: Budget?
    let fixedExpenses: FixedExpenses?
    let categoryChanges: [CategoryChange]

    var canReview: Bool { activeDays > 0 && phase != .future }

    func ledgerQuery(_ filter: LedgerEntriesQuery.Filter) -> LedgerEntriesQuery {
        LedgerEntriesQuery(window: window, account: accountId, filter: filter)
    }

    var pendingScope: PendingScope? {
        guard let fixedExpenses, fixedExpenses.pendingCount > 0 else { return nil }
        return PendingScope(userId: userId, month: month, accountId: accountId, window: window,
                            count: fixedExpenses.pendingCount)
    }

    func expenseQuery(categoryId: String, previous: Bool = false) -> LedgerBillQuery {
        let range = previous ? previousWindow : window
        return LedgerBillQuery(type: LedgerBillKind.expense.rawValue, accountId: accountId,
                               categoryId: categoryId, from: range.from, to: range.to)
    }

    var peakQuery: LedgerEntriesQuery? {
        guard let day = peakDay?.day, let number = Int(day.suffix(2)), (1...31).contains(number) else { return nil }
        let start = window.from + Int64(number - 1) * 86_400_000
        guard start < window.to, LedgerFormat.dayKey(start) == day else { return nil }
        return LedgerEntriesQuery(bills: LedgerBillQuery(accountId: accountId, from: start, to: start + 86_400_000),
                                  filter: .expense)
    }

    // Check server amounts before displaying them. No client estimates or partial bill pages.
    func validate(month key: String, account: String?, user: String) throws {
        let valid = 0...Int64(9_007_199_254_740_991)
        guard userId == user, !user.isEmpty, !revision.isEmpty, month == key, accountId == account,
              LedgerBillDates.validDay(month + "-01"), LedgerStatisticsPeriod.month(key).matches(window),
              let clock = window.calculatedAt,
              phase == (clock < window.from ? .future : clock >= window.to ? .closed : .open),
              previousWindow.calculatedAt == clock, previousWindow.to == window.from,
              LedgerStatisticsPeriod.month(MonthlyBudgetSnapshot.shifted(key, by: -1)).matches(previousWindow),
              [summary.incomeCents, summary.expenseCents, previous.incomeCents, previous.expenseCents].allSatisfy(valid.contains),
              summary.breakdown != nil,
              (summary.incomeCents - summary.salaryIncomeCents...summary.incomeCents).contains(summary.categorizedIncomeCents),
              summary.surplusCents == summary.incomeCents - summary.expenseCents,
              previous.surplusCents == previous.incomeCents - previous.expenseCents,
              changes.income.deltaCents == summary.incomeCents - previous.incomeCents,
              changes.expense.deltaCents == summary.expenseCents - previous.expenseCents,
              changes.surplus.deltaCents == summary.surplusCents - previous.surplusCents,
              valid.contains(abs(changes.surplus.deltaCents)),
              (0...Int((window.to - window.from) / 86_400_000)).contains(activeDays),
              (activeDays == 0) == (summary.incomeCents == 0 && summary.expenseCents == 0),
              (peakDay == nil) == (summary.expenseCents == 0),
              comparable == (phase == .closed && activeDays > 0 && (previous.incomeCents > 0 || previous.expenseCents > 0)),
              categoryChanges.count <= 3, comparable || categoryChanges.isEmpty,
              Set(categoryChanges.map(\.id)).count == categoryChanges.count else { throw APIError.invalidResponse }
        if let fixedExpenses {
            guard fixedExpenses.pendingCount >= 0, fixedExpenses.missingCount >= 0,
                  fixedExpenses.postedCount >= 0, fixedExpenses.postedCount <= summary.expenseCount else {
                throw APIError.invalidResponse
            }
        }
        if let peakDay {
            guard peakDay.day.hasPrefix(month + "-"), LedgerBillDates.validDay(peakDay.day),
                  peakDay.expenseCents > 0, peakDay.expenseCents <= summary.expenseCents else { throw APIError.invalidResponse }
        }
        if let budget {
            guard account == nil, budget.revision > 0, valid.contains(budget.limitCents),
                  budget.usedCents == summary.expenseCents,
                  budget.remainingCents == budget.limitCents - budget.usedCents,
                  budget.categories.count <= 200,
                  Set(budget.categories.map(\.id)).count == budget.categories.count,
                  budget.categories.allSatisfy({
                      !$0.id.isEmpty && (0...budget.limitCents).contains($0.limitCents) &&
                      (0...budget.usedCents).contains($0.usedCents) && $0.remainingCents == $0.limitCents - $0.usedCents
                  }) else { throw APIError.invalidResponse }
        }
        var largest = valid.upperBound
        for item in categoryChanges {
            guard !item.id.isEmpty, (0...summary.expenseCents).contains(item.amountCents),
                  (0...previous.expenseCents).contains(item.previousCents),
                  item.deltaCents == item.amountCents - item.previousCents, item.deltaCents != 0,
                  abs(item.deltaCents) <= largest else { throw APIError.invalidResponse }
            largest = abs(item.deltaCents)
        }
    }

    static func difference(_ delta: Int64) -> String {
        if delta == 0 { return "持平" }
        return (delta > 0 ? "增加 " : "减少 ") + LedgerFormat.wrappingMoney(abs(delta))
    }

    /// Only local descriptions of verified figures are displayed, even for AI-selected highlights.
    var highlights: [String: String] {
        func text(_ label: String, _ amount: Int64, _ delta: Int64) -> String {
            label + " " + LedgerFormat.wrappingMoney(amount) + (comparable ? "，比上月" + Self.difference(delta) : "")
        }
        var options = [
            "income": text("收入", summary.incomeCents, changes.income.deltaCents),
            "expense": text("支出", summary.expenseCents, changes.expense.deltaCents),
            "surplus": text("结余", summary.surplusCents, changes.surplus.deltaCents)
        ]
        if summary.refundIncomeCents > 0 {
            options["refund"] = "到账退款 " + LedgerFormat.wrappingMoney(summary.refundIncomeCents) + "，已计入收入"
        }
        if let budget { options["budget"] = "月预算" + Budget.deviation(budget.remainingCents) }
        if let peakDay { options["peak"] = peakDay.day + " 支出最高，合计 " + LedgerFormat.wrappingMoney(peakDay.expenseCents) }
        if comparable {
            for (index, change) in categoryChanges.enumerated() {
                options["category\(index)"] = text(change.categoryName + "支出", change.amountCents, change.deltaCents)
            }
        }
        return options
    }

    var confirmation: JSONValue {
        var fields: [String: JSONValue] = ["expectedUserId": .string(userId), "month": .string(month), "revision": .string(revision)]
        if let accountId { fields["accountId"] = .string(accountId) }
        return .object(fields)
    }
}

struct LedgerMonthlyReview: Decodable {
    let userId: String
    let revision: String
    let picks: [String]

    func descriptions(for report: LedgerMonthlyReport) throws -> [String] {
        guard report.canReview, userId == report.userId, revision == report.revision,
              (1...3).contains(picks.count), Set(picks).count == picks.count else { throw APIError.invalidResponse }
        let options = report.highlights
        return try picks.map {
            guard let text = options[$0] else { throw APIError.invalidResponse }
            return text
        }
    }
}
