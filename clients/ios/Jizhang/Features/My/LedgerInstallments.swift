import Foundation

private let installmentLimit: Int64 = 9_007_199_254_740_991

struct LedgerInstallment: Decodable, Identifiable {
    struct Period: Decodable, Identifiable {
        enum Status: String, Decodable {
            case open, overdue, paid, returned
            var title: String {
                switch self {
                case .open: return "待核对"
                case .overdue: return "已过还款日"
                case .paid: return "已还"
                case .returned: return "已抵清"
                }
            }
        }
        let number: Int
        let statementDate, dueDate: String
        let principalCents, feeCents, paidCents, returnedCents, remainingCents, dueCents: Int64
        let status: Status
        var id: Int { number }
    }
    struct Payment: Decodable, Identifiable {
        let planId, transferId, fromAccountName: String
        let feeTransactionId: String?
        let date, principalCents, feeCents: Int64
        let revision: Int
        var id: Int { revision }
    }
    enum Status: String, Decodable {
        case open, overdue, settled, returned
        var title: String {
            switch self {
            case .open: return "进行中"
            case .overdue: return "已过还款日，待核对"
            case .settled: return "已结清"
            case .returned: return "退款后已抵清"
            }
        }
    }

    let id, purchaseId, accountId, accountName, note: String
    let disabled, excludedRefund: Bool
    let date, principalCents, feeCents, refundCents, returnedCents, paidCents, paidFeeCents: Int64
    let remainingCents, remainingFeeCents, dueCents: Int64
    let accountUpdatedAt: Int64
    let periods, revision: Int
    let installments: [Period]
    let payments: [Payment]
    let status: Status
    var next: Period? { installments.first { $0.remainingCents > 0 } }

    func valid(at now: Int64) -> Bool {
        guard accountUpdatedAt >= 0, !id.isEmpty, !purchaseId.isEmpty, !accountId.isEmpty, !accountName.isEmpty,
              date >= 946684800000, date <= now, (2...60).contains(periods), installments.count == periods,
              payments.count == revision,
              [principalCents, feeCents, refundCents, returnedCents, paidCents, paidFeeCents, remainingCents,
               remainingFeeCents, dueCents].allSatisfy({ (0...installmentLimit).contains($0) }),
              principalCents + feeCents <= installmentLimit, paidCents + paidFeeCents <= installmentLimit,
              paidCents + returnedCents + remainingCents == principalCents,
              returnedCents == min(refundCents, principalCents - paidCents),
              dueCents == remainingCents + remainingFeeCents else { return false }
        var paid = paidCents
        var fees = paidFeeCents
        for (index, payment) in payments.enumerated() {
            guard payment.planId == id, payment.revision == index + 1, !payment.transferId.isEmpty,
                  payment.date >= date, payment.date <= now, payment.principalCents > 0,
                  payment.principalCents <= paid, payment.feeCents >= 0, payment.feeCents <= fees,
                  payment.feeCents == 0 ? payment.feeTransactionId == nil : payment.feeTransactionId?.isEmpty == false
            else { return false }
            paid -= payment.principalCents
            fees -= payment.feeCents
        }
        guard paid == 0, fees == 0 else { return false }
        var principal = principalCents
        var estimatedFees = feeCents
        var left = remainingCents
        var dueFees = remainingFeeCents
        var previous = ""
        paid = paidCents
        let today = LedgerFormat.dayKey(now)
        for (index, row) in installments.enumerated() {
            guard row.number == index + 1, LedgerBillDates.validDay(row.statementDate), LedgerBillDates.validDay(row.dueDate),
                  row.statementDate > previous, row.statementDate >= LedgerFormat.dayKey(date), row.statementDate < row.dueDate,
                  row.principalCents > 0, row.principalCents <= principal, (0...estimatedFees).contains(row.feeCents),
                  row.paidCents == min(paid, row.principalCents),
                  row.remainingCents == min(left, row.principalCents - row.paidCents),
                  row.returnedCents == row.principalCents - row.paidCents - row.remainingCents else { return false }
            let fee = row.remainingCents > 0 ? row.feeCents : 0
            let state: Period.Status = row.remainingCents > 0 ? (row.dueDate < today ? .overdue : .open)
                : (row.returnedCents > 0 ? .returned : .paid)
            guard row.status == state, row.dueCents == row.remainingCents + fee else { return false }
            principal -= row.principalCents
            estimatedFees -= row.feeCents
            dueFees -= fee
            left -= row.remainingCents
            paid -= row.paidCents
            previous = row.statementDate
        }
        let expected: Status = remainingCents > 0 ? (next?.status == .overdue ? .overdue : .open)
            : (returnedCents > 0 ? .returned : .settled)
        return principal == 0 && estimatedFees == 0 && dueFees == 0 && left == 0 && paid == 0 && status == expected
    }
}

struct LedgerInstallmentBook: LedgerOnlineBook {
    typealias Write = LedgerInstallmentWrite
    static let path = "/installments"
    static let title = "分期付款"
    struct Category: Decodable, Identifiable {
        let id, name: String
    }
    let userId: String
    let calculatedAt: Int64
    let categories: [Category]
    let items: [LedgerInstallment]
    var valid: Bool {
        !userId.isEmpty && (946684800000...253402214399999).contains(calculatedAt) &&
            Set(categories.map(\.id)).count == categories.count && Set(items.map(\.id)).count == items.count &&
            Set(items.map(\.purchaseId)).count == items.count && items.allSatisfy { $0.valid(at: calculatedAt) }
    }
}

typealias LedgerInstallmentStore = LedgerOnlineStore<LedgerInstallmentBook>

struct InstallmentSource: Codable, Identifiable {
    let id, accountId, accountName, note, originId, originName: String
    let amountCents, availableCents, date, updatedAt, accountUpdatedAt, cardRevision: Int64

    var valid: Bool {
        !id.isEmpty && !accountId.isEmpty && !accountName.isEmpty && !originId.isEmpty && date >= 946684800000 &&
            date < 253402214400000 && (1...installmentLimit).contains(amountCents) &&
            availableCents > 0 && availableCents <= amountCents && cardRevision > 0 &&
            accountUpdatedAt >= 0 && updatedAt >= 0
    }
}

struct InstallmentOptions: Decodable {
    let userId: String
    let planId: String?
    let offset: Int
    let hasMore: Bool
    let items: [InstallmentSource]

    @MainActor static func load(api: APIClient, user: String, plan: LedgerInstallment?, offset: Int) async throws -> Self {
        var query = [("offset", String(offset))]
        if let plan { query.append(("planId", plan.id)) }
        let result: Self = try await api.request(LedgerURL.path("/installments/options", query))
        guard result.userId == user, result.planId == plan?.id, result.offset == offset, result.items.count <= 50,
              !result.hasMore || result.items.count == 50, Set(result.items.map(\.id)).count == result.items.count,
              result.items.allSatisfy({ item in
                  guard item.valid else { return false }
                  if let plan { return item.accountId == plan.accountId && item.date >= plan.date }
                  return item.availableCents == item.amountCents
              }) else { throw LedgerDataError.invalidResponse }
        return result
    }
}

struct LedgerInstallmentWrite: LedgerOnlineWrite {
    static let checkpointName = "installment.json"
    let id: UUID
    let planID: String?
    let body: JSONValue
    var path: String { planID.map { "/installments/" + LedgerURL.segment($0) + "/actions" } ?? "/installments" }
    var targetsExisting: Bool { planID != nil }

    func matches(_ response: JSONValue) -> Bool {
        guard response["request"] == body, let plan = response["planId"].stringValue, !plan.isEmpty,
              planID == nil || planID == plan, let fee = response.objectValue?["feeTransactionId"] else { return false }
        let createsFee = targetsExisting && (body["feeCents"].intValue ?? 0) > 0
        return createsFee ? fee.stringValue?.isEmpty == false : fee == .null
    }
}

struct LedgerInstallmentDraft {
    enum Action: String {
        case create, pay, settle, cancel
        var title: String {
            switch self {
            case .create: return "新建分期"
            case .pay: return "核对本期还款"
            case .settle: return "提前结清"
            case .cancel: return "取消分期"
            }
        }
    }

    let action: Action
    var periods = 3
    var fee = ""
    var categoryID = ""
    var source: InstallmentSource?

    struct Invalid: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
        init(_ reason: String) { self.reason = reason }
    }

    func write(book: LedgerInstallmentBook, plan: LedgerInstallment?) throws -> LedgerInstallmentWrite {
        let id = UUID()
        var fields: [String: JSONValue] = [
            "operationId": .string(id.uuidString.lowercased()), "expectedUserId": .string(book.userId)
        ]
        if let plan {
            guard action != .create else { throw LedgerDataError.invalidResponse }
            fields["expectedRevision"] = .integer(Int64(plan.revision))
            fields["expectedRefundCents"] = .integer(plan.refundCents)
            fields["action"] = .string(action.rawValue)
        } else if action != .create { throw LedgerDataError.invalidResponse }
        if action != .cancel {
            guard let source, source.valid else { throw Invalid("请先选择要核对的记录。") }
            let cost = try LedgerTransactionDraft.cents(fee.isEmpty ? "0" : fee, allowingZero: true)
            fields["source"] = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(source))
            fields["feeCents"] = .integer(cost)
            if let plan {
                guard !plan.disabled, let next = plan.next, plan.accountId == source.accountId, plan.date <= source.date
                else { throw Invalid("请核对账户状态、还款日期和剩余本金。") }
                let amount = action == .settle ? plan.remainingCents : next.remainingCents
                guard amount + cost <= source.availableCents else { throw Invalid("这笔转账可用金额不足以覆盖本金和费用。") }
                fields["principalCents"] = .integer(amount)
                if cost > 0 {
                    guard book.categories.contains(where: { $0.id == categoryID }) else { throw Invalid("请选择费用分类。") }
                    fields["feeCategoryId"] = .string(categoryID)
                }
            } else {
                guard (2...60).contains(periods), source.amountCents >= Int64(periods),
                      source.amountCents + cost <= installmentLimit else { throw Invalid("请核对期数和费用，每期本金至少 1 分。") }
                fields["periods"] = .integer(Int64(periods))
            }
        }
        return LedgerInstallmentWrite(id: id, planID: plan?.id, body: .object(fields))
    }
}
