import Foundation
import Combine

enum LedgerBillEditError: LocalizedError, Equatable {
    case invalidAmount, missingCategory, missingAccount, staleSource, invalidRefund
    var errorDescription: String? {
        switch self {
        case .invalidAmount: return "金额需大于 0，最多两位小数，且不超过 90,071,992,547,409.91 元。"
        case .missingCategory: return "请选择对应收支类型的分类。"
        case .missingAccount: return "请选择记账账户。"
        case .staleSource: return "原账单已变化，请重新读取后核对再保存。"
        case .invalidRefund: return "退款必须至少关联一笔原支出。"
        }
    }
}

/// A calculator-style amount: decimal terms joined by `+` / `-`, evaluated left to right.
///
/// Every term keeps the single-amount contract (positive, at most two decimals, safe integer
/// cents) and the total must also be a positive safe integer amount of cents, so the wire body is
/// always one integer — never an expression the server would have to interpret.
enum LedgerAmountExpression {
    static let maximumTerms = 20

    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "＋", with: "+")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "－", with: "-")
    }

    static func containsOperator(_ text: String) -> Bool {
        let text = normalized(text)
        return text.contains("+") || text.contains("-")
    }

    /// A running total to show under the field, or nil when this is a plain amount.
    static func totalText(_ text: String) -> String? {
        guard containsOperator(text), let cents = try? cents(text) else { return nil }
        return LedgerFormat.money(cents)
    }

    static func cents(_ text: String) throws -> Int64 {
        let normalized = Self.normalized(text)
        var terms: [(sign: Int64, value: String)] = []
        var sign: Int64 = 1
        var current = ""
        for character in normalized {
            guard character == "+" || character == "-" else {
                current.append(character)
                continue
            }
            let term = current.trimmingCharacters(in: .whitespaces)
            if term.isEmpty {
                // Only a leading sign may stand alone; "5++3" is not a number.
                guard terms.isEmpty, current.isEmpty else { throw LedgerBillEditError.invalidAmount }
            } else {
                terms.append((sign, term))
                current = ""
            }
            sign = character == "-" ? -1 : 1
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        guard !tail.isEmpty else { throw LedgerBillEditError.invalidAmount }
        terms.append((sign, tail))
        guard terms.count <= maximumTerms else { throw LedgerBillEditError.invalidAmount }
        var total: Int64 = 0
        for term in terms {
            let value = try LedgerTransactionDraft.cents(term.value)
            let (signed, multiplyOverflow) = value.multipliedReportingOverflow(by: term.sign)
            guard !multiplyOverflow else { throw LedgerBillEditError.invalidAmount }
            let (sum, addOverflow) = total.addingReportingOverflow(signed)
            guard !addOverflow else { throw LedgerBillEditError.invalidAmount }
            total = sum
        }
        guard total > 0, total <= 9_007_199_254_740_991 else { throw LedgerBillEditError.invalidAmount }
        return total
    }
}

/// Top-level bookkeeping mode exposed in both editor layouts.
enum LedgerEditorMode: Int, CaseIterable, Hashable, Identifiable {
    case expense = 0
    case income = 1
    case refund = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .expense: return "支出"
        case .income: return "收入"
        case .refund: return "退款"
        }
    }
}

enum LedgerKeypadKey: Equatable {
    case digit(Int)
    case decimal
    case plus
    case minus
    case backspace
    case clear
}

/// Loaded values, quick amounts and calculator results replace on the next numeric key;
/// an operator/backspace explicitly opts into editing them. Decimal count alone cannot tell
/// a completed amount from a two-decimal amount the user is still typing.
enum LedgerAmountEntryIntent: Equatable {
    case typing, replaceOnNextDigit
}

/// Validate a *whole proposed edit*, not a lossy filter that turns "12abc34" into "1234".
/// Incomplete final terms ("0.", "12+", "12+0.") remain editable; save still uses the stricter
/// integer-cent evaluator. This also protects mid-string edits in the native TextField.
enum LedgerAmountInput {
    /// A native decimal keyboard may start a term with a dot. Add only the missing zero;
    /// never strip a character, round a fraction or rewrite the user's other cursor edits.
    static func normalizedForEditing(_ text: String) -> String {
        var result = ""
        var startsTerm = true
        for character in LedgerAmountExpression.normalized(text) {
            if character == "+" || character == "-" {
                startsTerm = true
            } else if !character.isWhitespace {
                if character == ".", startsTerm { result.append("0") }
                startsTerm = false
            }
            result.append(character)
        }
        return result
    }

    static func acceptsEditingText(_ text: String) -> Bool {
        let text = normalizedForEditing(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }
        var current = ""
        var termCount = 0
        var hasLeadingSign = false
        for character in text {
            if character == "+" || character == "-" {
                let term = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if term.isEmpty {
                    guard termCount == 0, current.isEmpty, !hasLeadingSign else { return false }
                    hasLeadingSign = true
                } else {
                    guard acceptsTerm(term) else { return false }
                    termCount += 1
                    guard termCount < LedgerAmountExpression.maximumTerms else { return false }
                }
                current = ""
            } else {
                current.append(character)
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if tail.isEmpty { return termCount > 0 || hasLeadingSign }
        return termCount < LedgerAmountExpression.maximumTerms && acceptsTerm(tail)
    }

    private static func acceptsTerm(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !parts[0].isEmpty,
              parts.allSatisfy({ $0.allSatisfy { $0 >= "0" && $0 <= "9" } }),
              parts.count == 1 || parts[1].count <= 2,
              let whole = Int64(parts[0]), whole <= 90_071_992_547_409 else { return false }
        let fraction = parts.count == 2 ? (Int64(parts[1]) ?? 0) * (parts[1].count == 1 ? 10 : 1) : 0
        return whole * 100 + fraction <= 9_007_199_254_740_991
    }
}

/// Pure input reducer for Mode A's built-in 4×4 calculator keypad.
enum LedgerKeypadInput {
    static func needsEvaluation(_ text: String) -> Bool {
        LedgerAmountExpression.containsOperator(text)
    }

    static func apply(_ key: LedgerKeypadKey, to current: String) -> String {
        let candidate = proposed(key, to: current)
        return LedgerAmountInput.acceptsEditingText(candidate) ? candidate : current
    }

    private static func proposed(_ key: LedgerKeypadKey, to current: String) -> String {
        switch key {
        case .clear:
            return ""
        case .backspace:
            guard !current.isEmpty else { return "" }
            return String(current.dropLast())
        case .plus:
            return appendOperator("+", to: current)
        case .minus:
            return appendOperator("-", to: current)
        case .decimal:
            let term = currentTerm(in: current)
            guard !term.contains(".") else { return current }
            if term.isEmpty {
                return current + "0."
            }
            return current + "."
        case .digit(let value):
            guard (0...9).contains(value) else { return current }
            let digitChar = String(value)
            let term = currentTerm(in: current)
            if let dotIndex = term.firstIndex(of: ".") {
                let decimals = term.distance(from: term.index(after: dotIndex), to: term.endIndex)
                guard decimals < 2 else { return current }
                return current + digitChar
            }
            // The wire contract allows 14 integer digits; validate the exact safe-cent boundary
            // rather than preventing valid loaded amounts from being entered on the keypad.
            guard term.count < 14 else { return current }
            if term == "0" {
                return String(current.dropLast()) + digitChar
            }
            return current + digitChar
        }
    }

    private static func appendOperator(_ op: String, to current: String) -> String {
        var text = current
        while let last = text.last, last == "+" || last == "-" || last == "−" || last == "＋" {
            text.removeLast()
        }
        guard !text.isEmpty else { return "" }
        if text.last == "." {
            text.removeLast()
            guard !text.isEmpty else { return "" }
        }
        // Prevent starting an expression with a zero term (e.g. "0+"), which LedgerTransactionDraft rejects.
        let term = currentTerm(in: text)
        if (try? LedgerTransactionDraft.cents(term)) == nil {
            return current
        }
        return text + op
    }

    private static func currentTerm(in text: String) -> String {
        var result = ""
        for ch in text.reversed() {
            if ch == "+" || ch == "-" || ch == "＋" || ch == "−" || ch == "－" { break }
            result.insert(ch, at: result.startIndex)
        }
        return result
    }
}

struct LedgerBillPurposeSnapshot: Decodable {
    struct Facts: Decodable {
        let transactionId: String
        let transactionToken: String
        let fundPurposeRevision: Int64
        let fundPurpose: LedgerPurpose?
    }
    let billPurpose: Facts
}

/// Preserve manually entered tags while allowing a catalog label to be toggled.
enum LedgerBillTagSelection {
    static func names(in text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func toggling(_ name: String, in text: String) -> String {
        var values = names(in: text)
        if values.contains(name) { values.removeAll { $0 == name } }
        else { values.append(name) }
        return values.joined(separator: "，")
    }
}

struct LedgerTransactionDraft: Equatable, Codable {
    var type: LedgerBillKind = .expense
    var amount = ""
    var categoryId = ""
    var accountId = ""
    var date = Date()
    var note = ""
    var tags = ""
    var purpose: LedgerPurpose?
    var isRefund = false
    var refundLinkedTxIds: [String] = []

    init(transaction: LedgerTransaction? = nil, refundOf: LedgerTransaction? = nil) {
        if let transaction {
            type = transaction.type
            amount = Self.amountText(transaction.amountCents)
            categoryId = transaction.categoryId
            accountId = transaction.accountId
            date = Date(timeIntervalSince1970: Double(transaction.date) / 1_000)
            note = transaction.note
            tags = transaction.tags.joined(separator: "，")
            purpose = transaction.fundPurpose
            isRefund = transaction.isRefund
            refundLinkedTxIds = transaction.refundLinkedTxIds ?? []
        } else if let refundOf {
            type = .income
            isRefund = true
            accountId = refundOf.accountId
            refundLinkedTxIds = [refundOf.id]
            note = refundOf.note.isEmpty ? "退款" : "退款：" + refundOf.note
        }
    }

    /// Both entry styles explain the selected purpose before saving an ordinary bill.
    var purposeHint: String {
        if type == .income && !isRefund && categoryId == "builtin-income-salary" {
            return "保存后会同时出现在账单与工资记录，只计入一次收入。资金用途可选填，也可稍后按比例分配。"
        }
        if let purpose {
            return type == .expense
                ? "这笔支出会从「\(purpose.title)」的余额中扣除。"
                : "这笔收入会计入「\(purpose.title)」。"
        }
        if type == .income {
            return "普通收入可选一个资金用途，也可稍后在「计划 → 待核对」按比例拆四份。选择工资分类后会出现在工资记录。"
        }
        return "选填「资金用途」，这笔支出会从对应余额中扣除。也可稍后在「计划 → 待核对」补选。"
    }

    static func amountText(_ cents: Int64) -> String {
        "\(cents / 100)." + String(format: "%02lld", cents % 100)
    }

    /// Rebase only untouched fields after a conflict; keep the user's actual edits for review.
    mutating func mergeUnedited(from previous: Self, latest: Self) {
        if type == previous.type { type = latest.type }
        if amount == previous.amount { amount = latest.amount }
        if categoryId == previous.categoryId { categoryId = latest.categoryId }
        if accountId == previous.accountId { accountId = latest.accountId }
        if date == previous.date { date = latest.date }
        if note == previous.note { note = latest.note }
        if tags == previous.tags { tags = latest.tags }
        if purpose == previous.purpose { purpose = latest.purpose }
        if isRefund == previous.isRefund { isRefund = latest.isRefund }
        if refundLinkedTxIds == previous.refundLinkedTxIds { refundLinkedTxIds = latest.refundLinkedTxIds }
    }

    static func cents(_ text: String, allowingZero: Bool = false) throws -> Int64 {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2,
              !parts[0].isEmpty, parts.allSatisfy({ $0.allSatisfy { $0 >= "0" && $0 <= "9" } }),
              parts.count == 1 || (1...2).contains(parts[1].count),
              let whole = Int64(parts[0]), whole <= 90_071_992_547_409 else { throw LedgerBillEditError.invalidAmount }
        let fraction = parts.count == 2 ? (Int64(parts[1]) ?? 0) * (parts[1].count == 1 ? 10 : 1) : 0
        let amount = whole * 100 + fraction
        guard allowingZero || amount > 0, amount <= 9_007_199_254_740_991 else { throw LedgerBillEditError.invalidAmount }
        return amount
    }

    var tagNames: [String] {
        Array(Set(LedgerBillTagSelection.names(in: tags))).sorted()
    }

    static func validateTags(_ names: [String]) throws {
        guard names.count <= 20, names.allSatisfy({ $0.utf16.count <= 32 }) else {
            throw LedgerOfflineError.invalidTags
        }
    }

    func body(operationId: String, snapshot: LedgerBillPurposeSnapshot.Facts? = nil,
              baseline: LedgerTransactionDraft? = nil) throws -> JSONValue {
        guard !categoryId.isEmpty else { throw LedgerBillEditError.missingCategory }
        guard !accountId.isEmpty else { throw LedgerBillEditError.missingAccount }
        // A refund needs at least one linked original expense. Only a legacy/imported refund
        // that was already saved without links may keep them empty while editing other fields;
        // newly turning an income into a refund, or clearing existing links, is rejected locally.
        var preservedUnlinkedRefund = false
        if let baseline {
            preservedUnlinkedRefund = baseline.isRefund && baseline.refundLinkedTxIds.isEmpty
        }
        guard !isRefund || (type == .income && (!refundLinkedTxIds.isEmpty || preservedUnlinkedRefund)) else { throw LedgerBillEditError.invalidRefund }
        var body: [String: JSONValue] = [
            "type": .integer(Int64(type.rawValue)), "amountCents": .integer(try LedgerAmountExpression.cents(amount)),
            "categoryId": .string(categoryId), "accountId": .string(accountId),
            "date": .integer(LedgerBillDates.milliseconds(date)), "note": .string(note),
            "tags": .array(tagNames.map(JSONValue.string)),
            "isRefund": .bool(isRefund),
            "refundLinkedTxIds": .array(isRefund ? refundLinkedTxIds.map(JSONValue.string) : []),
            // Explicit null also opts into the server's existing idempotent writer.
            "fundPurpose": isRefund ? .null : (purpose.map { .string($0.rawValue) } ?? .null),
            "operationId": .string(operationId)
        ]
        if let snapshot {
            body["expectedFundPurposeRevision"] = .integer(snapshot.fundPurposeRevision)
            body["expectedTransactionToken"] = .string(snapshot.transactionToken)
        }
        return .object(body)
    }
}

private struct LedgerBillPendingWrite {
    let operationId: String
    let path: String
    let method: String
    let body: JSONValue
    let draft: LedgerTransactionDraft
    let exitBaseline: LedgerTransactionDraft
    let snapshot: LedgerBillPurposeSnapshot.Facts?
}

/// Pending writes belong to one authenticated API session and survive editor dismissal.
/// Never migrate these records to another server/login or manufacture a replacement UUID.
@MainActor private enum LedgerBillPendingWrites {
    static var records: [UUID: [String: LedgerBillPendingWrite]] = [:]
}

enum LedgerEditorExitDisposition: Equatable {
    case allow, confirmDiscard, retainSubmission, blocked
}

@MainActor final class LedgerTransactionEditorStore: ObservableObject {
    private static let inactiveRefundAccount = "原支出账户已停用，请明确选择退款入账账户。"
    @Published var draft: LedgerTransactionDraft
    @Published private(set) var metadata = LedgerMetadata.empty
    @Published private(set) var loading = false
    @Published private(set) var ready = false
    @Published private(set) var saving = false
    @Published private(set) var awaitingReconciliation = false
    @Published private(set) var usingCachedOptions = false
    @Published private(set) var localOutcome: LedgerOfflineBill.Status?
    @Published private(set) var error: String?
    @Published private(set) var conflictSource: LedgerTransaction?
    @Published private(set) var amountEntryIntent: LedgerAmountEntryIntent = .typing
    private var exitBaseline: LedgerTransactionDraft
    private var hasEstablishedExitBaseline = false
    private var snapshot: LedgerBillPurposeSnapshot.Facts?
    private var baseline: LedgerTransactionDraft?
    private var retainedRefundLinkedTxIds: [String] = []
    private var generatedRefundNote: String?
    private struct BeforeTemplate {
        let draft: LedgerTransactionDraft
        let amountIntent: LedgerAmountEntryIntent
        let retainedLinks: [String]
        let refundNote: String?
    }
    @Published private var beforeTemplate: BeforeTemplate?
    private var needsConflictRefresh = false
    private let transaction: LedgerTransaction?
    private let refundOf: LedgerTransaction?
    private let correctingSalary: LedgerSalaryDetail?
    private let localID: UUID?
    private var offlineOptions: LedgerOfflineOptions?
    private var original: LedgerTransaction?
    private var owner: UUID?
    private var generation = 0
    private var committed = false
    private var pending: LedgerBillPendingWrite?
    private var key: String { correctingSalary.map { "correct-salary:" + $0.id } ?? transaction.map { "edit:" + $0.id } ?? "create" }

    var isOfflineEdit: Bool { original != nil }
    var isSalaryCorrection: Bool { correctingSalary != nil }
    var availableModes: [LedgerEditorMode] {
        if isSalaryCorrection { return [.income, .refund] }
        return usingCachedOptions || localID != nil ? [.expense, .income] : LedgerEditorMode.allCases
    }

    var localSaveTitle: String? {
        if usingCachedOptions { return "确认同步" }
        if isOfflineEdit && canSaveDraft { return "确认修改" }
        return localID == nil ? nil : "确认入账"
    }

    var canSaveDraft: Bool {
        guard offlineOptions != nil, ready, !draft.isRefund, !awaitingReconciliation, !committed else { return false }
        return !metadata.categories.contains { $0.id == draft.categoryId && !LedgerOfflineOptions.isOrdinary($0) }
    }

    func canUseTemplates(api: APIClient) -> Bool {
        owner == api.identity && api.offlineBills?.current(api) == true &&
            ready && !loading && canChangeDraft && !committed && pending == nil &&
            transaction == nil && original == nil && correctingSalary == nil && refundOf == nil && !draft.isRefund
    }

    var canUndoTemplate: Bool { beforeTemplate != nil }

    var templateWarning: String? {
        guard canUndoTemplate else { return nil }
        if draft.categoryId.isEmpty && draft.accountId.isEmpty { return "模板的分类和账户已失效，请重新选择。" }
        if draft.categoryId.isEmpty { return "模板的分类已失效，请重新选择。" }
        if draft.accountId.isEmpty { return "模板的账户已停用或不可用，请重新选择。" }
        return nil
    }

    func saveTemplate(named name: String, replacing previous: LedgerBillTemplate? = nil, api: APIClient) throws {
        guard canUseTemplates(api: api), let bills = api.offlineBills else { throw LedgerTemplateError.changed }
        let item = try LedgerBillTemplate(name: name, draft: draft, metadata: metadata, id: previous?.id ?? UUID())
        try bills.changeTemplate(previous, to: item, api: api)
    }

    func applyTemplate(_ item: LedgerBillTemplate, api: APIClient) throws {
        guard canUseTemplates(api: api), let bills = api.offlineBills else { throw LedgerTemplateError.changed }
        try bills.loadTemplates(api: api)
        guard bills.templates.contains(item) else { throw LedgerTemplateError.changed }
        beforeTemplate = BeforeTemplate(draft: draft, amountIntent: amountEntryIntent,
                                        retainedLinks: retainedRefundLinkedTxIds, refundNote: generatedRefundNote)
        draft = item.prefill(in: metadata, date: draft.date)
        amountEntryIntent = draft.amount.isEmpty ? .typing : .replaceOnNextDigit
        retainedRefundLinkedTxIds = []
        generatedRefundNote = nil
        error = nil
    }

    func undoTemplate(api: APIClient) {
        guard canUseTemplates(api: api), let prior = beforeTemplate else { return }
        draft = prior.draft
        amountEntryIntent = prior.amountIntent
        retainedRefundLinkedTxIds = prior.retainedLinks
        generatedRefundNote = prior.refundNote
        beforeTemplate = nil
        error = nil
        recheckSelections()
    }

    private func recheckSelections() {
        // A refresh or undo must not substitute defaults for unavailable references.
        if !metadata.accounts.contains(where: { $0.id == draft.accountId && $0.disabled != true }) {
            draft.accountId = ""
            if !canUndoTemplate { error = LedgerBillEditError.missingAccount.localizedDescription }
        }
        let categoryValid = metadata.categories.contains { category in
            category.id == draft.categoryId && category.type == draft.type.rawValue &&
                (!canUndoTemplate || draft.isRefund || LedgerOfflineOptions.isOrdinary(category))
        }
        if !categoryValid {
            draft.categoryId = ""
            if !canUndoTemplate { error = LedgerBillEditError.missingCategory.localizedDescription }
        }
    }

    func saveDraft(api: APIClient) -> Bool {
        guard canSaveDraft, owner == api.identity, !saving, !loading,
              let offlineOptions, let bills = api.offlineBills else { return false }
        do {
            _ = try bills.store(draft, replacing: localID, options: offlineOptions, confirmed: false, api: api, original: original)
            committed = true
            localOutcome = .draft
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    init(transaction: LedgerTransaction? = nil, refundOf: LedgerTransaction? = nil, initialType: LedgerBillKind = .expense,
         correctingSalary: LedgerSalaryDetail? = nil, localID: UUID? = nil) {
        self.transaction = transaction
        self.refundOf = refundOf
        self.correctingSalary = correctingSalary
        self.localID = localID
        var initial = LedgerTransactionDraft(transaction: transaction, refundOf: refundOf)
        if transaction == nil && refundOf == nil { initial.type = initialType }
        if let salary = correctingSalary {
            initial.type = .income
            initial.amount = LedgerTransactionDraft.amountText(salary.amountCents)
            initial.accountId = salary.accountId
            initial.date = Date(timeIntervalSince1970: Double(salary.date) / 1_000)
            initial.note = salary.note
            initial.categoryId = "builtin-income-other"
        }
        draft = initial
        exitBaseline = initial
        if transaction == nil && refundOf != nil { generatedRefundNote = initial.note }
        amountEntryIntent = initial.amount.isEmpty ? .typing : .replaceOnNextDigit
    }

    var hasUnsavedChanges: Bool { draft != exitBaseline }

    var exitDisposition: LedgerEditorExitDisposition {
        if saving { return .blocked }
        // This is not a discardable draft: its frozen operation belongs to the API session and
        // survives closing. The shell explains that distinction instead of offering "放弃".
        if awaitingReconciliation { return .retainSubmission }
        return hasUnsavedChanges ? .confirmDiscard : .allow
    }

    private var canChangeDraft: Bool { !saving && !awaitingReconciliation && !needsConflictRefresh }

    func load(api: APIClient) async {
        guard !saving, owner == nil || owner == api.identity else { return }
        owner = api.identity
        generation += 1
        let ticket = generation
        loading = true
        ready = false
        error = nil
        defer { if ticket == generation { loading = false } }
        if localID == nil, let retained = LedgerBillPendingWrites.records[api.identity]?[key] {
            pending = retained
            draft = retained.draft
            beforeTemplate = nil
            // A definitively rejected retry must remain editable. The original snapshot and
            // baseline also let a 409 rebase distinguish user edits from untouched fields.
            exitBaseline = retained.exitBaseline
            baseline = transaction == nil ? nil : retained.exitBaseline
            hasEstablishedExitBaseline = true
            snapshot = retained.snapshot
            amountEntryIntent = draft.amount.isEmpty ? .typing : .replaceOnNextDigit
            awaitingReconciliation = true
        }
        do {
            if let refundOf, refundOf.type != .expense || refundOf.isRefund { throw LedgerBillEditError.invalidRefund }
            var local: LedgerOfflineBill?
            if let localID {
                guard let bills = api.offlineBills, bills.current(api),
                      let item = bills.items.first(where: { $0.id == localID && $0.status.editable }) else {
                    throw LedgerOfflineError.changed
                }
                local = item
                if !hasEstablishedExitBaseline {
                    draft = item.draft
                    exitBaseline = draft
                    hasEstablishedExitBaseline = true
                    amountEntryIntent = draft.amount.isEmpty ? .typing : .replaceOnNextDigit
                }
            }
            let source = transaction ?? local?.original
            if let source, pending == nil, api.offlineBills?.hasEdit(source.id, except: localID) == true {
                throw LedgerOfflineError.pendingEdit
            }
            let choices = try await loadOptions(api: api, source: source)
            let loaded: LedgerMetadata
            if let choices {
                loaded = choices.values.metadata(ordinaryOnly: choices.cached || localID != nil)
            } else {
                guard localID == nil else { throw LedgerOfflineError.changed }
                let categories: LedgerPage<LedgerCategory> = try await api.request("/categories")
                let accounts: LedgerPage<LedgerAccount> = try await api.request("/accounts")
                loaded = LedgerMetadata(categories: LedgerCategory.bookable(in: categories.items),
                                        accounts: accounts.items.filter { $0.disabled != true })
            }

            var latest: LedgerTransaction?
            var facts: LedgerBillPurposeSnapshot.Facts?
            var editable: LedgerTransaction?
            if let source, pending == nil {
                if let choices {
                    let row = try await loadEditSource(source, local: local, cached: choices.cached, api: api)
                    let version = try row.editVersion(userID: choices.values.userId)
                    if version.ordinary { editable = row }
                    else if choices.cached || localID != nil { throw LedgerOfflineError.missingOriginal }
                    facts = version.facts(for: row)
                    latest = row
                } else {
                    let segment = LedgerURL.segment(source.id)
                    let purpose: LedgerBillPurposeSnapshot = try await api.request("/financial-planning/bill-purposes/" + segment)
                    latest = try await api.request("/transactions/" + segment)
                    guard purpose.billPurpose.transactionId == source.id, latest?.id == source.id else {
                        throw LedgerDataError.invalidResponse
                    }
                    facts = purpose.billPurpose
                }
            }
            guard owner == api.identity, generation == ticket, !Task.isCancelled else { return }
            if let choices {
                guard let bills = api.offlineBills, bills.current(api) else { throw CancellationError() }
                if let localID, !bills.items.contains(where: { $0.id == localID && $0.status.editable }) {
                    throw LedgerOfflineError.changed
                }
                if let latest, !choices.cached { try bills.rememberDetail(latest, api: api) }
            }
            metadata = loaded
            original = editable
            offlineOptions = source == nil || editable != nil ? choices?.values : nil
            usingCachedOptions = choices?.cached == true
            if let latest {
                applySource(latest, local: local)
            }
            if pending == nil { snapshot = facts }
            if pending == nil && source == nil {
                // All rejected creates unlock on refresh, including prefilled ones.
                needsConflictRefresh = false
                if localID != nil || canUndoTemplate { recheckSelections() }
                else { applyInitialSelections() }
            }
            if !hasEstablishedExitBaseline && pending == nil {
                // Account/category defaults are not user edits. Do not move this baseline on a
                // subsequent metadata reload or after a conflict has retained actual edits.
                exitBaseline = draft
                hasEstablishedExitBaseline = true
            }
            ready = true
        } catch {
            guard owner == api.identity, generation == ticket, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    private func loadOptions(api: APIClient, source: LedgerTransaction?) async throws
        -> (values: LedgerOfflineOptions, cached: Bool)? {
        guard correctingSalary == nil, refundOf == nil, pending == nil, source?.isRefund != true,
              let bills = api.offlineBills else { return nil }
        do {
            let choices = try await bills.options(api: api)
            if source != nil && choices.values.editOperationVersion != 1 {
                if localID != nil || choices.cached { throw LedgerOfflineError.upgrade }
                return nil
            }
            return choices
        } catch let failure as APIError where failure.status == 404 {
            // Only a fresh online editor may use a legacy writer.
            if localID != nil { throw LedgerOfflineError.upgrade }
            return nil
        }
    }

    private func loadEditSource(_ source: LedgerTransaction, local: LedgerOfflineBill?,
                                cached: Bool, api: APIClient) async throws -> LedgerTransaction {
        if cached {
            guard local?.status != .failed, !needsConflictRefresh else { throw LedgerOfflineError.reviewOnline }
            return source
        }
        do {
            let row: LedgerTransaction = try await api.request("/transactions/" + LedgerURL.segment(source.id) + "?offlineEdit=1",
                                                               expectedStatus: 200)
            guard row.id == source.id else { throw LedgerDataError.invalidResponse }
            return row
        } catch let failure as APIError where failure.status == 404 {
            throw LedgerOfflineError.missingOriginal
        }
    }

    private func applySource(_ latest: LedgerTransaction, local: LedgerOfflineBill?) {
        let previousAmount = draft.amount
        let fresh = LedgerTransactionDraft(transaction: latest)
        if let saved = local?.original {
            // Reopening an edit never discards a draft. A new server version
            // requires a visible comparison and another user confirmation.
            if saved.offlineEdit?.revision != latest.offlineEdit?.revision || saved.updatedAt != latest.updatedAt {
                draft.mergeUnedited(from: LedgerTransactionDraft(transaction: saved), latest: fresh)
                conflictSource = latest
                error = "原单已变化。已保留你的修改，请对照最新原单再确认。"
            }
            if let version = local?.accountVersion, draft.accountId == local?.draft.accountId,
               metadata.accounts.first(where: { $0.id == draft.accountId })?.updatedAt != version {
                draft.accountId = ""
            }
            if let version = local?.categoryVersion, draft.categoryId == local?.draft.categoryId,
               metadata.categories.first(where: { $0.id == draft.categoryId })?.updatedAt != version {
                draft.categoryId = ""
            }
        } else if needsConflictRefresh, let baseline {
            draft.mergeUnedited(from: baseline, latest: fresh)
            conflictSource = latest
            error = "已读取最新原单并保留你的修改。请对照下方原单，核对草稿后再保存。"
        } else {
            draft = fresh
        }
        if isOfflineEdit { recheckSelections() }
        baseline = fresh
        exitBaseline = local?.draft ?? fresh
        if draft.amount != previousAmount || !hasEstablishedExitBaseline {
            amountEntryIntent = draft.amount.isEmpty ? .typing : .replaceOnNextDigit
        }
        hasEstablishedExitBaseline = true
        needsConflictRefresh = false
    }

    private func applyInitialSelections() {
        if !metadata.accounts.contains(where: { $0.id == draft.accountId }) {
            if isSalaryCorrection { error = "请先重新启用原到账账户，再更正这笔记录。" }
            else if draft.isRefund && !draft.refundLinkedTxIds.isEmpty { error = Self.inactiveRefundAccount }
            else { draft.accountId = metadata.accounts.first?.id ?? "" }
        }
        if draft.categoryId.isEmpty {
            let matching = metadata.categories.filter { $0.type == draft.type.rawValue }
            if draft.isRefund {
                draft.categoryId = matching.first { $0.name.contains("退款") }?.id ?? matching.first?.id ?? ""
            } else if draft.type == .income {
                draft.categoryId = LedgerCategory.defaultIncome(in: matching)?.id ?? ""
            } else {
                draft.categoryId = matching.first?.id ?? ""
            }
        }
    }

    @discardableResult
    func appendAmountOperator(_ operand: String) -> Bool {
        switch LedgerAmountExpression.normalized(operand) {
        case "+": return applyKeypad(.plus)
        case "-": return applyKeypad(.minus)
        default: return false
        }
    }

    /// Commit `12.5+3` into `15.50`; invalid input stays intact and remains editable.
    @discardableResult
    func commitAmountExpression() -> Bool {
        guard canChangeDraft, LedgerAmountExpression.containsOperator(draft.amount) else { return false }
        guard let cents = try? LedgerAmountExpression.cents(draft.amount) else {
            error = LedgerBillEditError.invalidAmount.localizedDescription
            return false
        }
        draft.amount = LedgerTransactionDraft.amountText(cents)
        amountEntryIntent = .replaceOnNextDigit
        error = nil
        return true
    }

    /// Quick-fill uses the same replacement intent in either layout and across style switches.
    @discardableResult
    func setAmount(cents: Int64) -> Bool {
        guard !isSalaryCorrection, canChangeDraft, cents > 0, cents <= 9_007_199_254_740_991 else { return false }
        draft.amount = LedgerTransactionDraft.amountText(cents)
        amountEntryIntent = .replaceOnNextDigit
        clearAmountError()
        return true
    }

    @discardableResult
    func updateAmountFromTextInput(_ proposed: String) -> Bool {
        guard !isSalaryCorrection, canChangeDraft else { return false }
        let proposed = LedgerAmountInput.normalizedForEditing(proposed)
        if amountEntryIntent == .replaceOnNextDigit, proposed.hasPrefix(draft.amount) {
            let insertion = proposed.dropFirst(draft.amount.count)
            if insertion.count == 1, let character = insertion.first {
                if character >= "0", character <= "9", let digit = Int(String(character)) {
                    return applyKeypad(.digit(digit))
                }
                if character == "." { return applyKeypad(.decimal) }
            }
        }
        guard proposed != draft.amount, LedgerAmountInput.acceptsEditingText(proposed) else { return false }
        draft.amount = proposed
        amountEntryIntent = .typing
        clearAmountError()
        return true
    }

    private func clearAmountError() {
        if error == LedgerBillEditError.invalidAmount.localizedDescription { error = nil }
    }

    var editorMode: LedgerEditorMode {
        if draft.isRefund { return .refund }
        return draft.type == .income ? .income : .expense
    }

    func selectMode(_ mode: LedgerEditorMode) {
        guard canChangeDraft, availableModes.contains(mode), mode != editorMode else { return }
        if draft.isRefund {
            // An explicitly cleared selection is just as meaningful as a nonempty one.
            retainedRefundLinkedTxIds = draft.refundLinkedTxIds
        }
        switch mode {
        case .expense:
            draft.isRefund = false
            draft.refundLinkedTxIds = []
            draft.type = .expense
            let expenseCategories = metadata.categories.filter { $0.type == LedgerBillKind.expense.rawValue }
            if !expenseCategories.contains(where: { $0.id == draft.categoryId }) {
                draft.categoryId = expenseCategories.first?.id ?? ""
            }
        case .income:
            let wasRefund = draft.isRefund
            draft.isRefund = false
            draft.refundLinkedTxIds = []
            draft.type = .income
            draft.purpose = nil
            let incomeCategories = metadata.categories.filter { $0.type == LedgerBillKind.income.rawValue }
            let preferred = LedgerCategory.defaultIncome(in: incomeCategories)
            let currentCategory = incomeCategories.first(where: { $0.id == draft.categoryId })
            if currentCategory == nil || wasRefund {
                draft.categoryId = preferred?.id ?? ""
            }
        case .refund:
            setRefund(true)
            draft.refundLinkedTxIds = retainedRefundLinkedTxIds
        }
        error = nil
    }

    /// Return whether a key was accepted so the view emits exactly one haptic, and only for
    /// real edits. Rejections must not consume replacement intent or clear validation feedback.
    @discardableResult
    func applyKeypad(_ key: LedgerKeypadKey) -> Bool {
        guard !isSalaryCorrection, canChangeDraft else { return false }
        let current: String
        switch key {
        case .digit, .decimal:
            current = amountEntryIntent == .replaceOnNextDigit ? "" : draft.amount
        default:
            current = draft.amount
        }
        let candidate = LedgerKeypadInput.apply(key, to: current)
        // A rejected key cannot consume replacement intent, even if the loaded amount differs
        // from the empty starting point of the next numeric entry.
        guard candidate != current else { return false }
        draft.amount = candidate
        amountEntryIntent = .typing
        clearAmountError()
        return true
    }

    /// Both inline cards and the full picker call this reducer, including deselection. The first
    /// valid original prefills the account and untouched note; accepted changes clear feedback.
    @discardableResult
    func toggleRefundSource(_ source: LedgerTransaction) -> Bool {
        guard canChangeDraft, availableModes.contains(.refund), source.type == .expense, !source.isRefund,
              !source.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if !draft.isRefund { setRefund(true) }
        if draft.refundLinkedTxIds.contains(source.id) { return removeRefundSource(id: source.id) }
        let wasEmpty = draft.refundLinkedTxIds.isEmpty
        draft.refundLinkedTxIds.append(source.id)
        error = nil
        if wasEmpty && transaction == nil && !isSalaryCorrection {
            // Match recording from the detail card: never silently refund to the first active
            // account when the original account is archived.
            draft.accountId = source.accountId
            if ready && !metadata.accounts.contains(where: { $0.id == source.accountId }) {
                error = Self.inactiveRefundAccount
            }
            if draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let label = source.note.trimmingCharacters(in: .whitespacesAndNewlines)
                draft.note = label.isEmpty ? "退款" : "退款：" + label
                generatedRefundNote = draft.note
            }
        }
        return true
    }

    func selectAccount(_ id: String) {
        guard !isSalaryCorrection, canChangeDraft, metadata.accounts.contains(where: { $0.id == id }) else { return }
        draft.accountId = id
        if error == Self.inactiveRefundAccount || error == LedgerBillEditError.missingAccount.localizedDescription {
            error = nil
        }
    }

    @discardableResult
    func removeRefundSource(id: String) -> Bool {
        guard canChangeDraft, draft.refundLinkedTxIds.contains(id) else { return false }
        if draft.refundLinkedTxIds.count == 1 {
            clearRefundSources()
        } else {
            draft.refundLinkedTxIds.removeAll { $0 == id }
            error = nil
        }
        return true
    }

    func clearRefundSources() {
        guard canChangeDraft, !draft.refundLinkedTxIds.isEmpty else { return }
        draft.refundLinkedTxIds = []
        if draft.note == generatedRefundNote { draft.note = "" }
        generatedRefundNote = nil
        error = nil
    }

    /// Resets entry-specific fields after a successful create so "再记一笔" can continue smoothly
    /// while preserving the active mode, category, account, and date.
    func resetForNextEntry() {
        guard transaction == nil, correctingSalary == nil, localID == nil, canChangeDraft else { return }
        draft.amount = ""
        draft.note = ""
        draft.tags = ""
        if draft.isRefund {
            draft.refundLinkedTxIds = []
        }
        retainedRefundLinkedTxIds = []
        generatedRefundNote = nil
        beforeTemplate = nil
        amountEntryIntent = .typing
        exitBaseline = draft
        hasEstablishedExitBaseline = true
        error = nil
        committed = false
        localOutcome = nil
        pending = nil
    }

    /// A refund is an income row that links back to the expenses it offsets. Turning the flag on
    /// keeps the category legal for income and prefers the built-in 退款 category; turning it off
    /// drops the links so a plain income never carries stale references.
    func setRefund(_ value: Bool) {
        guard canChangeDraft, draft.isRefund != value, !value || availableModes.contains(.refund) else { return }
        draft.isRefund = value
        if value {
            draft.type = .income
            draft.purpose = nil
            let income = metadata.categories.filter { $0.type == LedgerBillKind.income.rawValue }
            if let refundCategory = income.first(where: { $0.name.contains("退款") }) {
                draft.categoryId = refundCategory.id
            } else if !income.contains(where: { $0.id == draft.categoryId }) {
                draft.categoryId = income.first?.id ?? ""
            }
        } else {
            draft.refundLinkedTxIds = []
        }
    }

    /// One explicit "再记一笔" action evaluates via the existing draft body, writes once using
    /// the existing operationId/CAS gates, and resets only after a confirmed successful create.
    /// Failures (including ambiguous submissions) keep every input and original link untouched.
    func saveAndResetForNextEntry(api: APIClient) async -> Bool {
        guard transaction == nil, correctingSalary == nil, localID == nil, await save(api: api) else { return false }
        resetForNextEntry()
        return true
    }

    /// Only explicit taps call this. A retry always reuses the frozen request verbatim.
    func save(api: APIClient, retryPending: Bool = false) async -> Bool {
        guard owner == api.identity, !loading, !saving, !committed,
              (retryPending ? pending != nil : (ready && pending == nil)) else { return false }
        if pending == nil, canSaveDraft || usingCachedOptions || localID != nil {
            return await saveOrdinaryBill(api: api)
        }
        if pending == nil {
            // Freeze the request only after local validation passes. A rejected draft never sent a
            // request, so it must stay editable instead of looking like an ambiguous submission.
            do {
                if transaction != nil && snapshot == nil { throw LedgerBillEditError.staleSource }
                if isSalaryCorrection && !metadata.accounts.contains(where: { $0.id == draft.accountId }) {
                    throw APIError(status: 400, code: "ACCOUNT_DISABLED", message: "请先重新启用原到账账户，再更正这笔记录。")
                }
                if transaction == nil && !metadata.accounts.contains(where: { $0.id == draft.accountId }) {
                    throw LedgerBillEditError.missingAccount
                }
                let id = UUID().uuidString.lowercased()
                var body = try draft.body(operationId: id, snapshot: snapshot, baseline: baseline)
                if let salary = correctingSalary {
                    guard let expected = salary.correctionSnapshot,
                          draft.type == .income, draft.purpose == nil,
                          try LedgerAmountExpression.cents(draft.amount) == salary.amountCents,
                          LedgerBillDates.milliseconds(draft.date) == salary.date, draft.accountId == salary.accountId,
                          draft.categoryId != "builtin-income-salary" else {
                        throw APIError(status: 400, code: "INVALID_CORRECTION", message: "请选择普通收入或退款，保持原金额、日期、账户和分配。")
                    }
                    guard case .object(var fields) = body else { throw LedgerDataError.invalidResponse }
                    fields["expectedSalary"] = expected
                    body = .object(fields)
                }
                let request = LedgerBillPendingWrite(operationId: id,
                    path: correctingSalary.map { "/salaries/" + LedgerURL.segment($0.id) + "/correction" }
                        ?? transaction.map { "/transactions/" + LedgerURL.segment($0.id) } ?? "/transactions",
                    method: transaction == nil ? "POST" : "PATCH",
                    body: body, draft: draft,
                    exitBaseline: exitBaseline, snapshot: snapshot)
                pending = request
                LedgerBillPendingWrites.records[api.identity, default: [:]][key] = request
            } catch {
                self.error = error.localizedDescription
                return false
            }
        }
        guard let frozen = pending else { return false }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let result: LedgerTransaction = try await api.request(frozen.path, method: frozen.method, body: frozen.body)
            try Task.checkCancellation()
            guard owner == api.identity else { return false }
            try validateSavedResult(result, request: frozen)
            complete(api: api)
            return true
        } catch {
            self.error = error.localizedDescription
            // Validation/CAS rejection cannot have committed. A timeout/5xx/malformed success can.
            if let failure = error as? APIError, failure.isDefinitiveWriteRejection {
                clearPending(api: api)
                if failure.status == 409 { ready = false; needsConflictRefresh = true }
            } else {
                awaitingReconciliation = true
                self.error = "提交结果尚未确认。请先核对；如需重试，将沿用同一笔提交，避免重复记账。"
            }
            return false
        }
    }

    private func saveOrdinaryBill(api: APIClient) async -> Bool {
        guard let bills = api.offlineBills, let offlineOptions, canSaveDraft else {
            error = LedgerOfflineError.changed.localizedDescription
            return false
        }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let item = try bills.store(draft, replacing: localID, options: offlineOptions, confirmed: true, api: api, original: original)
            committed = true
            if usingCachedOptions {
                // A path change may already have happened while the user was typing.
                localOutcome = .queued
                Task { await bills.resume(api: api) }
                return false
            }
            await bills.send(item.id, api: api, options: offlineOptions)
            guard api.offlineBills === bills, !Task.isCancelled else { return false }
            let status = bills.items.first { $0.id == item.id }?.status ?? .uncertain
            if status == .posted { return true }
            localOutcome = status
            return false
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func reconcile(api: APIClient) async -> Bool {
        guard owner == api.identity, !loading, !saving, let pending else { return false }
        saving = true
        error = nil
        let ticket = generation
        defer { saving = false }
        do {
            let operation: JSONValue = try await api.request("/financial-planning/operations/" + LedgerURL.segment(pending.operationId))
            try Task.checkCancellation()
            guard owner == api.identity, generation == ticket else { return false }
            guard operation["operationId"].stringValue?.lowercased() == pending.operationId.lowercased(),
                  operation["method"].stringValue == pending.method,
                  operation["resource"].stringValue == "/api/v1" + pending.path,
                  let status = operation["statusCode"].intValue, (200..<300).contains(status) else { throw LedgerDataError.invalidResponse }
            let transaction: LedgerTransaction = try operation["response"].decode()
            try validateSavedResult(transaction, request: pending)
            complete(api: api)
            return true
        } catch {
            if let error = error as? APIError, error.status == 404 {
                self.error = "服务器尚无该笔提交的确认记录。可以重试原提交，草稿和提交编号保持不变。"
            } else { self.error = "暂时无法核对提交结果，请联网后再核对。原提交仍已保留。" }
            return false
        }
    }

    private func clearPending(api: APIClient) {
        LedgerBillPendingWrites.records[api.identity]?[key] = nil
        pending = nil
        awaitingReconciliation = false
    }

    private func validateSavedResult(_ result: LedgerTransaction, request: LedgerBillPendingWrite) throws {
        guard !result.id.isEmpty else { throw LedgerDataError.invalidResponse }
        if request.path.hasSuffix("/correction") {
            guard result.type == .income, result.accountId == request.draft.accountId,
                  result.date == LedgerBillDates.milliseconds(request.draft.date),
                  result.amountCents == (try LedgerAmountExpression.cents(request.draft.amount)),
                  result.categoryId == request.draft.categoryId, result.isRefund == request.draft.isRefund,
                  result.note == request.draft.note else { throw LedgerDataError.invalidResponse }
        }
    }

    private func complete(api: APIClient) {
        clearPending(api: api)
        committed = true
        api.notifyLedgerChanged()
    }
}
