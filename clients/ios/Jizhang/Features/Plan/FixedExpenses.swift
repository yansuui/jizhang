import Foundation

private let fixedLimit: Int64 = 9_007_199_254_740_991
private let fixedDay: Int64 = 86_400_000

struct FixedExpenseRule: Decodable, Identifiable {
    let id, name, accountName: String
    let type: LedgerBillKind
    let frequency: LedgerRecurringRule.Frequency
    let amountCents, estimatedCents, nextDueDate, updatedAt: Int64
    let nextDate: Int64?
    let enabled, disabled, reminder, hasOlderDue: Bool
    let reminderDays: Int?
    let dueCount: Int

    var canSkip: Bool { enabled && !disabled && nextDate == nextDueDate }
    var schedule: String {
        if disabled { return "账户已停用" }
        guard enabled, let nextDate else { return "已暂停" }
        return "预计扣款 " + LedgerFormat.date(nextDate)
    }

    func valid(today: Int64) -> Bool {
        guard !id.isEmpty, !name.isEmpty, !accountName.isEmpty, type == .expense,
              (1...fixedLimit).contains(amountCents), (0...fixedLimit).contains(estimatedCents),
              (0...12).contains(dueCount), updatedAt >= 0,
              reminderDays.map({ (0...30).contains($0) }) ?? true else { return false }
        guard enabled && !disabled else { return nextDate == nil && !reminder && dueCount == 0 }
        guard let nextDate, nextDate >= today, nextDate < 253402214400000 else { return false }
        return reminder == (reminderDays.map { nextDate <= today + Int64($0) * fixedDay } ?? false)
    }
}

struct FixedExpenseOccurrence: Decodable, Identifiable {
    let id, ruleId, accountId, accountName, categoryName, note: String
    let status: LedgerPendingOccurrence.Status
    let amountCents, plannedDate, updatedAt: Int64
    let disabled: Bool
    let transactionId: String?
    let actualDate, actualCents: Int64?

    var valid: Bool {
        guard !id.isEmpty, !ruleId.isEmpty, !accountId.isEmpty, !accountName.isEmpty, updatedAt >= 0,
              (1...fixedLimit).contains(amountCents), (actualDate == nil) == (actualCents == nil),
              actualCents.map({ (1...fixedLimit).contains($0) }) ?? true else { return false }
        if status == .confirmed { return transactionId?.isEmpty == false }
        return transactionId == nil && actualCents == nil
    }
}

struct FixedExpenseBook: LedgerOnlineBook {
    typealias Write = FixedExpenseWrite
    static let path = "/recurring/fixed-expenses"
    static let title = "固定支出与订阅"
    let userId, month: String
    let calculatedAt, from, to, estimatedCents, actualCents, budgetUsedCents: Int64
    let budgetTotalCents: Int64?
    let items: [FixedExpenseRule]
    let occurrences: [FixedExpenseOccurrence]

    var pending: [FixedExpenseOccurrence] { occurrences.filter { $0.status == .pending } }
    var due: Bool { items.contains { $0.dueCount > 0 } }
    var upcoming: [FixedExpenseRule] {
        items.sorted { ($0.nextDate ?? .max, $0.id) < ($1.nextDate ?? .max, $1.id) }
    }

    var valid: Bool {
        guard !userId.isEmpty, (946684800000...253402214399999).contains(calculatedAt),
              [estimatedCents, actualCents, budgetUsedCents, budgetTotalCents ?? 0].allSatisfy({ (0...fixedLimit).contains($0) }),
              actualCents <= budgetUsedCents, Set(items.map(\.id)).count == items.count,
              Set(occurrences.map(\.id)).count == occurrences.count else { return false }
        let date = Date(timeIntervalSince1970: Double(calculatedAt) / 1000)
        let today = LedgerBillDates.milliseconds(LedgerBillDates.calendar.startOfDay(for: date))
        guard LedgerBillDates.month(containing: date) == (from, to),
              month == String(LedgerFormat.dayKey(calculatedAt).prefix(7)),
              items.allSatisfy({ $0.valid(today: today) }) else { return false }
        // Verify the returned totals, including snapshots from removed rules.
        var actual = actualCents
        var estimate = estimatedCents
        let live = Set(items.map(\.id))
        var bills = Set<String>()
        for rule in items {
            guard estimate >= rule.estimatedCents else { return false }
            estimate -= rule.estimatedCents
        }
        for row in occurrences {
            guard row.valid else { return false }
            if let id = row.transactionId, !bills.insert(id).inserted { return false }
            if let posted = row.actualDate, (from..<to).contains(posted), let amount = row.actualCents {
                guard actual >= amount else { return false }
                actual -= amount
            }
            if !live.contains(row.ruleId), row.status != .ignored, (from..<to).contains(row.plannedDate) {
                guard estimate >= row.amountCents else { return false }
                estimate -= row.amountCents
            }
        }
        return actual == 0 && estimate == 0
    }
}

struct FixedExpenseCandidate: Decodable, Identifiable {
    let id, accountId, note, categoryName: String
    let updatedAt, accountUpdatedAt, date, amountCents: Int64

    var snapshot: JSONValue {
        .object(["id": .string(id), "accountId": .string(accountId), "categoryName": .string(categoryName),
                 "note": .string(note), "updatedAt": .integer(updatedAt), "accountUpdatedAt": .integer(accountUpdatedAt),
                 "date": .integer(date), "amountCents": .integer(amountCents)])
    }
}

struct FixedExpenseCandidates: Decodable {
    let userId, occurrenceId, revision: String
    let updatedAt: Int64
    let offset: Int
    let hasMore: Bool
    let items: [FixedExpenseCandidate]

    func valid(user: String, item: FixedExpenseOccurrence, start: Int) -> Bool {
        guard !revision.isEmpty, item.status == .pending, !item.disabled, userId == user, occurrenceId == item.id,
              updatedAt == item.updatedAt, offset == start, items.count <= 50, !hasMore || items.count == 50,
              Set(items.map(\.id)).count == items.count, (-fixedLimit...fixedLimit).contains(item.plannedDate)
        else { return false }
        return items.allSatisfy { source in
            !source.id.isEmpty && source.accountId == item.accountId && source.updatedAt >= 0 &&
            source.accountUpdatedAt >= 0 && (1...fixedLimit).contains(source.amountCents) &&
            source.date >= item.plannedDate - 3 * fixedDay && source.date < item.plannedDate + 4 * fixedDay
        }
    }
}

typealias FixedExpenseStore = LedgerOnlineStore<FixedExpenseBook>

struct FixedExpenseWrite: LedgerOnlineWrite {
    static let checkpointName = "fixed-expense.json"
    let id: UUID
    let body: JSONValue
    var path: String { FixedExpenseBook.path + "/actions" }
    var targetsExisting: Bool { body["action"] != .string("generate") }

    enum Action {
        case generate
        case reminder(FixedExpenseRule, Int?)
        case skip(FixedExpenseRule)
        case ignore(FixedExpenseOccurrence)
        case confirm(FixedExpenseOccurrence, revision: String)
        case match(FixedExpenseOccurrence, FixedExpenseCandidate)
    }

    init(user: String, action: Action) {
        let operation = UUID()
        id = operation
        var fields: [String: JSONValue] = [
            "operationId": .string(operation.uuidString.lowercased()), "expectedUserId": .string(user)
        ]
        func target(_ item: FixedExpenseOccurrence, _ action: String) {
            fields["action"] = .string(action)
            fields["occurrenceId"] = .string(item.id)
            fields["expectedUpdatedAt"] = .integer(item.updatedAt)
        }
        switch action {
        case .generate:
            fields["action"] = .string("generate")
        case let .reminder(rule, days):
            fields["action"] = .string("reminder")
            fields["ruleId"] = .string(rule.id)
            fields["expectedUpdatedAt"] = .integer(rule.updatedAt)
            fields["expectedReminderDays"] = rule.reminderDays.map { .integer(Int64($0)) } ?? .null
            fields["reminderDays"] = days.map { .integer(Int64($0)) } ?? .null
        case let .skip(rule):
            fields["action"] = .string("skip")
            fields["ruleId"] = .string(rule.id)
            fields["expectedUpdatedAt"] = .integer(rule.updatedAt)
            fields["plannedDate"] = .integer(rule.nextDueDate)
        case let .ignore(item): target(item, "ignore")
        case let .confirm(item, revision):
            target(item, "confirm")
            fields["expectedCandidateRevision"] = .string(revision)
        case let .match(item, source):
            target(item, "match")
            fields["source"] = source.snapshot
        }
        body = .object(fields)
    }

    func matches(_ response: JSONValue) -> Bool {
        guard response["request"] == body, let transaction = response.objectValue?["transactionId"] else { return false }
        switch body["action"].stringValue {
        case "match": return transaction.stringValue?.isEmpty == false && transaction == body["source"]["id"]
        case "confirm": return transaction.stringValue?.isEmpty == false
        case "generate", "ignore", "skip", "reminder": return transaction == .null
        default: return false
        }
    }
}
