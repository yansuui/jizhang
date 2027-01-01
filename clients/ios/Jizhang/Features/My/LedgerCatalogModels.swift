import Foundation

struct LedgerTag: Decodable, Identifiable {
    let id: String
    let name: String
    let parentId: String?
    let count: Int
}

struct LedgerCatalogDraft: Identifiable {
    enum Kind: String {
        case category = "分类"
        case tag = "标签"

        var path: String { self == .category ? "/categories" : "/tags/hierarchy" }
        var nameLimit: Int { self == .category ? 40 : 32 }
    }

    struct Parent: Identifiable {
        let id: String
        let name: String
    }

    let kind: Kind
    let parents: [Parent]
    var id: Kind { kind }
    var name = ""
    var direction = LedgerBillKind.expense
    var parentID = ""

    init(categories: [LedgerCategory]) {
        kind = .category
        parents = categories.filter { $0.type == LedgerBillKind.expense.rawValue && $0.parentId == nil }
            .map { Parent(id: $0.id, name: $0.name) }
    }

    init(tags: [LedgerTag]) {
        kind = .tag
        parents = tags.filter { $0.parentId == nil }.map { Parent(id: $0.id, name: $0.name) }
    }

    var allowsParent: Bool { kind == .tag || direction == .expense }
    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var validationMessage: String? {
        if trimmedName.isEmpty { return "请填写" + kind.rawValue + "名称。" }
        if trimmedName.utf16.count > kind.nameLimit { return "名称最多 \(kind.nameLimit) 个字符。" }
        if kind == .tag, trimmedName.rangeOfCharacter(from: CharacterSet(charactersIn: ",，").union(.newlines)) != nil {
            return "请一次添加一个标签，名称中不能包含逗号或换行。"
        }
        if allowsParent, !parentID.isEmpty, !parents.contains(where: { $0.id == parentID }) {
            return "请重新选择上级" + kind.rawValue + "。"
        }
        return nil
    }

    var body: JSONValue? {
        guard validationMessage == nil else { return nil }
        var fields: [String: JSONValue] = ["name": .string(trimmedName)]
        if kind == .category { fields["type"] = .integer(Int64(direction.rawValue)) }
        // The tag endpoint expects an omitted parent for a top-level tag.
        if allowsParent, !parentID.isEmpty { fields["parentId"] = .string(parentID) }
        return .object(fields)
    }

    @MainActor func create(api: APIClient) async throws {
        guard let body else { throw APIError.invalidResponse }
        let expectedParent = allowsParent && !parentID.isEmpty ? parentID : nil
        switch kind {
        case .category:
            let created: LedgerCategory = try await api.request(kind.path, method: "POST", body: body)
            guard !created.id.isEmpty, created.type == direction.rawValue,
                  created.parentId == expectedParent, created.name == trimmedName else { throw APIError.invalidResponse }
        case .tag:
            let created: LedgerTag = try await api.request(kind.path, method: "POST", body: body)
            guard !created.id.isEmpty, created.parentId == expectedParent,
                  created.name == trimmedName else { throw APIError.invalidResponse }
        }
        api.notifyLedgerChanged()
    }
}

struct LedgerSalary: Decodable, Identifiable {
    let id: String
    let amountCents: Int64
    let date: Int64
    let note: String
    let accountId: String
    let updatedAt: Int64
}

struct LedgerSalaryDetail: Decodable {
    struct Grant: Decodable {
        let grantId: String
        let revision: Int
        let status: String
        let sourceAmountCents: Int64
        let ratiosBps: LedgerPurposeAmounts
        let targets: LedgerPurposeAmounts
    }
    let id: String
    let amountCents: Int64
    let date: Int64
    let note: String
    let accountId: String
    let fundGrant: Grant?
    let updatedAt: Int64?

    // A historical group grant describes all its sources together, even if its total happens to match.
    var individualGrant: Grant? {
        guard let grant = fundGrant, !grant.grantId.hasPrefix("legacy-group:"),
              !grant.grantId.hasPrefix("salary:") || grant.grantId == "salary:" + id,
              grant.sourceAmountCents == amountCents else { return nil }
        return grant
    }

    var correctionSnapshot: JSONValue? {
        guard let updatedAt else { return nil }
        return .object(["amountCents": .integer(amountCents), "date": .integer(date),
            "accountId": .string(accountId), "note": .string(note), "updatedAt": .integer(updatedAt),
            "grantId": fundGrant.map { .string($0.grantId) } ?? .null,
            "grantRevision": fundGrant.map { .integer(Int64($0.revision)) } ?? .null])
    }
}

struct LedgerRecurringRule: Decodable, Identifiable {
    enum Frequency: String, Decodable, CaseIterable {
        case daily, weekly, monthly, quarterly, yearly
        var title: String {
            switch self {
            case .daily: return "每天"
            case .weekly: return "每周"
            case .monthly: return "每月"
            case .quarterly: return "每季度"
            case .yearly: return "每年"
            }
        }
    }
    let id: String
    let name: String
    let type: LedgerBillKind
    let amountCents: Int64
    let categoryId: String
    let accountId: String
    let frequency: Frequency
    let anchorDate: Int64
    let nextDueDate: Int64
    let hasOlderDue: Bool
    let enabled: Bool
    let updatedAt: Int64
}

struct LedgerPendingOccurrence: Decodable, Identifiable {
    enum Status: String, Decodable { case pending, confirmed, ignored }
    let id: String
    let ruleId: String
    let plannedDate: Int64
    let status: Status
    let transactionId: String?
    let type: LedgerBillKind
    let amountCents: Int64
    let categoryId: String
    let accountId: String
    let note: String
    let updatedAt: Int64
}

struct LedgerTransfer: Decodable, Identifiable {
    var installmentLinked: Bool? = nil
    let id: String
    let fromAccountId: String
    let toAccountId: String
    let amountCents: Int64
    let date: Int64
    let note: String
    let updatedAt: Int64
}

struct LedgerItem: Decodable, Identifiable {
    enum Status: String, Decodable, CaseIterable {
        case active, idle, sold, retired
        var title: String {
            switch self {
            case .active: return "在用"
            case .idle: return "闲置"
            case .sold: return "已售出"
            case .retired: return "已退役"
            }
        }
    }
    let id: String
    let name: String
    let category: String
    let brand: String
    let model: String
    let note: String
    let purchasePriceCents: Int64?
    let purchaseDate: Int64
    let status: Status
    let closedDate: Int64?
    let salePriceCents: Int64?
    let purchaseTransactionId: String?
    let saleTransactionId: String?
    let photoUrl: String?
    let heldDays: Int
    let netCostCents: Int64?
    let dailyCostCents: Int64?
    let createdAt: Int64
    let updatedAt: Int64
    var cost: LedgerItemCost? = nil
}

struct LedgerItemSummary: Decodable {
    let totalItems: Int
    let activeItems: Int
    let idleItems: Int
    let soldItems: Int
    let retiredItems: Int
    let cumulativePurchaseCents: Int64
    let currentDailyCostCents: Int64
    let dailyCostItems: Int?
    let costVersion: Int?
    let userId: String?
}
