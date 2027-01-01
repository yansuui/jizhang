import Foundation

struct LedgerSpendingHealth: Decodable {
    struct Budget: Decodable {
        let limitCents: Int64
        let remainingCents: Int64
        let usageBps: Int64?
    }

    struct Liabilities: Decodable {
        let openingCents: Int64
        let closingCents: Int64
        let at: Int64
        let changeCents: Int64
    }

    struct Point: Decodable, Identifiable {
        let month: String
        let from: Int64
        let to: Int64
        let closed: Bool
        let activeDays: Int
        let incomeCents: Int64
        let expenseCents: Int64
        let refundIncomeCents: Int64
        let surplusCents: Int64
        let surplusBps: Int64?
        let surplusChangeBps: Int64?
        let budget: Budget?
        let budgetChangeBps: Int64?
        let liabilities: Liabilities?

        var id: String { month }
        var bills: LedgerBillQuery { LedgerBillQuery(from: from, to: to) }
        var history: LedgerNetAssetHistoryFilter { .init(months: 1, endMonth: month) }

        var surplusLabel: String {
            if let surplusBps { return LedgerFormat.ratio(bps: surplusBps) }
            if !closed { return "本月未结束" }
            if activeDays == 0 { return "暂无收支" }
            if incomeCents == 0 { return "无收入" }
            if incomeCents == refundIncomeCents { return "收入仅含退款" }
            return activeDays < 2 ? "仅记了 1 天" : "比例超出范围"
        }

        var budgetLabel: String {
            guard let budget else { return "未设预算" }
            if let usage = budget.usageBps { return LedgerFormat.ratio(bps: usage) }
            if budget.limitCents == 0 { return "零元预算" }
            return activeDays == 0 ? "暂无收支" : "比例超出范围"
        }

        func validate(clock: Int64, previous: Point?) throws {
            let window = LedgerStatsWindow(kind: "month", from: from, to: to, timeZone: "Asia/Shanghai",
                                           label: month, calculatedAt: clock)
            let valid = Int64(0)...9_007_199_254_740_991
            guard LedgerStatisticsPeriod.month(month).matches(window), from <= clock, closed == (clock >= to),
                  (0...Int((to - from) / 86_400_000)).contains(activeDays),
                  valid.contains(incomeCents), valid.contains(expenseCents),
                  (0...incomeCents).contains(refundIncomeCents),
                  (activeDays == 0) == (incomeCents == 0 && expenseCents == 0),
                  surplusCents == incomeCents - expenseCents else { throw APIError.invalidResponse }
            let eligible = closed && activeDays >= 2
            let rate = eligible && incomeCents > refundIncomeCents ? Self.rate(surplusCents, incomeCents) : nil
            guard surplusBps == rate else { throw APIError.invalidResponse }
            if let budget {
                guard valid.contains(budget.limitCents), budget.remainingCents == budget.limitCents - expenseCents,
                      budget.usageBps == (activeDays > 0 ? Self.rate(expenseCents, budget.limitCents) : nil)
                else { throw APIError.invalidResponse }
            }
            let comparable = eligible && (previous?.activeDays ?? 0) >= 2
            func difference(_ current: Int64?, _ prior: Int64?) -> Int64? {
                guard comparable, let current, let prior,
                      LedgerNetAssetHistory.Totals.safe(current - prior) else { return nil }
                return current - prior
            }
            guard surplusChangeBps == difference(surplusBps, previous?.surplusBps),
                  budgetChangeBps == difference(budget?.usageBps, previous?.budget?.usageBps)
            else { throw APIError.invalidResponse }
            if let debt = liabilities {
                guard valid.contains(debt.openingCents), valid.contains(debt.closingCents),
                      debt.at == min(to - 1, clock), debt.changeCents == debt.closingCents - debt.openingCents,
                      previous == nil || previous?.liabilities?.closingCents == debt.openingCents
                else { throw APIError.invalidResponse }
            }
        }

        // Validate the server's integer ratio without overflowing when a large amount is scaled.
        private static func rate(_ amount: Int64, _ base: Int64) -> Int64? {
            let scaled = amount.magnitude.multipliedFullWidth(by: 10_000)
            guard base > 0, scaled.high < base.magnitude else { return nil }
            let quotient = base.magnitude.dividingFullWidth(scaled).quotient
            guard quotient <= 9_007_199_254_740_991 else { return nil }
            return amount < 0 ? -Int64(quotient) : Int64(quotient)
        }
    }

    let month: String
    let userId: String
    let timeZone: String
    let calculatedAt: Int64
    let basis: String
    let liabilitiesComplete: Bool
    let points: [Point]

    func validate(month key: String, user: String) throws {
        let expected = (-5...0).compactMap { LedgerNetAssetHistoryFilter.shifted(key, by: $0) }
        guard !user.isEmpty, userId == user, key == month, LedgerBillDates.validDay(key + "-01"),
              timeZone == "Asia/Shanghai", basis == "current-ledger-current-scope",
              !expected.isEmpty, points.map(\.month) == expected else { throw APIError.invalidResponse }
        var previous: Point?
        for point in points {
            // The current history service can only report complete history for an empty scope.
            guard (point.liabilities == nil) == liabilitiesComplete else { throw APIError.invalidResponse }
            try point.validate(clock: calculatedAt, previous: previous)
            previous = point
        }
    }
}
