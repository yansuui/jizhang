import Foundation
import Combine

struct LedgerItemCost: Decodable {
    enum Method: String, Decodable {
        case none, straightLine
        var title: String { self == .none ? "不折旧" : "直线折旧" }
    }
    enum RefundSource: String, Decodable { case manual, linked, unavailable }
    let method: Method
    let usefulLifeDays: Int?
    let residualCents: Int64
    let repairCents: Int64
    let refundSource: RefundSource
    let refundCents: Int64?
    let estimatedValueCents: Int64?
    let depreciatedCents: Int64?
}

private let itemLimit: Int64 = 9_007_199_254_740_991

extension LedgerItemSummary {
    func editorUser(scope: String, server: URL) -> String? {
        guard costVersion == 1, let userId, !userId.isEmpty,
              scope == server.absoluteString + "|" + userId else { return nil }
        return userId
    }

    func dailyText(hidden: Bool) -> String {
        if hidden { return "••••" }
        if dailyCostItems == 0 { return "暂无可算项" }
        return LedgerFormat.wrappingMoney(currentDailyCostCents) + "/天"
    }
}

extension LedgerItem {
    var isOpen: Bool { status == .active || status == .idle }

    func dailyText(hidden: Bool) -> String {
        if hidden { return "••••" }
        if heldDays == 0 { return "暂无日均成本" }
        if cost?.refundSource == .unavailable { return "退款待核对" }
        return dailyCostCents.map { LedgerFormat.wrappingMoney($0) + "/天" } ?? "暂不可计算"
    }

    /// Verify the returned amounts without substituting a local estimate. Split the product
    /// before multiplying so even a 36,500-day lifetime works at the safe-integer limit.
    private func matches(_ cost: LedgerItemCost) -> Bool {
        guard (0...itemLimit).contains(cost.repairCents), (0...itemLimit).contains(cost.residualCents),
              (cost.method == .none ? cost.usefulLifeDays == nil : (1...36_500).contains(cost.usefulLifeDays ?? 0)),
              (purchaseTransactionId == nil) == (cost.refundSource == .manual),
              (cost.refundSource == .unavailable) == (cost.refundCents == nil),
              (0...itemLimit).contains(cost.refundCents ?? 0),
              (purchasePriceCents ?? 0) <= itemLimit - cost.repairCents else { return false }
        guard let price = purchasePriceCents, let refund = cost.refundCents else {
            return netCostCents == nil && dailyCostCents == nil &&
                cost.estimatedValueCents == nil && cost.depreciatedCents == nil
        }
        let basis = price - refund
        guard basis >= 0 else { return false }
        var loss: Int64 = 0
        if let days = cost.usefulLifeDays {
            let base = max(0, basis - cost.residualCents)
            let life = Int64(days), elapsed = Int64(min(days, heldDays))
            loss = (base / life) * elapsed + ((base % life) * elapsed + life / 2) / life
        }
        guard cost.depreciatedCents == loss, cost.estimatedValueCents == basis - loss else { return false }
        if status == .sold && salePriceCents == nil { return netCostCents == nil && dailyCostCents == nil }
        let net = basis + cost.repairCents - (salePriceCents ?? 0)
        guard netCostCents == net else { return false }
        if heldDays == 0 { return dailyCostCents == nil }
        let days = Int64(heldDays)
        // Half cents round toward positive infinity, including a sale above cost.
        return dailyCostCents == (net < 0 ? -((-net + (days - 1) / 2) / days) : (net + days / 2) / days)
    }

    func validated(for itemID: String? = nil) throws -> Self {
        guard !id.isEmpty, itemID == nil || itemID == id, !name.isEmpty,
              (-86_400_000...itemLimit).contains(purchaseDate), (closedDate ?? purchaseDate) <= itemLimit,
              (0...itemLimit).contains(updatedAt), (0...100_000_000).contains(heldDays),
              (0...itemLimit).contains(purchasePriceCents ?? 0), (0...itemLimit).contains(salePriceCents ?? 0),
              isOpen == (closedDate == nil), (closedDate ?? purchaseDate) >= purchaseDate,
              status == .sold || (saleTransactionId == nil && salePriceCents == nil),
              cost.map(matches) ?? true else { throw LedgerDataError.invalidResponse }
        if let closedDate, cost != nil {
            let calendar = LedgerBillDates.calendar
            let start = Date(timeIntervalSince1970: Double(purchaseDate) / 1000)
            let end = Date(timeIntervalSince1970: Double(closedDate) / 1000)
            guard calendar.dateComponents([.day], from: start, to: end).day == heldDays else {
                throw LedgerDataError.invalidResponse
            }
        }
        return self
    }
}

enum LedgerItemAction: String {
    case create = "新增物品", cost = "编辑持有成本", idle = "标为闲置", active = "恢复使用"
    case sell = "登记售出", retire = "登记退役"
}

struct LedgerItemDraft: Identifiable {
    var id: LedgerItemAction { action }

    struct Purchase {
        let id: String
        let date: Int64
        let amountCents: Int64
        let updatedAt: Int64
        let refundCents: Int64?
    }

    let item: LedgerItem?
    let action: LedgerItemAction
    var name = ""
    var category = ""
    var date = Date()
    var original: Purchase?
    var price = ""
    var sale = ""
    var refund = "0.00"
    var repair = "0.00"
    var method = LedgerItemCost.Method.none
    var residual = "0.00"
    var life = ""
    var linked: Bool { original != nil || item?.purchaseTransactionId != nil }

    init(action: LedgerItemAction, item: LedgerItem? = nil) {
        self.action = action
        self.item = item
        guard let item, let cost = item.cost else { return }
        price = item.purchasePriceCents.map(LedgerTransactionDraft.amountText) ?? ""
        sale = item.salePriceCents.map(LedgerTransactionDraft.amountText) ?? ""
        method = cost.method
        life = cost.usefulLifeDays.map(String.init) ?? ""
        repair = LedgerTransactionDraft.amountText(cost.repairCents)
        residual = LedgerTransactionDraft.amountText(cost.residualCents)
        refund = cost.refundCents.map(LedgerTransactionDraft.amountText) ?? ""
    }

    struct Problem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    private func cents(_ text: String, _ label: String) throws -> Int64 {
        guard let value = try? LedgerTransactionDraft.cents(text, allowingZero: true) else {
            throw Problem("请填写\(label)，使用非负金额，最多两位小数。")
        }
        return value
    }

    private func settings(price: Int64?) throws -> [String: JSONValue] {
        let repair = try cents(repair, "累计维修费")
        let refund = linked ? (original?.refundCents ?? item?.cost?.refundCents) : try cents(refund, "累计退款")
        let residual = method == .none ? 0 : try cents(residual, "预计残值")
        guard repair <= itemLimit - (price ?? 0) else { throw Problem("购入金额与维修费合计过大。") }
        guard price != nil || (method == .none && (refund ?? 0) == 0) else {
            throw Problem("请先填写购入金额，再设置退款或折旧。")
        }
        let basis = (price ?? 0) - (refund ?? 0)
        guard basis >= 0 else { throw Problem("退款不能超过购入金额。") }
        guard residual <= basis else { throw Problem("残值不能超过扣除退款后的购入金额。") }
        var days = JSONValue.null
        if method == .straightLine {
            guard let count = Int64(life), (1...36_500).contains(count) else {
                throw Problem("使用天数应为 1 至 36,500 的整数。")
            }
            days = .integer(count)
        }
        return ["method": .string(method.rawValue), "usefulLifeDays": days, "repairCents": .integer(repair),
                "residualCents": .integer(residual), "refundCents": linked ? .null : .integer(refund ?? 0)]
    }

    func request(userID: String, now: Date = Date()) throws -> LedgerItemRequest {
        var fields: [String: JSONValue] = ["expectedUserId": .string(userID)]
        var path = "/items"
        var method = "POST"
        let calendar = LedgerBillDates.calendar
        let day = calendar.startOfDay(for: date)
        let timestamp = LedgerBillDates.milliseconds(day)
        if let item, let cost = item.cost {
            guard action != .create, item.isOpen || action == .cost else { throw LedgerDataError.invalidResponse }
            fields["expectedUpdatedAt"] = .integer(item.updatedAt)
            fields["expectedRefundCents"] = cost.refundCents.map(JSONValue.integer) ?? .null
            path += "/" + LedgerURL.segment(item.id)
        } else if action != .create || item != nil {
            throw Problem("请先升级服务端并刷新物品。")
        }

        switch action {
        case .create, .cost:
            let amount = try original?.amountCents ?? (price.isEmpty ? nil : cents(price, "购入金额"))
            let settings = try settings(price: amount)
            if !linked || action == .create { fields["purchasePriceCents"] = amount.map(JSONValue.integer) ?? .null }
            if action == .create {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let category = category.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.utf16.count <= 120, category.utf16.count <= 60 else {
                    throw Problem("请填写物品名称（最多 120 个字符），分类最多 60 个字符。")
                }
                let purchase = original?.date ?? timestamp
                guard purchase >= 0, purchase <= LedgerBillDates.milliseconds(now) else {
                    throw Problem("请核对购入日期，不能晚于今天。")
                }
                if let original {
                    fields["purchaseTransactionId"] = .string(original.id)
                    fields["expectedPurchaseUpdatedAt"] = .integer(original.updatedAt)
                    fields["expectedPurchaseRefundCents"] = original.refundCents.map(JSONValue.integer) ?? .null
                }
                fields["operationId"] = .string(UUID().uuidString.lowercased())
                fields["name"] = .string(trimmed)
                fields["category"] = .string(category.isEmpty ? "其他" : category)
                fields["purchaseDate"] = .integer(purchase)
                fields["cost"] = .object(settings)
            } else {
                method = "PUT"
                path += "/cost"
                fields.merge(settings) { _, new in new }
                if item?.status == .sold, item?.saleTransactionId == nil {
                    fields["salePriceCents"] = try sale.isEmpty ? .null : .integer(cents(sale, "售出回收"))
                }
            }
        case .sell, .retire:
            guard let item, timestamp >= item.purchaseDate, day <= now else {
                throw Problem("结束日期应在购入日至今天之间。")
            }
            fields["closedDate"] = .integer(timestamp)
            if action == .sell {
                fields["salePriceCents"] = try .integer(cents(sale, "售出回收"))
                path += "/sell"
            } else {
                path += "/retire"
            }
        case .idle, .active:
            method = "PATCH"
            fields["status"] = .string(action == .idle ? "idle" : "active")
        }
        return LedgerItemRequest(path: path, method: method, body: .object(fields), item: item, action: action)
    }
}

struct LedgerItemRequest {
    let path: String
    let method: String
    let body: JSONValue
    let item: LedgerItem?
    let action: LedgerItemAction

    func check(_ response: LedgerItem) throws {
        let result = try response.validated(for: item?.id)
        guard let cost = result.cost, result.updatedAt > (item?.updatedAt ?? -1) else {
            throw LedgerDataError.invalidResponse
        }
        if let item {
            guard item.purchaseTransactionId == result.purchaseTransactionId, item.purchaseDate == result.purchaseDate,
                  item.name == result.name, item.category == result.category,
                  item.saleTransactionId == result.saleTransactionId else { throw LedgerDataError.invalidResponse }
            if action != .cost {
                guard result.purchasePriceCents == item.purchasePriceCents, cost.refundCents == item.cost?.refundCents,
                      cost.method == item.cost?.method, cost.usefulLifeDays == item.cost?.usefulLifeDays,
                      cost.residualCents == item.cost?.residualCents, cost.repairCents == item.cost?.repairCents else {
                    throw LedgerDataError.invalidResponse
                }
            }
        }
        let expected = action == .create ? body["cost"] : body
        if action == .create || action == .cost {
            guard result.status == (item?.status ?? .active),
                  cost.method.rawValue == expected["method"].stringValue,
                  cost.usefulLifeDays.map({ Int64($0) }) == expected["usefulLifeDays"].intValue,
                  cost.residualCents == expected["residualCents"].intValue,
                  cost.repairCents == expected["repairCents"].intValue,
                  cost.refundSource != .manual || cost.refundCents == expected["refundCents"].intValue,
                  result.purchasePriceCents == (item?.purchaseTransactionId == nil
                    ? body["purchasePriceCents"].intValue : item?.purchasePriceCents) else {
                throw LedgerDataError.invalidResponse
            }
        }
        switch action {
        case .create:
            guard let purchaseDate = body["purchaseDate"].intValue, result.name == body["name"].stringValue,
                  result.category == body["category"].stringValue,
                  result.purchaseTransactionId == body["purchaseTransactionId"].stringValue,
                  LedgerFormat.dayKey(result.purchaseDate) == LedgerFormat.dayKey(purchaseDate) else {
                throw LedgerDataError.invalidResponse
            }
        case .cost:
            guard result.closedDate == item?.closedDate,
                  cost.refundSource == .manual || cost.refundCents == item?.cost?.refundCents,
                  result.salePriceCents == (item?.saleTransactionId == nil
                    ? body["salePriceCents"].intValue : item?.salePriceCents) else { throw LedgerDataError.invalidResponse }
        case .sell, .retire:
            guard result.status == (action == .sell ? .sold : .retired),
                  result.closedDate == body["closedDate"].intValue,
                  result.salePriceCents == body["salePriceCents"].intValue else { throw LedgerDataError.invalidResponse }
        case .idle, .active:
            guard result.status == (action == .idle ? .idle : .active) else { throw LedgerDataError.invalidResponse }
        }
    }
}

/// Keep one confirmed submission in flight. After a timeout, only read back the new item receipt.
@MainActor final class LedgerItemEditorStore: ObservableObject {
    @Published var draft: LedgerItemDraft
    @Published private(set) var busy = false
    @Published private(set) var frozen = false
    @Published private(set) var error: String?
    @Published private(set) var pending: LedgerItemRequest?
    private let api: APIClient
    private let userID: String

    init(api: APIClient, userID: String, draft: LedgerItemDraft) {
        self.api = api
        self.userID = userID
        self.draft = draft
    }

    func save(scope: String, checking: Bool = false) async -> Bool {
        guard !busy, !frozen || (checking && pending != nil), api.hasSession,
              scope == api.baseURL.absoluteString + "|" + userID else { return false }
        let request: LedgerItemRequest
        do {
            if checking {
                guard let pending else { return false }
                request = pending
            } else {
                request = try draft.request(userID: userID)
            }
        } catch {
            self.error = error.localizedDescription
            return false
        }
        busy = true
        defer { busy = false }
        do {
            let result: LedgerItem
            if checking {
                guard let id = request.body["operationId"].stringValue else { throw LedgerDataError.invalidResponse }
                let receipt: JSONValue = try await api.request("/financial-planning/operations/" + id, expectedStatus: 200)
                guard receipt["operationId"] == .string(id), receipt["resource"] == .string("/api/v1/items"),
                      receipt["method"] == .string("POST"), receipt["statusCode"] == .integer(201) else {
                    throw LedgerDataError.invalidResponse
                }
                result = try JSONDecoder().decode(LedgerItem.self, from: JSONEncoder().encode(receipt["response"]))
            } else {
                result = try await api.request(request.path, method: request.method, body: request.body,
                                               expectedStatus: request.action == .create ? 201 : 200)
            }
            guard api.hasSession, !Task.isCancelled else { throw CancellationError() }
            try request.check(result)
            frozen = true
            pending = nil
            error = nil
            api.notifyLedgerChanged()
            return true
        } catch {
            if checking {
                self.error = "暂未核对到新增结果。请稍后再查，或关闭后刷新清单，避免重复新增。"
            } else if let failure = error as? APIError, failure.isDefinitiveWriteRejection {
                frozen = failure.status != 400
                self.error = failure.status == 409 ? "物品、账号或退款已变化，请关闭并刷新后核对。" : failure.message
            } else {
                frozen = true
                if request.action == .create { pending = request }
                self.error = "保存结果未明，请关闭后刷新核对，避免重复提交。"
            }
            return false
        }
    }
}

struct LedgerItemRow: Identifiable, Decodable {
    let item: LedgerItem
    var id: String { item.id }

    init(from decoder: Decoder) throws {
        item = try LedgerItem(from: decoder).validated()
    }
}
