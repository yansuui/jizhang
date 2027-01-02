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

    /// Vision can split labels, signs and values into different columns. A platform name,
    /// clock or monthly total by itself must never authorize sending a background capture.
    static func validate(_ raw: String) throws {
        let lines = raw.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "−", with: "-")
            .split(whereSeparator: \.isNewline)
            .map { $0.filter { !$0.isWhitespace && $0 != "|" } }
        let text = lines.joined()
        if ["验证码", "动态口令", "支付密码", "短信口令"].contains(where: text.contains) {
            throw PaymentCaptureError.sensitive
        }
        if hasBillRow(lines) { return }
        // Each message has a separate header. A special message must not veto
        // an ordinary voucher elsewhere on the same WeChat service screen.
        let headers = ["支付凭证", "付款凭证", "收款凭证", "退款凭证", "退款到账通知", "转账凭证", "转账通知"]
        let starts = lines.indices.filter { i in headers.contains { lines[i].hasPrefix($0) || lines[i].hasPrefix("微信" + $0) } }
        if starts.count > 1 {
            for (start, end) in zip(starts, starts.dropFirst() + [lines.count]) {
                let card = lines[start..<end].joined()
                if !hasSpecialPayment(card) && hasPaymentResult(card) { return }
            }
        }
        if ["转账成功", "转账给", "转账详情", "转账时间", "转账金额", "向对方转账", "已转账", "转账说明",
            "转账凭证", "转账通知"].contains(where: text.contains) {
            throw PaymentCaptureError.transfer
        }
        if refundMarkers.contains(where: text.contains) {
            throw PaymentCaptureError.refund
        }
        guard hasPaymentResult(text) else { throw PaymentCaptureError.unrecognized }
    }

    private static let refundMarkers = ["退款成功", "已退款", "已全额退款", "已部分退款", "已申请退款",
                                        "退款中", "退款到账", "退款详情", "退款金额", "退款凭证"]
    private static let incompletePayment = ["待支付", "待付款", "支付失败", "付款失败", "交易失败",
                                            "交易关闭", "已取消", "已撤销", "确认支付"]

    static func hasSpecialPayment(_ text: String) -> Bool {
        let content = text.filter { !$0.isWhitespace && $0 != "|" && $0 != "｜" }
        // Check statuses first: 已申请退款 is a real status, 申请退款 alone is a button.
        return content.contains("转账") || refundMarkers.contains(where: content.contains)
            || content.replacingOccurrences(of: "申请退款", with: "").contains("退款")
    }

    private static func hasBillRow(_ lines: [String]) -> Bool {
        let hasHeader = lines.contains { line in
            ["微信支付账单", "微信账单", "全部账单", "交易记录", "收支明细", "零钱明细"].contains(where: line.contains)
                || line == "微信支付"
                || (line.hasPrefix("账单") && !line.hasPrefix("账单详情"))
        }
        func hasDate(_ line: String) -> Bool {
            line.range(of: #"(今天|昨天|前天|\d{1,2}(月|[-/.])\d{1,2}日?)\d{1,2}:\d{2}"#, options: .regularExpression) != nil
        }
        for (index, line) in lines.enumerated() {
            let next = index + 1 < lines.count ? lines[index + 1] : ""
            let below = index + 2 < lines.count ? lines[index + 2] : ""
            let signed = line.range(of: #"¥?[+\-]¥?(\d{1,3}(,\d{3})+|\d+)\.\d{1,2}元?$"#, options: .regularExpression)
            let unsigned = hasHeader && hasDate(next)
                ? line.range(of: #"¥?(\d{1,3}(,\d{3})+|\d+)\.\d{2}元?$"#, options: .regularExpression) : nil
            guard let amount = signed ?? unsigned else { continue }
            var name = String(line[..<amount.lowerBound])
            let amountFirst = name.isEmpty && hasDate(below) && !hasDate(next)
            let dateCaption = hasDate(name) && (name.first?.isNumber == true ||
                ["今天", "昨天", "前天"].contains(where: name.hasPrefix))
            guard hasHeader || hasDate(name) || hasDate(next) || amountFirst else { continue }
            if amountFirst {
                name = next
            } else if index > 0 && (name.isEmpty || dateCaption) {
                name = lines[index - 1]
            }
            let caption = amountFirst ? below : next
            let row = hasDate(caption) ? name + caption : name
            guard name.contains(where: \.isLetter),
                  !["微信支付", "账单", "支出", "收入", "合计", "余额", "优惠"].contains(where: name.contains),
                  !["退款", "转账", "还款", "提现"].contains(where: row.contains),
                  !incompletePayment.contains(where: row.contains) else { continue }
            return true
        }
        return false
    }

    private static func hasPaymentResult(_ text: String) -> Bool {
        let markers = ["支付成功", "付款成功", "交易成功", "已支付", "已付款", "支付方式", "付款方式",
                       "交易详情", "账单详情", "支付金额", "实付金额", "收款方", "付款给",
                       "支付凭证", "付款凭证", "支付通知", "商户消费", "收款成功", "收款凭证"]
        let wechatResult = text.contains("微信支付") && ["完成", "查看详情", "交易对象", "支付时间", "商户名称"]
            .contains(where: text.contains)
        return !incompletePayment.contains(where: text.contains)
            && (markers.contains(where: text.contains) || wechatResult)
            && text.range(of: #"¥\d|\d元|\d\.\d{1,2}|(?:支付金额|实付金额|付款金额):?\d"#,
                          options: .regularExpression) != nil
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
        case .unrecognized: return "请截取包含金额和商户的账单列表、支付凭证或付款结果页，也可手动选图。"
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
