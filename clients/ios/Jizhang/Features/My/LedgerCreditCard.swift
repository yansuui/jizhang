import Combine
import Foundation

struct LedgerCardSettings: Decodable, Equatable {
    var statementDay: Int
    var dueDay: Int
    var reminderDays: Int?

    var valid: Bool {
        (1...31).contains(statementDay) && (1...31).contains(dueDay) &&
            (reminderDays.map { (0...14).contains($0) } ?? true)
    }

    func body(for card: LedgerCreditCard) -> JSONValue {
        .object([
            "expectedUpdatedAt": .integer(card.updatedAt), "expectedRevision": .integer(card.revision),
            "statementDay": .integer(Int64(statementDay)), "dueDay": .integer(Int64(dueDay)),
            "reminderDays": reminderDays.map { .integer(Int64($0)) } ?? .null
        ])
    }
}

private let cardLimit: Int64 = 9_007_199_254_740_991

private func validCardDate(_ text: String) -> Bool {
    let pieces = text.split(separator: "-").compactMap { Int($0) }
    guard text.utf8.count == 10, pieces.count == 3, (2000...9999).contains(pieces[0]),
          (1...12).contains(pieces[1]), (1...31).contains(pieces[2]) else { return false }
    let parts = DateComponents(year: pieces[0], month: pieces[1], day: pieces[2])
    guard let date = LedgerBillDates.calendar.date(from: parts) else { return false }
    return LedgerFormat.dayKey(LedgerBillDates.milliseconds(date)) == text
}

struct LedgerCardStatement: Decodable, Identifiable {
    let statementDate: String
    let dueDate: String
    let daysUntilDue: Int
    let billedCents: Int64
    let paidCents: Int64
    let refundCents: Int64
    let otherCreditCents: Int64
    let remainingCents: Int64
    var id: String { statementDate }

    var status: String {
        if remainingCents == 0 { return "已结清" }
        if daysUntilDue < 0 { return "已逾期 \(daysUntilDue.magnitude) 天" }
        if daysUntilDue == 0 { return "今天到期" }
        return "距还款日 \(daysUntilDue) 天"
    }

    var valid: Bool {
        validCardDate(statementDate) && validCardDate(dueDate) && statementDate < dueDate &&
            (-3_000_000...31).contains(daysUntilDue) && billedCents > 0 &&
            [billedCents, paidCents, refundCents, otherCreditCents, remainingCents].allSatisfy { (0...cardLimit).contains($0) } &&
            paidCents + refundCents + otherCreditCents + remainingCents == billedCents
    }
}

struct LedgerCardSummary: Decodable {
    let nextStatementDate: String
    let nextDueDate: String
    let reminder: String?
    let dueCents: Int64
    let overdueCents: Int64
    let openingDueCents: Int64
    let unbilledCents: Int64
    let creditCents: Int64
    let futureCount: Int
    let futureNetCents: Int64
    let balanceCents: Int64
    let statements: [LedgerCardStatement]

    var oldestUnpaid: LedgerCardStatement? { statements.last { $0.remainingCents > 0 } }

    // Anchor reminders to the server clock. The device may be in a different time zone.
    func matchesCalendar(at milliseconds: Int64) -> Bool {
        let today = LedgerFormat.dayKey(milliseconds)
        guard nextStatementDate >= today else { return false }
        return statements.allSatisfy { item in
            item.statementDate < today &&
                LedgerFormat.dayKey(milliseconds + Int64(item.daysUntilDue) * 86_400_000) == item.dueDate
        }
    }

    // Verify the server's decomposition. Never substitute a local estimate for a missing balance.
    func valid(reminderDays: Int?) -> Bool {
        guard validCardDate(nextStatementDate), validCardDate(nextDueDate), nextStatementDate < nextDueDate,
              [dueCents, overdueCents, openingDueCents, unbilledCents, creditCents].allSatisfy({ (0...cardLimit).contains($0) }),
              futureCount >= 0, futureCount > 0 || futureNetCents == 0,
              (-cardLimit...cardLimit).contains(futureNetCents), (-cardLimit...cardLimit).contains(balanceCents),
              creditCents - openingDueCents - dueCents - unbilledCents + futureNetCents == balanceCents,
              creditCents == 0 || (dueCents == 0 && openingDueCents == 0 && unbilledCents == 0) else { return false }
        var previous = nextStatementDate
        var due = dueCents
        var overdue = overdueCents
        for item in statements {
            guard item.valid, item.statementDate < previous, item.remainingCents <= due else { return false }
            previous = item.statementDate
            due -= item.remainingCents
            if item.daysUntilDue < 0 { overdue -= item.remainingCents }
        }
        guard due == 0, overdue == 0 else { return false }
        if let first = oldestUnpaid, let reminderDays, first.daysUntilDue <= reminderDays {
            return reminder == first.id
        }
        return reminder == nil
    }
}

struct LedgerCreditCard: Decodable, Identifiable {
    let accountId: String
    let name: String
    let updatedAt: Int64
    let disabled: Bool
    let revision: Int64
    let settings: LedgerCardSettings?
    let summary: LedgerCardSummary?
    var id: String { accountId }

    var valid: Bool {
        guard !id.isEmpty, !name.isEmpty, (0...cardLimit).contains(updatedAt) else { return false }
        if revision == 0 { return settings == nil && summary == nil }
        guard (1...cardLimit).contains(revision), let settings, settings.valid, let summary else { return false }
        return summary.valid(reminderDays: disabled ? nil : settings.reminderDays)
    }
}

struct LedgerCreditCards: Decodable {
    let calculatedAt: Int64
    let timeZone: String
    let items: [LedgerCreditCard]

    @MainActor static func load(api: APIClient, accountID: String? = nil) async throws -> Self {
        let path = "/accounts/credit-cards"
        do {
            let data: Self = try await api.request(accountID.map { LedgerURL.path(path, [("accountId", $0)]) } ?? path)
            guard data.timeZone == "Asia/Shanghai", (0...253_402_300_800_000).contains(data.calculatedAt),
                  Set(data.items.map(\.id)).count == data.items.count, data.items.allSatisfy(\.valid),
                  data.items.allSatisfy({ $0.summary?.matchesCalendar(at: data.calculatedAt) ?? true }),
                  accountID == nil || (data.items.count == 1 && data.items.first?.id == accountID)
            else { throw APIError.invalidResponse }
            return data
        } catch let error as APIError where error.status == 404 {
            throw APIError(status: 404, code: "CARD_UNAVAILABLE", message: "请升级记账服务，并确认账户仍为信用卡。")
        }
    }
}

@MainActor final class LedgerCardSettingsStore: ObservableObject {
    let card: LedgerCreditCard
    private let owner: UUID
    @Published var draft: LedgerCardSettings
    @Published private(set) var saving = false
    @Published private(set) var locked = false
    @Published private(set) var error: String?

    init(api: APIClient, card: LedgerCreditCard) {
        owner = api.identity
        self.card = card
        draft = card.settings ?? LedgerCardSettings(statementDay: 25, dueDay: 10, reminderDays: 3)
    }

    func save(api: APIClient) async -> Bool {
        guard owner == api.identity, !saving, !locked, !card.disabled, card.valid, draft.valid else { return false }
        let submitted = draft
        saving = true
        error = nil
        defer { saving = false }
        do {
            let path = "/accounts/" + LedgerURL.segment(card.id) + "/credit-card"
            let result: LedgerCreditCard = try await api.request(path, method: "PUT", body: submitted.body(for: card))
            guard result.valid, result.id == card.id, result.updatedAt == card.updatedAt, !result.disabled,
                  result.revision == card.revision + 1, result.settings == submitted else { throw APIError.invalidResponse }
            locked = true
            api.notifyLedgerChanged()
            return true
        } catch let failure as APIError where failure.isDefinitiveWriteRejection {
            locked = failure.status == 409 || failure.status == 404
            self.error = locked ? "账户或账期已变化，请关闭后刷新核对。" : failure.localizedDescription
        } catch {
            locked = true
            self.error = "保存结果尚未确认，请关闭后刷新核对。"
        }
        return false
    }
}
