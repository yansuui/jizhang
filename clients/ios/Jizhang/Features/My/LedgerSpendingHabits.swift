import Foundation

/// Both periods come from the same snapshot. The checks below only verify the returned figures.
struct LedgerSpendingHabits: Decodable {
    static let path = "/stats/spending-habits"
    static let slotIDs = ["night", "morning", "afternoon", "evening", "unknown"]
    private static let safe: Int64 = 9_007_199_254_740_991

    struct Period: Decodable {
        let days: Int
        let complete: Bool
        let futureCount: Int
        let refundIncomeCents: Int64
        let netConsumptionCents: Int64

        func valid(window: LedgerStatsWindow, total: Sample) -> Bool {
            // A rolling 720-hour interval can touch 31 Beijing dates. Whole months cannot.
            let start = Date(timeIntervalSince1970: Double(window.from) / 1000)
            let extraDay = window.kind == "last30" && LedgerBillDates.calendar.startOfDay(for: start) != start
            guard let clock = window.calculatedAt, days > 0,
                  Int64(days) == (window.to - window.from + 43_200_000) / 86_400_000,
                  total.activeDays <= days + (extraDay ? 1 : 0),
                  complete == (window.to <= clock), (0...safe).contains(refundIncomeCents),
                  total.amountCents - refundIncomeCents == netConsumptionCents,
                  futureCount >= 0, futureCount <= total.count else { return false }
            return !complete || futureCount == 0
        }
    }

    struct Sample: Decodable {
        let count: Int
        let activeDays: Int
        let amountCents: Int64
        let averageCents: Int64?
        let weeklyHundredths: Int64?

        func valid(period: Period) -> Bool {
            guard count >= 0, Int64(count) <= safe, (0...safe).contains(amountCents),
                  activeDays >= 0, activeDays <= count,
                  (activeDays == 0) == (count == 0), count > 0 || amountCents == 0 else { return false }
            let average = count == 0 ? nil : (amountCents + Int64(count) / 2) / Int64(count)
            let days = Int64(period.days)
            let frequency = period.complete ? (Int64(count) * 700 + days / 2) / days : nil
            return averageCents == average && weeklyHundredths == frequency
        }
    }

    struct Change: Decodable {
        let count: Int
        let amountCents: Int64
        let averageCents: Int64
        let weeklyHundredths: Int64

        var hasMovement: Bool { amountCents != 0 || averageCents != 0 || weeklyHundredths != 0 }
    }

    enum Limitation: String, Decodable {
        case empty, sparse, partial, unknownTime
        var message: String {
            switch self {
            case .empty: return "至少一期没有支出记录，暂不判断变化。"
            case .sparse: return "样本不足。两期各需至少 3 笔支出，分布在至少 2 天。"
            case .partial: return "所选区间尚未结束，仅列出已记数据，暂不与完整上期比较。"
            case .unknownTime: return "恰好零点的记录可能只填写了日期，无法判断消费时段。"
            }
        }
    }

    struct Group: Decodable, Identifiable {
        let id: String
        let title: String
        let current: Sample
        let previous: Sample
        let change: Change?
        let limitation: Limitation?

        func sample(_ side: Side) -> Sample { side == .current ? current : previous }

        func valid(in report: LedgerSpendingHabits) -> Bool {
            guard !title.isEmpty, current.valid(period: report.current), previous.valid(period: report.previous)
            else { return false }
            let reason: Limitation?
            if current.count == 0 || previous.count == 0 { reason = .empty }
            else if id == "unknown" { reason = .unknownTime }
            else if !report.current.complete || !report.previous.complete { reason = .partial }
            else if min(current.count, previous.count) < 3 || min(current.activeDays, previous.activeDays) < 2 { reason = .sparse }
            else { reason = nil }
            guard limitation == reason else { return false }
            if reason != nil { return change == nil }
            guard let change, let average = current.averageCents, let oldAverage = previous.averageCents,
                  let frequency = current.weeklyHundredths, let oldFrequency = previous.weeklyHundredths
            else { return false }
            return change.count == current.count - previous.count &&
                change.amountCents == current.amountCents - previous.amountCents &&
                change.averageCents == average - oldAverage && change.weeklyHundredths == frequency - oldFrequency
        }
    }

    enum Side: String, Decodable, CaseIterable {
        case current, previous
        var title: String { self == .current ? "本期" : "上期" }
    }

    let window: LedgerStatsWindow
    let previousWindow: LedgerStatsWindow
    let userId: String
    let accountId: String?
    let revision: String
    let current: Period
    let previous: Period
    let total: Group
    let categories: [Group]
    let slots: [Group]

    var groups: [Group] { [total] + categories + slots }
    var canAnalyze: Bool { groups.contains { $0.change?.hasMovement == true } }
    func range(_ side: Side) -> LedgerStatsWindow { side == .current ? window : previousWindow }

    func validate(for filter: LedgerStatisticsFilter, anchor: Int64?, user: String) throws {
        guard !user.isEmpty, user == userId, accountId == filter.accountID, !revision.isEmpty,
              filter.period.matches(window), anchor == nil || anchor == window.calculatedAt,
              previousWindow.calculatedAt == window.calculatedAt, previousWindow.timeZone == window.timeZone,
              previousWindow.kind == window.kind, previousWindow.to == window.from,
              previousWindow.from < previousWindow.to, previousWindow.from >= -62_135_596_800_000,
              matchesPrior(filter.period), !window.label.isEmpty, !previousWindow.label.isEmpty,
              total.id == "all", slots.map(\.id) == Self.slotIDs,
              Set(categories.map(\.id)).count == categories.count,
              categories.allSatisfy({ $0.id.hasPrefix("category:") && $0.id.count > 9 }),
              (0...Self.safe).contains(total.current.amountCents), (0...Self.safe).contains(total.previous.amountCents),
              current.valid(window: window, total: total.current),
              previous.valid(window: previousWindow, total: total.previous),
              groups.allSatisfy({ $0.valid(in: self) })
        else { throw LedgerDataError.invalidResponse }
        for side in Side.allCases {
            let expected = total.sample(side)
            for list in [categories, slots] {
                var cents = expected.amountCents
                var count = expected.count
                for group in list {
                    let sample = group.sample(side)
                    guard sample.amountCents <= cents, sample.count <= count, sample.activeDays <= expected.activeDays
                    else { throw LedgerDataError.invalidResponse }
                    cents -= sample.amountCents
                    count -= sample.count
                }
                guard cents == 0, count == 0 else { throw LedgerDataError.invalidResponse }
            }
        }
    }

    /// A shared clock fixes the interval but cannot prevent another device editing the ledger.
    func matches(_ source: LedgerStatisticsReport) -> Bool {
        guard source.accountId == accountId, source.window.calculatedAt == window.calculatedAt,
              source.window.from == window.from, source.window.to == window.to,
              source.previousWindow.from == previousWindow.from, source.previousWindow.to == previousWindow.to,
              source.summary.expenseCount == total.current.count,
              source.summary.expenseCents == total.current.amountCents,
              source.previous.expenseCents == total.previous.amountCents,
              source.summary.refundIncomeCents == current.refundIncomeCents,
              source.previous.refundIncomeCents.map({ $0 == previous.refundIncomeCents }) ?? true
        else { return false }
        let active = categories.filter { $0.current.count > 0 }
        let indexed = Dictionary(uniqueKeysWithValues: active.map { ($0.id, $0) })
        return source.expenseCategories.count == active.count && source.expenseCategories.allSatisfy { row in
            guard let group = indexed["category:" + row.categoryId] else { return false }
            return group.title == row.categoryName && group.current.amountCents == row.amountCents
        }
    }

    private func matchesPrior(_ period: LedgerStatisticsPeriod) -> Bool {
        let date = Date(timeIntervalSince1970: Double(window.from) / 1000)
        let calendar = LedgerBillDates.calendar
        let prior: Date?
        switch period {
        case .last30: return previousWindow.from == window.from - 2_592_000_000
        case .month: prior = calendar.date(byAdding: .month, value: -1, to: date)
        case .year: prior = calendar.date(byAdding: .year, value: -1, to: date)
        case .custom:
            let days = Int((window.to - window.from) / 86_400_000)
            prior = calendar.date(byAdding: .day, value: -days, to: date)
        }
        return prior.map(LedgerBillDates.milliseconds) == previousWindow.from
    }

    func confirmation(_ filter: LedgerStatisticsFilter) throws -> JSONValue {
        guard let at = window.calculatedAt, canAnalyze, filter.accountID == accountId, filter.period.matches(window)
        else { throw LedgerDataError.invalidResponse }
        var fields = Dictionary(uniqueKeysWithValues: filter.fields.map { ($0.0, JSONValue.string($0.1)) })
        fields["at"] = .integer(at)
        fields["expectedUserId"] = .string(userId)
        fields["revision"] = .string(revision)
        return .object(fields)
    }
}

struct LedgerHabitReview: Decodable {
    struct Pick: Decodable, Identifiable {
        enum Focus: String, Decodable { case amount, frequency, average, combined }
        enum Review: String, Decodable { case dates, large, `repeat` }
        let groupId: String
        let focus: Focus
        let review: Review
        var id: String { groupId }

        func supports(_ change: LedgerSpendingHabits.Change) -> Bool {
            switch focus {
            case .amount: return change.amountCents != 0
            case .frequency: return change.weeklyHundredths != 0
            case .average: return change.averageCents != 0
            case .combined: return change.weeklyHundredths != 0 && change.averageCents != 0
            }
        }
    }

    let userId: String
    let revision: String
    let picks: [Pick]

    func validate(_ report: LedgerSpendingHabits) throws {
        guard userId == report.userId, revision == report.revision, (1...3).contains(picks.count),
              Set(picks.map(\.id)).count == picks.count, picks.allSatisfy({ pick in
                  guard let change = report.groups.first(where: { $0.id == pick.id })?.change else { return false }
                  return pick.supports(change)
              }) else { throw LedgerDataError.invalidResponse }
    }
}

extension LedgerSpendingHabits.Sample {
    static func weekly(_ hundredths: Int64) -> String {
        String(hundredths / 100) + "." + String(format: "%02d", Int(hundredths % 100))
    }

    var detail: String {
        var parts = ["\(count) 笔", "\(activeDays) 天有支出"]
        if let weeklyHundredths { parts.append("每周 \(Self.weekly(weeklyHundredths)) 笔") }
        if let averageCents { parts.append("笔均 " + LedgerFormat.wrappingMoney(averageCents)) }
        return parts.joined(separator: " · ")
    }
}

extension LedgerSpendingHabits.Change {
    func description(_ focus: LedgerHabitReview.Pick.Focus) -> String {
        func money(_ title: String, _ cents: Int64) -> String {
            guard cents != 0 else { return title + "持平" }
            return title + (cents > 0 ? "多 " : "少 ") + LedgerFormat.wrappingMoney(abs(cents))
        }
        let frequency = weeklyHundredths == 0 ? "每周笔数持平" :
            "每周" + (weeklyHundredths > 0 ? "多 " : "少 ") + LedgerSpendingHabits.Sample.weekly(abs(weeklyHundredths)) + " 笔"
        switch focus {
        case .frequency: return frequency
        case .average: return money("笔均", averageCents)
        case .amount: return money("支出", amountCents)
        case .combined: return frequency + "，" + money("笔均", averageCents)
        }
    }
}

extension LedgerHabitReview.Pick.Review {
    var question: String {
        switch self {
        case .dates: return "对照两期日期，变化集中在哪几天？"
        case .large: return "对照两期金额，是否有单笔大额开销影响了笔均？"
        case .repeat: return "查看相近日期的同额支出，是否有重复扣款或记账？"
        }
    }
}
