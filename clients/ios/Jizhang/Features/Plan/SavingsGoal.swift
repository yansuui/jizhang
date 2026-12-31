import Foundation

private let savingsLimit: Int64 = 9_007_199_254_740_991

struct SavingsGoalTarget: Decodable {
    enum Reminder: String, Decodable { case soon, today, overdue, achieved }
    let targetCents, gapCents, surplusCents, progressBasisPoints: Int64
    let dueDay: String
    let daysLeft: Int
    let reminderDays: Int?
    let reminder: Reminder?

    var dueDate: Date? {
        guard LedgerBillDates.validDay(dueDay) else { return nil }
        let parts = dueDay.split(separator: "-").compactMap { Int($0) }
        return LedgerBillDates.calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    func valid(saved: Int64, now: Int64) -> Bool {
        guard (1...savingsLimit).contains(targetCents), let dueDate,
              gapCents == max(0, targetCents - saved), surplusCents == max(0, saved - targetCents),
              (0...10_000).contains(progressBasisPoints) else { return false }
        let scaled = Decimal(min(saved, targetCents)) * 10_000
        guard Decimal(progressBasisPoints) * Decimal(targetCents) <= scaled,
              Decimal(progressBasisPoints + 1) * Decimal(targetCents) > scaled else { return false }
        let calendar = LedgerBillDates.calendar
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(now) / 1000))
        guard calendar.dateComponents([.day], from: today, to: dueDate).day == daysLeft else { return false }
        guard let lead = reminderDays else { return reminder == nil }
        guard (0...30).contains(lead) else { return false }
        if gapCents == 0 { return reminder == .achieved }
        if daysLeft < 0 { return reminder == .overdue }
        if daysLeft == 0 { return reminder == .today }
        return reminder == (daysLeft <= lead ? .soon : nil)
    }

    func reminderText(hidden: Bool) -> String? {
        guard let reminder else { return nil }
        if hidden { return "有一条存钱提醒" }
        switch reminder {
        case .soon: return "距离目标日还有 \(daysLeft) 天"
        case .today: return "今天是目标日，记得核对进度"
        case .overdue: return "已过目标日，可调整期限或补记进度"
        case .achieved: return "已达到存钱目标"
        }
    }
}

struct SavingsGoalState: Decodable {
    struct Progress: Decodable {
        let asOf: Int64
        let reserve: Reserve?
    }
    struct Reserve: Decodable {
        let source: String
        let openingCents, openingAt, depositCents, withdrawalCents, balanceCents: Int64
    }
    let source: String
    let contractVersion: Int
    let revision, calculatedAt: Int64
    let progress: Progress
    let savings: SavingsGoalTarget?

    var valid: Bool {
        guard source == "manual-confirmed", contractVersion == 1, (0..<savingsLimit).contains(revision),
              (1...253402214399999).contains(calculatedAt), progress.asOf == calculatedAt else { return false }
        guard let reserve = progress.reserve else { return savings == nil }
        guard revision > 0, reserve.source == source, (1...calculatedAt).contains(reserve.openingAt),
              [reserve.openingCents, reserve.balanceCents, reserve.depositCents, reserve.withdrawalCents]
                .allSatisfy({ (0...savingsLimit).contains($0) }),
              reserve.openingCents + reserve.depositCents - reserve.withdrawalCents == reserve.balanceCents
        else { return false }
        return savings?.valid(saved: reserve.balanceCents, now: calculatedAt) ?? true
    }
}

struct SavingsGoalBook: LedgerOnlineBook {
    typealias Write = SavingsGoalWrite
    static let path = "/financial-goals"
    static let title = "存钱目标"
    let userId: String
    let state: SavingsGoalState
    var valid: Bool { !userId.isEmpty && state.valid }
    var reserve: SavingsGoalState.Reserve? { state.progress.reserve }
    var target: SavingsGoalTarget? { state.savings }

    private enum Keys: CodingKey { case savingsVersion, userId, savings }
    init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: Keys.self)
        guard try keys.decodeIfPresent(Int.self, forKey: .savingsVersion) == 1 else {
            throw APIError(status: 404, code: "UNAVAILABLE", message: "请升级服务端后再使用存钱目标。")
        }
        guard keys.contains(.savings) else { throw LedgerDataError.invalidResponse }
        userId = try keys.decode(String.self, forKey: .userId)
        state = try SavingsGoalState(from: decoder)
    }
}

typealias SavingsGoalStore = LedgerOnlineStore<SavingsGoalBook>

struct SavingsGoalEntry: Decodable, Identifiable {
    enum Kind: String, Codable {
        case deposit, withdrawal
        var title: String { self == .deposit ? "存入" : "取出" }
    }
    let id, goal, note: String
    let kind: Kind
    let amountCents, date: Int64
    let deletedAt: Int64?

    func valid(in book: SavingsGoalBook) -> Bool {
        guard let reserve = book.reserve else { return false }
        return !id.isEmpty && goal == "reserve" && deletedAt == nil && (1...savingsLimit).contains(amountCents) &&
            date >= reserve.openingAt && date <= book.state.calculatedAt && note.utf16.count <= 500
    }
}

/// A cursor is only usable against the same authenticated snapshot, including changes to the opening.
struct SavingsGoalHistory {
    struct Page: Decodable {
        let userId, source: String
        let contractVersion: Int
        let revision: Int64
        let items: [SavingsGoalEntry]
        let total, limit: Int
        let hasMore: Bool
        let nextCursor: String?
    }
    private(set) var entries: [SavingsGoalEntry] = []
    private(set) var cursor: String?
    private var total: Int?
    var path: String {
        var query = [("goal", "reserve"), ("limit", "50")]
        if let cursor { query.append(("cursor", cursor)) }
        return LedgerURL.path("/financial-goals/entries", query)
    }

    mutating func append(_ page: Page, book: SavingsGoalBook) throws {
        guard page.contractVersion == 1, page.userId == book.userId, page.source == book.state.source,
              page.revision == book.state.revision, page.limit == 50, page.total >= entries.count,
              total == nil || page.total == total, page.items.count == min(50, page.total - entries.count),
              page.hasMore == (entries.count + page.items.count < page.total),
              page.hasMore == (page.nextCursor != nil), page.nextCursor?.isEmpty != true,
              page.nextCursor == nil || page.nextCursor != cursor else { throw LedgerDataError.invalidResponse }
        var last = entries.last
        var seen = Set(entries.map(\.id))
        for entry in page.items {
            guard entry.valid(in: book), seen.insert(entry.id).inserted else { throw LedgerDataError.invalidResponse }
            if let last, entry.date > last.date || (entry.date == last.date && entry.id >= last.id) {
                throw LedgerDataError.invalidResponse
            }
            last = entry
        }
        entries += page.items
        total = page.total
        cursor = page.nextCursor
    }
}

struct SavingsGoalWrite: LedgerOnlineWrite {
    enum Action: String, Codable { case target, opening, add, change, remove }
    static let checkpointName = "savings.json"
    let id: UUID
    let action: Action
    let entryID: String?
    let body: JSONValue
    var targetsExisting: Bool { entryID != nil }
    var method: String {
        switch action {
        case .target, .opening: return "PUT"
        case .add: return "POST"
        case .change: return "PATCH"
        case .remove: return "DELETE"
        }
    }
    var expectedStatus: Int { action == .add ? 201 : 200 }
    var receiptPath: String { "/financial-goals/operations/" + operationID }
    var path: String {
        switch action {
        case .target: return "/financial-goals/target"
        case .opening: return "/financial-goals/opening"
        case .add: return "/financial-goals/entries"
        case .change, .remove: return "/financial-goals/entries/" + LedgerURL.segment(entryID ?? "")
        }
    }

    func rejection(_ error: APIError) -> String? {
        switch (error.status, error.code) {
        case (400, "FINANCIAL_INVALID"): return "未保存。请核对金额、起始时间和记录日期。"
        case (409, "FINANCIAL_GOAL_HISTORY_CONFLICT"): return "未保存。这会使某笔取出没有足够的存款，或使记录早于期初。"
        case (409, "FINANCIAL_REVISION_CONFLICT"), (404, "NOT_FOUND"):
            return "未保存。记录已变化，请刷新后重新核对。"
        default: return nil
        }
    }

    func matches(_ response: JSONValue) -> Bool {
        guard let previous = body["expectedRevision"].intValue, (0..<savingsLimit).contains(previous),
              let result = try? response.decode(SavingsGoalState.self), result.valid,
              result.revision == previous + 1, let reserve = result.progress.reserve else { return false }
        let entry = response["entry"]
        switch action {
        case .target, .opening:
            guard entry == .null else { return false }
            if action == .target {
                let target = response["savings"]
                guard result.savings != nil, target.objectValue?["reminderDays"] == body["reminderDays"],
                      target["targetCents"] == body["targetCents"], target["dueDay"] == body["dueDay"] else { return false }
                if body["openingAt"] == .null { return true }
            }
            return reserve.openingAt == body["openingAt"].intValue && reserve.openingCents == body["openingCents"].intValue
        case .add, .change, .remove:
            guard let row = try? entry.decode(SavingsGoalEntry.self), !row.id.isEmpty, row.goal == "reserve",
                  action == .add || row.id == entryID else { return false }
            if action == .remove { return row.deletedAt != nil }
            return row.deletedAt == nil && row.amountCents == body["amountCents"].intValue &&
                row.kind.rawValue == body["kind"].stringValue && row.date == body["date"].intValue &&
                row.note == body["note"].stringValue
        }
    }
}

/// The editor keeps the exact snapshot the user saw, even if the parent reloads.
struct SavingsGoalDraft: Identifiable {
    let id = UUID()
    let book: SavingsGoalBook
    let action: SavingsGoalWrite.Action
    let entry: SavingsGoalEntry?
    var kind: SavingsGoalEntry.Kind
    var amount, opening, note: String
    var date, due: Date
    var reminders: Bool
    var lead: Int

    init(book: SavingsGoalBook, action: SavingsGoalWrite.Action, entry: SavingsGoalEntry? = nil,
         kind: SavingsGoalEntry.Kind = .deposit, now: Date = Date()) {
        self.book = book
        self.action = action
        self.entry = entry
        self.kind = entry?.kind ?? kind
        let cents = action == .target ? book.target?.targetCents : entry?.amountCents
        amount = cents.map(LedgerTransactionDraft.amountText) ?? ""
        opening = book.reserve.map { LedgerTransactionDraft.amountText($0.openingCents) } ?? "0"
        note = entry?.note ?? ""
        let original = action == .opening ? book.reserve?.openingAt : entry?.date
        date = original.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? now
        due = book.target?.dueDate ?? LedgerBillDates.calendar.date(byAdding: .month, value: 1, to: now) ?? now
        reminders = book.target?.reminderDays != nil
        lead = book.target?.reminderDays ?? 7
    }

    var title: String {
        switch action {
        case .target: return book.target == nil ? "设置存钱目标" : "调整目标与提醒"
        case .opening: return "更正期初"
        case .add: return "记录" + kind.title
        case .change: return "更正进度"
        case .remove: return "删除进度记录"
        }
    }

    struct Invalid: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
        init(_ reason: String) { self.reason = reason }
    }

    func write(now: Date = Date()) throws -> SavingsGoalWrite {
        guard book.valid else { throw LedgerDataError.invalidResponse }
        let operation = UUID()
        var fields: [String: JSONValue] = [
            "operationId": .string(operation.uuidString.lowercased()), "expectedUserId": .string(book.userId),
            "expectedRevision": .integer(book.state.revision)
        ]
        let instant = LedgerBillDates.editedMilliseconds(date, original: action == .opening ? book.reserve?.openingAt : entry?.date)
        if action == .change || action == .remove {
            guard let entry, entry.valid(in: book) else { throw LedgerDataError.invalidResponse }
        }
        if action == .opening || (action == .target && book.reserve == nil) {
            guard instant > 0, date <= now else { throw Invalid("请选择有效的期初时间，不能晚于现在。") }
            fields["openingCents"] = .integer(try LedgerTransactionDraft.cents(opening, allowingZero: true))
            fields["openingAt"] = .integer(instant)
        }
        switch action {
        case .target:
            let day = LedgerFormat.dayKey(LedgerBillDates.milliseconds(due))
            guard LedgerBillDates.validDay(day), (0...30).contains(lead) else { throw Invalid("请核对目标日和提醒天数。") }
            fields["targetCents"] = .integer(try LedgerTransactionDraft.cents(amount))
            fields["dueDay"] = .string(day)
            fields["reminderDays"] = reminders ? .integer(Int64(lead)) : .null
        case .opening:
            fields["goal"] = .string("reserve")
        case .add, .change:
            guard let reserve = book.reserve, instant >= reserve.openingAt, date <= now else {
                throw Invalid("记录时间不能早于期初或晚于现在。")
            }
            let cents = try LedgerTransactionDraft.cents(amount)
            if action == .add && kind == .withdrawal && cents > reserve.balanceCents {
                throw Invalid("取出金额不能超过已存金额。")
            }
            let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.utf16.count <= 500 else { throw Invalid("备注最多 500 个字符。") }
            fields["goal"] = .string("reserve")
            fields["kind"] = .string(kind.rawValue)
            fields["amountCents"] = .integer(cents)
            fields["date"] = .integer(instant)
            fields["note"] = .string(text)
        case .remove: break
        }
        return SavingsGoalWrite(id: operation, action: action, entryID: entry?.id, body: .object(fields))
    }
}
