import Foundation

struct MonthlyBudgetSnapshot: Decodable {
    struct Category: Decodable, Identifiable {
        let categoryId: String
        let name: String
        let limitCents: Int64
        let usedCents: Int64
        let remainingCents: Int64
        var id: String { categoryId }
    }
    struct Alert: Decodable, Identifiable {
        let id: String
        let title: String
        let threshold: Int
    }
    let month: String
    let revision: Int64
    let configured: Bool
    let totalCents: Int64
    let payDay: Int?
    let daysUntilPayDay: Int?
    let daysRemaining: Int
    let usedCents: Int64
    let remainingCents: Int64
    let usageBps: Int64?
    let dailyAvailableCents: Int64
    let projectedCents: Int64
    let refundIncomeCents: Int64
    let categories: [Category]
    let alerts: [Alert]
    let basis: String

    static func month(at date: Date = Date(), offset: Int = 0) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let target = calendar.date(byAdding: .month, value: offset, to: date) ?? date
        let parts = calendar.dateComponents([.year, .month], from: target)
        return String(format: "%04d-%02d", parts.year ?? 2026, parts.month ?? 1)
    }

    static func shifted(_ month: String, by offset: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 1)) else { return month }
        return Self.month(at: date, offset: offset)
    }
}

struct MonthlyBudgetReminders {
    let scope: String?
    var defaults: UserDefaults = .standard
    private var key: String? { scope.map { "jizhang.budget.reminders." + $0 } }
    func dismissed() -> Set<String> { Set(key.flatMap { defaults.stringArray(forKey: $0) } ?? []) }
    func dismiss(_ id: String) {
        guard let key else { return }
        var values = defaults.stringArray(forKey: key) ?? []
        values.removeAll { $0 == id }; values.append(id)
        defaults.set(Array(values.suffix(200)), forKey: key)
    }
}
