import Foundation
import Combine

enum LedgerLoanDirection: String, Decodable, CaseIterable {
    case borrow, lend
    var title: String { self == .borrow ? "借入" : "借出" }
    var action: String { self == .borrow ? "记录还款" : "记录收款" }
    var balance: String { self == .borrow ? "待还本金" : "待收本金" }
    var interestType: Int { self == .borrow ? 0 : 1 }
}

private let loanLimit: Int64 = 9_007_199_254_740_991

private func loanDay(_ date: Date) -> String {
    LedgerFormat.dayKey(LedgerBillDates.milliseconds(date))
}

struct LedgerLoan: Decodable, Identifiable {
    struct Payment: Decodable, Identifiable {
        let id, loanId, accountId, accountName: String
        let date, principalCents, interestCents: Int64
        let interestTransactionId: String?
    }

    enum Status: String, Decodable {
        case open, overdue, settled
        var title: String {
            switch self {
            case .open: return "进行中"
            case .overdue: return "已逾期"
            case .settled: return "已结清"
            }
        }
    }

    let id, counterparty, accountId, accountName: String
    let direction: LedgerLoanDirection
    let date, principalCents, repaidCents, remainingCents, interestCents: Int64
    let dueDay: String?
    let revision: Int
    let status: Status
    let repayments: [Payment]

    var latest: Int64 { repayments.last?.date ?? date }

    func valid(at now: Int64) -> Bool {
        guard !id.isEmpty, !counterparty.isEmpty, !accountId.isEmpty,
              (1...loanLimit).contains(principalCents), (0...principalCents).contains(remainingCents),
              repaidCents == principalCents - remainingCents, (0...loanLimit).contains(interestCents),
              date >= 946684800000, date <= now, repayments.count == revision,
              Set(repayments.map(\.id)).count == revision else { return false }
        if let dueDay {
            guard LedgerBillDates.validDay(dueDay), dueDay >= LedgerFormat.dayKey(date) else { return false }
        }
        let today = LedgerFormat.dayKey(now)
        let overdue = dueDay.map { $0 < today } ?? false
        guard status == (remainingCents == 0 ? .settled : overdue ? .overdue : .open) else { return false }
        var principal = principalCents
        var interest = interestCents
        var previous = date
        for row in repayments {
            guard !row.id.isEmpty, row.loanId == id, !row.accountId.isEmpty, row.date >= previous, row.date <= now,
                  principal > 0, (0...principal).contains(row.principalCents), (0...interest).contains(row.interestCents),
                  (1...loanLimit).contains(row.principalCents + row.interestCents),
                  row.interestCents == 0 ? row.interestTransactionId == nil : row.interestTransactionId?.isEmpty == false
            else { return false }
            principal -= row.principalCents
            interest -= row.interestCents
            previous = row.date
        }
        return principal == remainingCents && interest == 0
    }
}

struct LedgerLoanBook: LedgerOnlineBook {
    typealias Write = LedgerLoanWrite
    static let path = "/loans"
    static let title = "借入借出"


    struct Account: Decodable, Identifiable {
        let id, name: String
        let updatedAt: Int64
    }
    struct Category: Decodable, Identifiable {
        let id, name: String
        let type: Int
    }
    let userId: String
    let calculatedAt, receivableCents, payableCents: Int64
    let accounts: [Account]
    let categories: [Category]
    let items: [LedgerLoan]

    var valid: Bool {
        guard !userId.isEmpty, (946684800000...253402214399999).contains(calculatedAt),
              (0...loanLimit).contains(receivableCents), (0...loanLimit).contains(payableCents),
              Set(accounts.map(\.id)).count == accounts.count, Set(categories.map(\.id)).count == categories.count,
              Set(items.map(\.id)).count == items.count else { return false }
        var receivable = receivableCents
        var payable = payableCents
        var bills = Set<String>()
        for loan in items {
            guard loan.valid(at: calculatedAt) else { return false }
            for id in loan.repayments.compactMap(\.interestTransactionId) where !bills.insert(id).inserted { return false }
            if loan.direction == .lend { receivable -= loan.remainingCents } else { payable -= loan.remainingCents }
            if receivable < 0 || payable < 0 { return false }
        }
        return receivable == 0 && payable == 0
    }
}

struct LedgerLoanWrite: LedgerOnlineWrite {
    static let checkpointName = "loan.json"
    var targetsExisting: Bool { loanID != nil }
    let id: UUID
    let loanID: String?
    let body: JSONValue

    var path: String { loanID.map { "/loans/" + LedgerURL.segment($0) + "/repayments" } ?? "/loans" }

    func matches(_ response: JSONValue) -> Bool {
        guard response["request"] == body, let entry = response["entryId"].stringValue, !entry.isEmpty,
              response["loanId"].stringValue == (loanID ?? entry) else { return false }
        return (body["interestCents"].intValue ?? 0) > 0
            ? response["interestTransactionId"].stringValue?.isEmpty == false
            : response["interestTransactionId"] == .null
    }
}

struct LedgerLoanDraft {
    var direction: LedgerLoanDirection = .borrow
    var counterparty = ""
    var accountID = ""
    var principal = ""
    var interest = ""
    var categoryID = ""
    var date = Date()
    var hasDueDay = false
    var due = Date()

    struct Invalid: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
        init(_ reason: String) { self.reason = reason }
    }

    func write(book: LedgerLoanBook, loan: LedgerLoan?) throws -> LedgerLoanWrite {
        guard let account = book.accounts.first(where: { $0.id == accountID }) else {
            throw Invalid("请选择本次实际收付款的账户。")
        }
        let id = UUID()
        let amount = try LedgerTransactionDraft.cents(principal.isEmpty && loan != nil ? "0" : principal,
                                                      allowingZero: loan != nil)
        let time = LedgerBillDates.milliseconds(date)
        var body: [String: JSONValue] = [
            "expectedUserId": .string(book.userId), "operationId": .string(id.uuidString.lowercased()),
            "accountId": .string(account.id), "expectedAccountUpdatedAt": .integer(account.updatedAt),
            "principalCents": .integer(amount), "date": .integer(time)
        ]
        if let loan {
            let cost = try LedgerTransactionDraft.cents(interest.isEmpty ? "0" : interest, allowingZero: true)
            guard loan.status != .settled, amount <= loan.remainingCents, (1...loanLimit).contains(amount + cost)
            else { throw Invalid("请输入归还本金或利息，本金不能超过剩余金额。") }
            guard time >= loan.latest else { throw Invalid("时间不能早于上一笔记录。") }
            body["expectedRevision"] = .integer(Int64(loan.revision))
            body["interestCents"] = .integer(cost)
            if cost > 0 {
                guard book.categories.contains(where: { $0.id == categoryID && $0.type == loan.direction.interestType })
                else { throw Invalid("请选择利息分类。") }
                body["interestCategoryId"] = .string(categoryID)
            }
        } else {
            let name = counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.utf16.count <= 80 else { throw Invalid("请填写对方称呼，最多 80 个字符。") }
            guard !hasDueDay || loanDay(due) >= loanDay(date) else { throw Invalid("到期日不能早于借款日期。") }
            body["counterparty"] = .string(name)
            body["direction"] = .string(direction.rawValue)
            if hasDueDay { body["dueDay"] = .string(loanDay(due)) }
        }
        return LedgerLoanWrite(id: id, loanID: loan?.id, body: .object(body))
    }
}

typealias LedgerLoanStore = LedgerOnlineStore<LedgerLoanBook>
