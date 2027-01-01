import Foundation

private let familyBillMaximum: Int64 = 9_007_199_254_740_991

struct FamilyBillAccounts: Decodable {
    struct Account: Decodable, Identifiable {
        let id, name: String
        let type: Int
        let balanceCents, updatedAt: Int64
        let disabled: Bool
    }

    let revision: String
    let items: [Account]
    let totalBalanceCents: Int64

    var valid: Bool {
        !revision.isEmpty && Set(items.map(\.id)).count == items.count && totalBalanceCents.magnitude <= familyBillMaximum &&
        items.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty && $0.balanceCents.magnitude <= familyBillMaximum &&
            (0...familyBillMaximum).contains($0.updatedAt) }
    }
}

struct FamilyBillCategories: Decodable {
    struct Category: Decodable, Identifiable {
        let id, name: String
        let type: Int
        let updatedAt: Int64
    }

    let items: [Category]

    var valid: Bool {
        Set(items.map(\.id)).count == items.count && items.allSatisfy {
            !$0.id.isEmpty && !$0.name.isEmpty && (0...1).contains($0.type) && (0...familyBillMaximum).contains($0.updatedAt) &&
            $0.id != "builtin-income-refund" && $0.id != "builtin-income-salary" &&
            !($0.type == 1 && $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == "工资")
        }
    }
}

struct FamilyBillFields: Decodable, Hashable {
    let type: Int
    let amountCents, date: Int64
    let accountId, categoryId, note: String

    var valid: Bool {
        (0...1).contains(type) && (1...familyBillMaximum).contains(amountCents) &&
        (946_684_800_000..<253_402_272_000_000).contains(date) && !accountId.isEmpty && !categoryId.isEmpty &&
        categoryId != "builtin-income-refund" && categoryId != "builtin-income-salary"
    }

    var json: [String: JSONValue] {
        ["type": .integer(Int64(type)), "amountCents": .integer(amountCents), "date": .integer(date),
         "accountId": .string(accountId), "categoryId": .string(categoryId), "note": .string(note)]
    }
}

struct FamilyBill: Decodable, Identifiable, Equatable {
    let id: String
    let updatedAt: Int64
    let fields: FamilyBillFields

    var valid: Bool { FamilyScope.isID(id) && (0...familyBillMaximum).contains(updatedAt) && fields.valid }
}

extension FamilyBill {
    private enum CodingKeys: CodingKey { case id, updatedAt }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        updatedAt = try values.decode(Int64.self, forKey: .updatedAt)
        fields = try FamilyBillFields(from: decoder)
    }
}

struct FamilyBillPage: Decodable {
    struct Summary: Decodable, Equatable {
        let incomeCents, expenseCents, surplusCents: Int64

        var valid: Bool {
            (0...familyBillMaximum).contains(incomeCents) && (0...familyBillMaximum).contains(expenseCents) &&
            incomeCents - expenseCents == surplusCents
        }
    }

    let revision: String
    let items: [FamilyBill]
    let total, limit: Int
    let summary: Summary
    let nextCursor: String?

    func valid(after previous: [FamilyBill]) -> Bool {
        guard limit == 50, total >= previous.count, summary.valid,
              items.count == min(limit, total - previous.count), items.allSatisfy(\.valid),
              Set(items.map(\.id)).count == items.count,
              Set(items.map(\.id)).isDisjoint(with: previous.lazy.map(\.id)) else { return false }
        if previous.count + items.count < total {
            guard let nextCursor, !nextCursor.isEmpty else { return false }
        } else if nextCursor != nil { return false }
        var last = previous.last
        for bill in items {
            if let last, last.fields.date < bill.fields.date ||
                (last.fields.date == bill.fields.date && last.id >= bill.id) { return false }
            last = bill
        }
        return true
    }
}

/// Both totals are authoritative server results. Only page consistency is checked locally.
struct FamilyBillBook {
    let id = UUID()
    let scope: FamilyScope
    let accounts: FamilyBillAccounts
    let categories: FamilyBillCategories
    let summary: FamilyBillPage.Summary
    let total: Int
    private(set) var items: [FamilyBill]
    private(set) var nextCursor: String?

    init(scope: FamilyScope, accounts: FamilyBillAccounts, categories: FamilyBillCategories,
         page: FamilyBillPage) throws {
        guard accounts.valid, categories.valid, page.revision == accounts.revision,
              page.valid(after: []) else { throw APIError.invalidResponse }
        self.scope = scope
        self.accounts = accounts
        self.categories = categories
        summary = page.summary
        total = page.total
        items = page.items
        nextCursor = page.nextCursor
    }

    mutating func append(_ page: FamilyBillPage) throws {
        guard nextCursor != nil, nextCursor != page.nextCursor, page.revision == accounts.revision, page.total == total,
              page.summary == summary, page.valid(after: items) else { throw APIError.invalidResponse }
        items += page.items
        nextCursor = page.nextCursor
    }

    func account(_ id: String) -> String { accounts.items.first { $0.id == id }?.name ?? "原账户" }
    func category(_ id: String) -> String { categories.items.first { $0.id == id }?.name ?? "原分类" }

    func usable(_ fields: FamilyBillFields) -> Bool {
        fields.valid && accounts.items.contains { $0.id == fields.accountId && !$0.disabled } &&
        categories.items.contains { $0.id == fields.categoryId && $0.type == fields.type }
    }
}

struct FamilyBillDraft {
    var type: Int
    var amount, accountId, categoryId, note: String
    var date: Date

    init(book: FamilyBillBook, original: FamilyBill? = nil) {
        let prior = original?.fields
        type = prior?.type ?? 0
        amount = prior.map { LedgerTransactionDraft.amountText($0.amountCents) } ?? ""
        accountId = prior?.accountId ?? book.accounts.items.first(where: { !$0.disabled })?.id ?? ""
        categoryId = prior?.categoryId ?? ""
        note = prior?.note ?? ""
        date = prior.map { Date(timeIntervalSince1970: Double($0.date) / 1000) } ?? Date()
    }

    func values() throws -> FamilyBillFields {
        let stamp = (date.timeIntervalSince1970 * 1000).rounded()
        guard let milliseconds = Int64(exactly: stamp) else { throw APIError.invalidResponse }
        return FamilyBillFields(type: type, amountCents: try LedgerTransactionDraft.cents(amount), date: milliseconds,
                                accountId: accountId, categoryId: categoryId, note: note)
    }
}

/// A review binds the displayed snapshot, original version and destination to one confirmation.
struct FamilyBillChange {
    let scope: FamilyScope
    let bookId: UUID
    let original: FamilyBill?
    let values: FamilyBillFields?
    let ticket: FamilyBillTicket

    init?(book: FamilyBillBook, original: FamilyBill? = nil, values: FamilyBillFields?) {
        guard book.scope.role != .viewer, original != nil || values != nil else { return nil }
        if let original {
            guard book.scope.role == .owner, book.items.contains(original), original.fields != values else { return nil }
        }
        if let values, !book.usable(values) { return nil }
        scope = book.scope
        bookId = book.id
        self.original = original
        self.values = values
        ticket = FamilyBillTicket(original: original, values: values)
    }

    var fields: [String: JSONValue] {
        var body = values?.json ?? [:]
        if let original {
            body["transactionId"] = .string(original.id)
            body["expectedUpdatedAt"] = .integer(original.updatedAt)
        }
        return body
    }
}

/// Only identifiers and an in-process equality check survive a lost response. No request body is kept.
/// The server verifies authorization and ownership of the operation on every lookup.
struct FamilyBillTicket: Equatable {
    let operationId = UUID().uuidString.lowercased()
    let method: String
    let transactionId: String?
    private let expectedUpdatedAt: Int64?
    private let fieldsHash: Int?

    fileprivate init(original: FamilyBill?, values: FamilyBillFields?) {
        method = original == nil ? "POST" : (values == nil ? "DELETE" : "PATCH")
        transactionId = original?.id
        expectedUpdatedAt = original?.updatedAt
        fieldsHash = values?.hashValue
    }

    var path: String { "/transactions" + (transactionId.map { "/" + $0 } ?? "") }
    var status: Int { method == "POST" ? 201 : 200 }
    var action: String { method == "POST" ? "新增" : (method == "DELETE" ? "删除" : "更正") }

    func accepts(_ value: JSONValue, in scope: FamilyScope) -> Bool {
        guard value["userId"].stringValue == scope.userId, value["spaceId"].stringValue == scope.spaceId,
              value["grantId"].stringValue == scope.grantId, scope.role != .viewer,
              method == "POST" || scope.role == .owner,
              let id = value["id"].stringValue, transactionId == nil || transactionId == id else { return false }
        if method == "DELETE" { return value["deleted"] == .bool(true) }
        guard value["deleted"] == .null, let bill = try? value.decode(FamilyBill.self), bill.valid,
              bill.fields.hashValue == fieldsHash else { return false }
        return expectedUpdatedAt.map { bill.updatedAt > $0 } ?? true
    }

    func acceptsReceipt(_ receipt: JSONValue, in scope: FamilyScope) -> Bool {
        receipt["userId"].stringValue == scope.userId && receipt["spaceId"].stringValue == scope.spaceId &&
        receipt["grantId"].stringValue == scope.grantId && receipt["operationId"].stringValue == operationId &&
        receipt["method"].stringValue == method &&
        receipt["resource"].stringValue == "/api/v1/spaces/\(scope.spaceId)\(path)" &&
        receipt["statusCode"].intValue == Int64(status) &&
        (0...familyBillMaximum).contains(receipt["committedAt"].intValue ?? -1) &&
        accepts(receipt["response"], in: scope)
    }
}
