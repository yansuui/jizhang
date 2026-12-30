import Foundation

/// Only reusable inputs belong here. Dates, refund links, operation IDs and
/// confirmation state always belong to an individual bill.
struct LedgerBillTemplate: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let type: LedgerBillKind
    let categoryId: String
    let accountId: String
    let amountCents: Int64?
    let purpose: LedgerPurpose?
    let tags: [String]
    let note: String

    init(name: String, draft: LedgerTransactionDraft, metadata: LedgerMetadata, id: UUID = UUID()) throws {
        guard !draft.isRefund, draft.refundLinkedTxIds.isEmpty else { throw LedgerTemplateError.ordinaryOnly }
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        type = draft.type
        categoryId = draft.categoryId
        accountId = draft.accountId
        amountCents = draft.amount.isEmpty ? nil : try LedgerAmountExpression.cents(draft.amount)
        purpose = draft.purpose
        tags = draft.tagNames
        note = draft.note
        try validate()
        guard category(in: metadata) != nil else { throw LedgerTemplateError.ordinaryOnly }
        guard account(in: metadata) != nil else { throw LedgerBillEditError.missingAccount }
    }

    func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 32 else {
            throw LedgerTemplateError.invalidName
        }
        if let amountCents, !(1...9_007_199_254_740_991).contains(amountCents) {
            throw LedgerBillEditError.invalidAmount
        }
        try LedgerTransactionDraft.validateTags(tags)
    }

    // The editor supplies only bookable leaves. Never substitute the first
    // available choice when a saved reference has since become invalid.
    func category(in metadata: LedgerMetadata) -> LedgerCategory? {
        metadata.categories.first { $0.id == categoryId && $0.type == type.rawValue && LedgerOfflineOptions.isOrdinary($0) }
    }

    func account(in metadata: LedgerMetadata) -> LedgerAccount? {
        metadata.accounts.first { $0.id == accountId && $0.disabled != true }
    }

    func prefill(in metadata: LedgerMetadata, date: Date) -> LedgerTransactionDraft {
        var draft = LedgerTransactionDraft()
        draft.date = date
        draft.type = type
        draft.categoryId = category(in: metadata)?.id ?? ""
        draft.accountId = account(in: metadata)?.id ?? ""
        draft.amount = amountCents.map(LedgerTransactionDraft.amountText) ?? ""
        draft.purpose = purpose
        draft.tags = tags.joined(separator: "，")
        draft.note = note
        return draft
    }
}

enum LedgerTemplateError: LocalizedError {
    case ordinaryOnly, invalidName, duplicateName, changed, unavailable

    var errorDescription: String? {
        switch self {
        case .ordinaryOnly: return "请选择普通支出或收入的末级分类。工资和退款不能存为模板。"
        case .invalidName: return "请填写 1 到 32 个字的模板名称。"
        case .duplicateName: return "已有同名模板。请换个名称，或在原模板菜单中选择更新。"
        case .changed: return "模板或登录状态已变化，请重新打开模板列表。"
        case .unavailable: return "暂时无法读写本机模板。请解锁设备并检查存储空间后重试。"
        }
    }
}
