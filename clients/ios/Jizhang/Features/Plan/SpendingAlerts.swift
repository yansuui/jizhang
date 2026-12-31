import Foundation

private let alertMaximum: Int64 = 9_007_199_254_740_991

struct SpendingAlertSettings: Decodable, Equatable {
    var enabled: Bool
    let largeCents, duplicateMinutes, spikePercent, budgetPercent: Int64?

    var active: Bool {
        enabled && [largeCents, duplicateMinutes, spikePercent, budgetPercent].contains { $0 != nil }
    }

    var valid: Bool {
        (1...alertMaximum).contains(largeCents ?? 1) && (1...60).contains(duplicateMinutes ?? 1) &&
        (101...1000).contains(spikePercent ?? 101) && (1...100).contains(budgetPercent ?? 1)
    }

    var json: JSONValue {
        .object(["enabled": .bool(enabled), "largeCents": largeCents.map(JSONValue.integer) ?? .null,
                 "duplicateMinutes": duplicateMinutes.map(JSONValue.integer) ?? .null,
                 "spikePercent": spikePercent.map(JSONValue.integer) ?? .null,
                 "budgetPercent": budgetPercent.map(JSONValue.integer) ?? .null])
    }
}

extension SpendingAlertSettings {
    // A missing threshold must not turn into an explicit opt-out when this form is saved.
    private enum CodingKeys: CodingKey { case enabled, largeCents, duplicateMinutes, spikePercent, budgetPercent }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        largeCents = try values.decode(Int64?.self, forKey: .largeCents)
        duplicateMinutes = try values.decode(Int64?.self, forKey: .duplicateMinutes)
        spikePercent = try values.decode(Int64?.self, forKey: .spikePercent)
        budgetPercent = try values.decode(Int64?.self, forKey: .budgetPercent)
    }
}

struct SpendingAlertDraft {
    private let original: SpendingAlertSettings
    var enabled, largeOn, duplicateOn, spikeOn, budgetOn: Bool
    var large, duplicate, spike, budget: String

    init(_ settings: SpendingAlertSettings) {
        original = settings
        enabled = settings.enabled
        largeOn = settings.largeCents != nil
        duplicateOn = settings.duplicateMinutes != nil
        spikeOn = settings.spikePercent != nil
        budgetOn = settings.budgetPercent != nil
        let amount = settings.largeCents ?? 100_000
        large = "\(amount / 100)." + String(format: "%02lld", amount % 100)
        duplicate = String(settings.duplicateMinutes ?? 5)
        spike = String(settings.spikePercent ?? 200)
        budget = String(settings.budgetPercent ?? 80)
    }

    private struct InvalidThreshold: LocalizedError {
        let field: String
        let range: ClosedRange<Int64>
        var errorDescription: String? { "\(field)需填写 \(range.lowerBound) 至 \(range.upperBound) 的整数。" }
    }

    func validated() throws -> SpendingAlertSettings {
        if !enabled {
            var saved = original
            saved.enabled = false
            return saved
        }
        func integer(_ text: String, _ range: ClosedRange<Int64>, _ field: String) throws -> Int64 {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int64(trimmed), range.contains(value)
            else { throw InvalidThreshold(field: field, range: range) }
            return value
        }
        return try SpendingAlertSettings(
            enabled: true, largeCents: largeOn ? LedgerTransactionDraft.cents(large) : nil,
            duplicateMinutes: duplicateOn ? integer(duplicate, 1...60, "重复间隔") : nil,
            spikePercent: spikeOn ? integer(spike, 101...1000, "分类突增比例") : nil,
            budgetPercent: budgetOn ? integer(budget, 1...100, "预算使用比例") : nil
        )
    }
}

struct SpendingAlert: Decodable, Identifiable {
    enum Kind: String, Decodable { case large, duplicate, spike, budget }

    struct Original: Decodable, Identifiable {
        let id, accountName, categoryName: String
        let date, amountCents: Int64
    }

    let id: String
    let kind: Kind
    let categoryId, categoryName: String?
    let amountCents: Int64
    let baselineCents: Int64?
    let transactions: [Original]

    /// The small sample only links to source bills. Amounts always come from the report.
    func valid(month: String, settings: SpendingAlertSettings) -> Bool {
        guard !id.isEmpty, (1...alertMaximum).contains(amountCents),
              (0...alertMaximum).contains(baselineCents ?? 0),
              (categoryId == nil) == (categoryName == nil), categoryId?.isEmpty != true, categoryName?.isEmpty != true,
              categoryId != nil || kind == .budget, (1...3).contains(transactions.count),
              Set(transactions.map(\.id)).count == transactions.count,
              transactions.allSatisfy({ !$0.id.isEmpty && !$0.categoryName.isEmpty && !$0.accountName.isEmpty &&
                  (categoryName == nil || $0.categoryName == categoryName) &&
                  (1...amountCents).contains($0.amountCents) && (0..<253_402_272_000_000).contains($0.date) }),
              let latest = transactions.map(\.date).max(), LedgerFormat.dayKey(latest).prefix(7) == month
        else { return false }

        if kind == .duplicate {
            guard let minutes = settings.duplicateMinutes, baselineCents == nil, transactions.count == 2,
                  let earliest = transactions.map(\.date).min() else { return false }
            // Only the later purchase must belong to the selected Beijing month.
            return latest - earliest <= minutes * 60_000 && transactions[0].accountName == transactions[1].accountName &&
                transactions.allSatisfy { $0.amountCents == amountCents }
        }
        guard let baselineCents, transactions.allSatisfy({ LedgerFormat.dayKey($0.date).prefix(7) == month }),
              transactions.reduce(Int64(0), { $0 + $1.amountCents }) <= amountCents else { return false }
        switch kind {
        case .large:
            return baselineCents == settings.largeCents && amountCents >= baselineCents &&
                transactions.count == 1 && transactions[0].amountCents == amountCents
        case .spike:
            guard let percent = settings.spikePercent, baselineCents > 0, transactions.count == 3 else { return false }
            // The displayed three-month mean is rounded down to cents by the server.
            return amountCents * 100 >= baselineCents * percent
        case .budget:
            guard let percent = settings.budgetPercent else { return false }
            return amountCents * 100 >= baselineCents * percent
        case .duplicate: return false
        }
    }
}

struct SpendingAlertsPage: Decodable {
    static let path = "/spending-alerts"
    static let title = "消费异常提醒"
    let userId, month, snapshot: String
    let revision: Int64
    let settings: SpendingAlertSettings
    let total, offset, limit: Int
    let items: [SpendingAlert]

    func valid(month expected: String? = nil, user: String? = nil, offset start: Int = 0) -> Bool {
        guard !userId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, user == nil || userId == user, !snapshot.isEmpty,
              month.utf8.count == 7, month >= "2000-01", month <= "9999-12",
              month.range(of: #"^[0-9]{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil,
              expected == nil || month == expected,
              (0...alertMaximum).contains(revision), settings.valid, settings.active || total == 0,
              offset == start, start >= 0, limit == 50, total >= 0, total <= Int(alertMaximum),
              items.count == min(limit, max(0, total - offset)), Set(items.map(\.id)).count == items.count
        else { return false }
        return items.allSatisfy { $0.valid(month: month, settings: settings) }
    }
}

struct SpendingAlertsList {
    let first: SpendingAlertsPage
    private(set) var items: [SpendingAlert]
    var hasMore: Bool { items.count < first.total }

    init(_ page: SpendingAlertsPage) { first = page; items = page.items }

    mutating func append(_ page: SpendingAlertsPage) -> Bool {
        guard hasMore, page.valid(month: first.month, user: first.userId, offset: items.count),
              page.snapshot == first.snapshot, page.revision == first.revision,
              page.settings == first.settings, page.total == first.total,
              Set(items.map(\.id)).isDisjoint(with: page.items.map(\.id)) else { return false }
        items += page.items
        return true
    }
}

struct SpendingAlertWrite {
    enum Action { case settings(SpendingAlertSettings), ignore(String) }
    private let page: SpendingAlertsPage
    private let action: Action

    init(_ page: SpendingAlertsPage, _ action: Action) { self.page = page; self.action = action }

    var path: String {
        switch action {
        case .settings: return SpendingAlertsPage.path + "/settings"
        case .ignore: return SpendingAlertsPage.path + "/ignore"
        }
    }

    var body: JSONValue {
        var fields: [String: JSONValue] = ["expectedUserId": .string(page.userId), "month": .string(page.month),
                                           "expectedRevision": .integer(page.revision)]
        switch action {
        case .settings(let settings): fields["settings"] = settings.json
        case .ignore(let id): fields["alertId"] = .string(id)
        }
        return .object(fields)
    }

    func applies(to list: SpendingAlertsList) -> Bool {
        guard page.userId == list.first.userId, page.month == list.first.month,
              page.revision == list.first.revision, page.snapshot == list.first.snapshot else { return false }
        switch action {
        case .settings(let settings): return settings.valid
        case .ignore(let id): return list.items.contains { $0.id == id }
        }
    }

    func accepts(_ updated: SpendingAlertsPage) -> Bool {
        guard updated.valid(month: page.month, user: page.userId), updated.revision == page.revision + 1
        else { return false }
        switch action {
        case .settings(let settings): return updated.settings == settings
        case .ignore(let id): return updated.settings == page.settings && !updated.items.contains { $0.id == id }
        }
    }
}
