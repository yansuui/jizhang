import CryptoKit
import Foundation

/// In memory only. A delivery belongs to the session that accepted it, even if a sheet
/// delays presentation or the user signs in to the same server again.
struct PaymentCapture: Identifiable, Equatable {
    let id = UUID()
    let apiIdentity: UUID
    let scope: String
    let image: Data

    static func scope(server: URL, userID: String?) -> String? {
        guard let userID, !userID.isEmpty else { return nil }
        return digest(server.absoluteString + "|" + userID)
    }

    static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }

    static func validate(_ text: String) throws {
        if ["验证码", "动态口令", "支付密码"].contains(where: text.contains) {
            throw PaymentCaptureError.sensitive
        }
        if ["转账成功", "转账给", "转账详情", "转账时间", "转账金额", "向对方转账", "已转账", "转账说明"].contains(where: text.contains) {
            throw PaymentCaptureError.transfer
        }
        if ["退款成功", "已退款", "退款到账", "退款详情", "退款金额"].contains(where: text.contains) {
            throw PaymentCaptureError.refund
        }
        let markers = ["支付成功", "付款成功", "交易成功", "已支付", "已付款", "支付方式", "付款方式",
                       "交易详情", "账单详情", "支付金额", "实付金额", "收款方", "付款给"]
        guard markers.contains(where: text.contains), text.contains(where: { $0.isNumber }) else {
            throw PaymentCaptureError.unrecognized
        }
    }
}

enum PaymentCaptureError: LocalizedError {
    case login, disabled, busy, invalidImage, sensitive, transfer, refund, unrecognized

    var errorDescription: String? {
        switch self {
        case .login: return "请先在记账中登录，再运行快捷指令。"
        case .disabled: return "请在「我的 → 设置 → 自动记账」中开启付款截图识账。"
        case .busy: return "已有一张付款截图待处理，请先完成或关闭当前审核。"
        case .invalidImage: return "请将「截屏」的图像传给识账操作，或在首页手动识图。"
        case .sensitive: return "截图可能含有验证信息，已停止识别。请只截取付款结果页。"
        case .transfer: return "这可能是一笔转账，请到「我的 → 转账」核对，避免重复计算支出。"
        case .refund: return "这可能是一笔退款，请到原支出详情关联退款。"
        case .unrecognized: return "未找到清晰的付款结果，请改用交易详情页，或手动选择账单截图。"
        }
    }
}

/// Preferences never contain a screenshot, OCR text, amount or plain-text merchant name.
/// A suggestion requires the same payment source and exact normalized bill note.
@MainActor struct PaymentCapturePreferences {
    struct Choice: Equatable {
        let category: String
        let account: String
    }

    let scope: String
    var defaults: UserDefaults = .standard
    private var prefix: String { "jizhang.paymentCapture." + scope + "." }

    var enabled: Bool {
        get { defaults.bool(forKey: prefix + "enabled") }
        nonmutating set { defaults.set(newValue, forKey: prefix + "enabled") }
    }

    var remember: Bool {
        get { defaults.bool(forKey: prefix + "remember") }
        nonmutating set {
            defaults.set(newValue, forKey: prefix + "remember")
            if !newValue { defaults.removeObject(forKey: prefix + "choices") }
        }
    }

    private var choices: [[String: String]] {
        defaults.array(forKey: prefix + "choices") as? [[String: String]] ?? []
    }

    private func merchant(_ note: String, source: BillOCRSourceHint) -> String? {
        let name = note.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard enabled, remember, (2...80).contains(name.count),
              !["付款", "消费", "微信支付", "支付宝", "支付成功", "商户消费", "支出"].contains(name)
        else { return nil }
        return PaymentCapture.digest(scope + "|" + source.rawValue + "|" + name)
    }

    func suggestion(for candidate: BillImportCandidate, source: BillOCRSourceHint, metadata: LedgerMetadata) -> Choice? {
        guard candidate.type == .expense, !candidate.isRefundCandidate, candidate.ledgerDuplicates.isEmpty,
              candidate.duplicateInBatch == nil, let key = merchant(candidate.note, source: source),
              let row = choices.first(where: { $0["merchant"] == key }),
              let category = row["category"], let account = row["account"],
              metadata.acceptsCategory(category, for: .expense),
              metadata.accounts.contains(where: { $0.id == account && $0.disabled != true }),
              candidate.categoryId != category || candidate.accountId != account else { return nil }
        return Choice(category: category, account: account)
    }

    func record(_ item: BillBatchCreateItem, source: BillOCRSourceHint) {
        guard item.type == .expense, let key = merchant(item.note, source: source) else { return }
        var rows = choices.filter { $0["merchant"] != key }
        rows.insert(["merchant": key, "category": item.categoryId, "account": item.accountId], at: 0)
        defaults.set(Array(rows.prefix(100)), forKey: prefix + "choices")
    }
}
