import Foundation
import Combine

enum LedgerAccountEditError: LocalizedError {
    case name, type, balance, color, stale

    var errorDescription: String? {
        switch self {
        case .name: return "请填写账户名称，最多 40 个字符。"
        case .type: return "请选择账户类型。"
        case .balance: return "请输入初始余额，最多两位小数，绝对值不能超过 90,071,992,547,409.91 元。"
        case .color: return "颜色请填写 6 或 8 位十六进制值，例如 336699。"
        case .stale: return "账户已变化，请关闭后刷新账户列表，再重新核对。"
        }
    }
}

struct LedgerAccountDraft {
    var name: String
    var type: Int
    var amount: String
    var icon: String
    var colorHex: String
    var isDefaultPayment: Bool
    var includeInAssets: Bool

    init(account: LedgerAccountBalance? = nil) {
        name = account?.name ?? ""
        type = account?.type ?? 0
        let cents = account?.initialBalanceCents ?? 0
        let magnitude = cents.magnitude
        amount = (cents < 0 ? "-" : "") + "\(magnitude / 100)." + String(format: "%02llu", magnitude % 100)
        icon = account?.icon ?? ""
        if let color = account?.color, color > 0 {
            colorHex = String(format: "%08llX", color)
        } else {
            colorHex = ""
        }
        isDefaultPayment = account?.isDefaultPayment ?? false
        includeInAssets = account?.includeInAssets ?? true
    }

    mutating func toggleSign() {
        amount = LedgerAmountExpression.normalized(amount).trimmingCharacters(in: .whitespacesAndNewlines)
        if amount.hasPrefix("-") { amount.removeFirst() } else { amount = "-" + amount }
    }

    func initialCents() throws -> Int64 {
        let value = LedgerAmountExpression.normalized(amount).trimmingCharacters(in: .whitespacesAndNewlines)
        let negative = value.hasPrefix("-")
        let digits = negative ? String(value.dropFirst()) : value
        guard digits.first?.isNumber == true,
              let cents = try? LedgerTransactionDraft.cents(digits, allowingZero: true) else {
            throw LedgerAccountEditError.balance
        }
        return negative ? -cents : cents
    }

    /// A preview of the change only. Actual balances always come from /accounts/balances.
    func impact(from previous: Int64) throws -> String {
        let (delta, overflow) = try initialCents().subtractingReportingOverflow(previous)
        guard !overflow, delta != Int64.min else { throw LedgerAccountEditError.balance }
        if delta == 0 { return "账户总余额不变。" }
        let direction = delta > 0 ? "增加" : "减少"
        return "账户总余额将\(direction) \(LedgerFormat.money(abs(delta)))，不计入收支。"
    }

    func body(editing account: LedgerAccountBalance?) throws -> JSONValue {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf16.count <= 40 else { throw LedgerAccountEditError.name }
        guard (0...5).contains(type) else { throw LedgerAccountEditError.type }
        let cents = try initialCents()
        let trimmedIcon = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedIcon.utf16.count <= 80 else { throw LedgerAccountEditError.color }
        let trimmedColor = colorHex.trimmingCharacters(in: .whitespacesAndNewlines)
        let color: Int64?
        if trimmedColor.isEmpty {
            color = nil
        } else {
            let raw = trimmedColor.hasPrefix("#") ? String(trimmedColor.dropFirst()) : trimmedColor
            guard (raw.count == 6 || raw.count == 8), let parsed = Int64(raw, radix: 16) else {
                throw LedgerAccountEditError.color
            }
            color = parsed
        }
        var fields: [String: JSONValue] = [:]
        if account?.name != name { fields["name"] = .string(name) }
        if account?.type != type { fields["type"] = .integer(Int64(type)) }
        if account?.initialBalanceCents != cents { fields["initialBalanceCents"] = .integer(cents) }
        // Compare against the defaults shown in this form, including on older
        // servers that omitted the optional preferences. Avoid no-op version bumps.
        if (account?.icon ?? "") != trimmedIcon { fields["icon"] = .string(trimmedIcon) }
        if let color {
            if account?.color != color { fields["color"] = .integer(color) }
        } else if (account?.color ?? 0) != 0 {
            fields["color"] = .integer(0)
        }
        if (account?.isDefaultPayment ?? false) != isDefaultPayment { fields["isDefaultPayment"] = .bool(isDefaultPayment) }
        if (account?.includeInAssets ?? true) != includeInAssets { fields["includeInAssets"] = .bool(includeInAssets) }
        if let version = account?.updatedAt { fields["expectedUpdatedAt"] = .integer(version) }
        return .object(fields)
    }
}

struct LedgerAccountUsage: Decodable {
    let transactions: Int
    let salaries: Int
    let transfers: Int
    let adjustments: Int?
    let recurringRules: Int
    let pending: Int
    let updatedAt: Int64

    func confirmation(for account: LedgerAccountBalance) throws -> String {
        guard updatedAt == account.updatedAt, account.disabled == false, account.isBuiltin == false else {
            throw LedgerAccountEditError.stale
        }
        let adjustmentText = adjustments.map { "、\($0) 条对账调整" } ?? ""
        return "保留余额、\(transactions) 笔账单、\(salaries) 笔工资和 \(transfers) 笔转账\(adjustmentText)。停用后不能用于新记账或转账。\n\(recurringRules) 条周期规则暂停生成，\(pending) 笔待确认记录保留，重新启用后可继续核对。"
    }
}

@MainActor final class LedgerAccountEditorStore: ObservableObject {
    @Published var draft: LedgerAccountDraft
    @Published private(set) var saving = false
    @Published private(set) var error: String?
    @Published private(set) var locked = false
    let account: LedgerAccountBalance?
    private let owner: UUID

    init(api: APIClient, account: LedgerAccountBalance? = nil) {
        owner = api.identity
        self.account = account
        draft = LedgerAccountDraft(account: account)
    }

    func save(api: APIClient) async -> LedgerAccount? {
        guard api.identity == owner, !saving, !locked else { return nil }
        let body: JSONValue
        do {
            body = try draft.body(editing: account)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let path = account.map { "/accounts/" + LedgerURL.segment($0.id) } ?? "/accounts"
            let saved: LedgerAccount = try await api.request(path, method: account == nil ? "POST" : "PATCH", body: body)
            guard !saved.id.isEmpty, account == nil || account?.id == saved.id,
                  saved.name == draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
                  saved.type == draft.type, saved.initialBalanceCents == (try draft.initialCents()) else {
                throw LedgerDataError.invalidResponse
            }
            locked = true
            api.notifyLedgerChanged()
            return saved
        } catch let failure as APIError where failure.isDefinitiveWriteRejection {
            locked = failure.status == 409 || failure.status == 404
            self.error = locked ? LedgerAccountEditError.stale.localizedDescription : failure.localizedDescription
        } catch {
            // A lost response may already have created an account. Never issue another POST blindly.
            locked = true
            api.notifyLedgerChanged()
            self.error = "保存结果尚未确认，请关闭后刷新账户列表核对，避免重复新增或修改。"
        }
        return nil
    }
}
