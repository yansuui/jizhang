import Foundation

/// Extra facts returned only for calendar years. Legacy summaries stay readable without them.
struct LedgerAnnualReport: Decodable {
    struct Assets: Decodable {
        let opening: LedgerNetAssetHistory.Totals
        let closing: LedgerNetAssetHistory.Totals
        let changeCents: Int64
        let complete: Bool
    }

    let recordedMonths: Int
    let previousRecordedMonths: Int
    let futureEntryCount: Int
    let comparable: Bool
    let surplusRate: Double?
    let netAssets: Assets?

    /// Check the annual contract before presenting any numbers. These checks never replace
    /// missing server amounts or reconstruct annual totals from paginated detail rows.
    func validate(_ report: LedgerStatisticsReport) throws {
        let window = report.window
        let summary = report.summary
        let previous = report.previous
        let start = Date(timeIntervalSince1970: Double(window.from) / 1000)
        guard let now = window.calculatedAt, window.kind == "year",
              let prior = LedgerBillDates.calendar.date(byAdding: .year, value: -1, to: start),
              report.previousWindow.from == LedgerBillDates.milliseconds(prior),
              report.trend.truncated == false, (0...12).contains(previousRecordedMonths),
              futureEntryCount >= 0, now < window.to || futureEntryCount == 0,
              validTotals(summary.incomeCents, summary.expenseCents, summary.surplusCents),
              validTotals(previous.incomeCents, previous.expenseCents, previous.surplusCents),
              summary.breakdown != nil, summary.categorizedIncomeCents <= summary.incomeCents,
              summary.categorizedIncomeCents >= summary.incomeCents - summary.salaryIncomeCents,
              validCategories(report.expenseCategories, total: summary.expenseCents),
              validCategories(report.incomeCategories, total: summary.categorizedIncomeCents)
        else { throw LedgerDataError.invalidResponse }

        var income: Int64 = 0, expense: Int64 = 0, refunds: Int64 = 0, salary: Int64 = 0
        var active = 0
        var next = window.from
        for point in report.trend.items {
            guard point.monthStart == next, let amounts = point.breakdown,
                  validTotals(point.incomeCents, point.netExpenseCents, point.surplusCents)
            else { throw LedgerDataError.invalidResponse }
            next = LedgerBillDates.month(containing: Date(timeIntervalSince1970: Double(next) / 1000)).to
            if point.incomeCents > 0 || point.netExpenseCents > 0 { active += 1 }
            // At most 12 safe integer amounts fit in Int64, even for malformed responses.
            income += point.incomeCents
            expense += point.netExpenseCents
            salary += amounts.salaryIncomeCents
            refunds += amounts.refundIncomeCents
        }
        let covered = now >= window.to && active == 12
        let expectedRate = covered && income > 0 ? Double(summary.surplusCents) / Double(income) : nil
        guard next == window.to, active == recordedMonths,
              income == summary.incomeCents, expense == summary.expenseCents,
              salary == summary.salaryIncomeCents, refunds == summary.refundIncomeCents,
              comparable == (covered && previousRecordedMonths == 12),
              matches(surplusRate, expectedRate),
              validChange(report.changes.income, summary.incomeCents, previous.incomeCents),
              validChange(report.changes.expense, summary.expenseCents, previous.expenseCents),
              validChange(report.changes.surplus, summary.surplusCents, previous.surplusCents)
        else { throw LedgerDataError.invalidResponse }
        if let assets = netAssets {
            guard now >= window.from, assets.opening.valid, assets.closing.valid,
                  assets.opening.at == window.from - 1, assets.closing.at == min(now, window.to - 1),
                  LedgerNetAssetHistory.Totals.safe(assets.changeCents),
                  assets.changeCents == assets.closing.netCents - assets.opening.netCents
            else { throw LedgerDataError.invalidResponse }
        }
    }

    private func validTotals(_ income: Int64, _ expense: Int64, _ surplus: Int64?) -> Bool {
        income >= 0 && expense >= 0 && LedgerNetAssetHistory.Totals.safe(income) &&
            LedgerNetAssetHistory.Totals.safe(expense) && surplus == income - expense
    }

    private func validCategories(_ items: [LedgerStatisticsReport.Category], total: Int64) -> Bool {
        var remaining = total
        for item in items {
            guard item.amountCents >= 0, item.amountCents <= remaining,
                  matches(item.ratio, total == 0 ? 0 : Double(item.amountCents) / Double(total)) else { return false }
            remaining -= item.amountCents
        }
        return remaining == 0
    }

    private func validChange(_ change: LedgerStatisticsReport.Change, _ current: Int64, _ previous: Int64) -> Bool {
        let delta = current - previous
        return LedgerNetAssetHistory.Totals.safe(delta) && change.deltaCents == delta &&
            matches(change.rate, previous > 0 ? Double(delta) / Double(previous) : nil)
    }

    private func matches(_ actual: Double?, _ expected: Double?) -> Bool {
        guard let actual, let expected else { return actual == nil && expected == nil }
        return actual.isFinite && abs(actual - expected) <= max(1, abs(expected)) * 1e-12
    }
}

extension LedgerStatisticsReport {
    var displaySurplusRate: Double? {
        window.kind == "year" ? annual?.surplusRate : StatisticsFlow(summary).rate
    }

    func annualLedgerQuery(_ kind: LedgerEntriesQuery.Filter, previous: Bool = false) -> LedgerEntriesQuery {
        let range = previous ? previousWindow : window
        return LedgerEntriesQuery(bills: LedgerBillQuery(accountId: accountId, from: range.from, to: range.to), filter: kind)
    }

    var annualHistoryFilter: LedgerNetAssetHistoryFilter? {
        guard let closing = annual?.netAssets?.closing else { return nil }
        let end = LedgerNetAssetHistoryFilter.month(at: closing.at)
        guard let months = Int(end.suffix(2)), (1...12).contains(months) else { return nil }
        return LedgerNetAssetHistoryFilter(months: months, endMonth: end, accountID: accountId)
    }
}
