import Foundation
import XCTest
@testable import Jizhang

private enum ItemFixture {
    static let priceDay: Int64 = 1_789_488_000_000
    static let endDay: Int64 = 1_790_352_000_000
    static let purchaseDate = Date(timeIntervalSince1970: Double(priceDay) / 1000)
    static let endDate = Date(timeIntervalSince1970: Double(endDay) / 1000)
    static let cost = """
    {"method":"straightLine","usefulLifeDays":100,"residualCents":1000,"repairCents":500,
     "refundCents":2000,"refundSource":"manual","estimatedValueCents":7300,"depreciatedCents":700}
    """
    static let json = """
    {"id":"item-one","name":"相机","category":"数码","brand":"","model":"","note":"",
     "purchaseDate":1789488000000,"purchasePriceCents":10000,"status":"active","closedDate":null,
     "salePriceCents":null,"purchaseTransactionId":null,"saleTransactionId":null,"photoUrl":null,
     "heldDays":10,"netCostCents":8500,"dailyCostCents":850,"createdAt":4,"updatedAt":5,"cost":\(cost)}
    """

    static func text(_ replacements: [String: String]) -> String {
        replacements.reduce(json) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
    }

    static func item(_ replacements: [String: String] = [:]) throws -> LedgerItem {
        try JSONDecoder().decode(LedgerItem.self, from: Data(text(replacements).utf8)).validated()
    }

    static func creation() -> LedgerItemDraft {
        var draft = LedgerItemDraft(action: .create)
        draft.name = " 相机 "
        draft.category = "数码"
        draft.date = purchaseDate.addingTimeInterval(86_399)
        draft.price = "100"
        draft.refund = "20"
        draft.repair = "5.00"
        draft.residual = "10.0"
        draft.life = "100"
        draft.method = .straightLine
        return draft
    }
}

final class LedgerItemCostTests: XCTestCase {
    func testBeijingPurchaseAndManualSettingsAreExact() throws {
        var draft = ItemFixture.creation()
        let request = try draft.request(userID: "fixture", now: ItemFixture.endDate)
        XCTAssertEqual(request.body["purchaseDate"], .integer(ItemFixture.priceDay))
        XCTAssertEqual(request.body["cost"]["refundCents"], .integer(2000))
        XCTAssertEqual(request.body["cost"]["repairCents"], .integer(500))
        XCTAssertEqual(request.body["cost"]["residualCents"], .integer(1000))
        XCTAssertEqual(request.body["cost"]["usefulLifeDays"], .integer(100))
        XCTAssertEqual(request.body["name"], .string("相机"))
        try request.check(ItemFixture.item())
        draft.method = .none
        let settings = try draft.request(userID: "fixture").body["cost"]
        XCTAssertEqual(settings["usefulLifeDays"], .null)
        XCTAssertEqual(settings["residualCents"], .integer(0))
    }

    func testLinkedPurchaseLocksTheBillAndDoesNotSubmitTheManualRefund() throws {
        var draft = ItemFixture.creation()
        draft.original = .init(id: "original", date: ItemFixture.priceDay, amountCents: 10_000, updatedAt: 3, refundCents: 2_000)
        draft.price = "1.00"
        let request = try draft.request(userID: "fixture")
        XCTAssertEqual(request.body["cost"]["refundCents"], .null)
        XCTAssertEqual(request.body["purchasePriceCents"], .integer(10_000))
        XCTAssertEqual(request.body["expectedPurchaseUpdatedAt"], .integer(3))
        XCTAssertEqual(request.body["expectedPurchaseRefundCents"], .integer(2000))
        let linked = try ItemFixture.item([#""purchaseTransactionId":null"#: #""purchaseTransactionId":"original""#,
                                          "manual": "linked"])
        try request.check(linked)
        let change = try LedgerItemDraft(action: .cost, item: linked).request(userID: "fixture")
        XCTAssertEqual(change.body["refundCents"], .null)
        XCTAssertNil(change.body.objectValue?["purchasePriceCents"])
        XCTAssertEqual(change.body["expectedRefundCents"], .integer(2000))
        XCTAssertThrowsError(try request.check(ItemFixture.item()))
    }

    func testUnresolvedRefundAndUnknownPriceStayUnknown() throws {
        let unavailable = try ItemFixture.item([
            #""purchaseTransactionId":null"#: #""purchaseTransactionId":"original""#, "manual": "unavailable",
            ":2000": ":null", ":7300": ":null", ":700": ":null",
            #""netCostCents":8500"#: #""netCostCents":null"#, #""dailyCostCents":850"#: #""dailyCostCents":null"#
        ])
        XCTAssertEqual(unavailable.dailyText(hidden: false), "退款待核对")
        XCTAssertEqual(unavailable.dailyText(hidden: true), "••••")
        let request = try LedgerItemDraft(action: .cost, item: unavailable).request(userID: "fixture")
        XCTAssertEqual(request.body.objectValue?["expectedRefundCents"], JSONValue.null)
        XCTAssertThrowsError(try ItemFixture.item(["manual": "unavailable"]))
        var draft = LedgerItemDraft(action: .create)
        draft.name = "赠品"
        XCTAssertEqual(try draft.request(userID: "fixture").body["purchasePriceCents"], .null)
        draft.refund = "1"
        XCTAssertThrowsError(try draft.request(userID: "fixture"))
    }

    func testRejectsInvalidAmountsLifetimeAndOverflows() throws {
        for invalid in ["-1", "0.001", "1.", " ", "90071992547409.92", "1e3"] {
            var draft = ItemFixture.creation()
            draft.repair = invalid
            XCTAssertThrowsError(try draft.request(userID: "fixture"))
        }
        for invalid in ["", "0", "1.5", "36501", "-1"] {
            var draft = ItemFixture.creation()
            draft.life = invalid
            XCTAssertThrowsError(try draft.request(userID: "fixture"))
        }
        var draft = ItemFixture.creation()
        draft.residual = "80.01"
        XCTAssertThrowsError(try draft.request(userID: "fixture"))
        draft.residual = "0"
        draft.refund = "100.01"
        XCTAssertThrowsError(try draft.request(userID: "fixture"))
        draft.price = "90071992547409.91"
        XCTAssertThrowsError(try draft.request(userID: "fixture"))
        draft.repair = "0"
        XCTAssertEqual(try draft.request(userID: "fixture").body["purchasePriceCents"], .integer(9_007_199_254_740_991))
    }

    func testSessionCapabilityAndOldResponses() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com"))
        let scope = url.absoluteString + "|fixture"
        let summary = """
        {"totalItems":1,"activeItems":1,"idleItems":0,"soldItems":0,"retiredItems":0,
         "cumulativePurchaseCents":10000,"currentDailyCostCents":0,"dailyCostItems":0,"costVersion":1,"userId":"fixture"}
        """
        let page = try JSONDecoder().decode(LedgerItemSummary.self, from: Data(summary.utf8))
        XCTAssertEqual(page.editorUser(scope: scope, server: url), "fixture")
        XCTAssertNil(page.editorUser(scope: scope + "2", server: url))
        XCTAssertEqual(page.dailyText(hidden: false), "暂无可算项")
        XCTAssertEqual(page.dailyText(hidden: true), "••••")
        let old = try ItemFixture.item([ItemFixture.cost: "null"])
        XCTAssertNil(old.cost)
        XCTAssertThrowsError(try LedgerItemDraft(action: .cost, item: old).request(userID: "fixture"))
    }

    func testDayZeroIdleAndNegativeNetKeepTheirOwnMeaning() throws {
        let first = try ItemFixture.item([#""heldDays":10"#: #""heldDays":0"#, ":7300": ":8000", ":700": ":0",
                                         #""dailyCostCents":850"#: #""dailyCostCents":null"#])
        XCTAssertEqual(first.dailyText(hidden: false), "暂无日均成本")
        let idle = try ItemFixture.item(["active": "idle"])
        XCTAssertEqual(idle.dailyText(hidden: false), "¥8.50/天")
        XCTAssertEqual(idle.dailyText(hidden: true), "••••")
        let sold = try ItemFixture.item(["active": "sold", #""closedDate":null"#: #""closedDate":1790352000000"#,
                                        #""salePriceCents":null"#: #""salePriceCents":8515"#,
                                        ":8500": ":-15", #""dailyCostCents":850"#: #""dailyCostCents":-1"#])
        XCTAssertEqual(sold.dailyText(hidden: false), "¥-0.01/天")
        XCTAssertThrowsError(try LedgerItemDraft(action: .sell, item: sold).request(userID: "fixture"))
        XCTAssertEqual(try LedgerItemDraft(action: .cost, item: sold).request(userID: "fixture").body["salePriceCents"],
                       .integer(8515))
    }

    func testLargestPriceKeepsExactDailyAndDepreciationCents() throws {
        let maximum = try ItemFixture.item([
            #""purchasePriceCents":10000"#: #""purchasePriceCents":9007199254740991"#,
            #""refundCents":2000"#: #""refundCents":0"#, #""repairCents":500"#: #""repairCents":0"#,
            #""heldDays":10"#: #""heldDays":9"#, #""residualCents":1000"#: #""residualCents":0"#,
            #""netCostCents":8500"#: #""netCostCents":9007199254740991"#,
            #""dailyCostCents":850"#: #""dailyCostCents":1000799917193443"#,
            #""estimatedValueCents":7300"#: #""estimatedValueCents":8196551321814302"#,
            #""depreciatedCents":700"#: #""depreciatedCents":810647932926689"#
        ])
        XCTAssertEqual(maximum.dailyCostCents, 1_000_799_917_193_443)
        XCTAssertEqual(maximum.cost?.depreciatedCents, 810_647_932_926_689)
    }

    func testRejectsInconsistentCostsAndUnrelatedSuccess() throws {
        for changes in [[":7300": ":7301"], [":700": ":0"], [":8500": ":1000"],
                        ["manual": "linked"], [#""heldDays":10"#: #""heldDays":0"#]] {
            XCTAssertThrowsError(try ItemFixture.item(changes))
        }
        let draft = LedgerItemDraft(action: .cost, item: try ItemFixture.item())
        let request = try draft.request(userID: "fixture")
        XCTAssertThrowsError(try request.check(ItemFixture.item()))
        let unrelated = try ItemFixture.item(["item-one": "item-two", #""updatedAt":5"#: #""updatedAt":6"#])
        XCTAssertThrowsError(try request.check(unrelated))
    }

    func testClosingAndStatusRequestsPreserveOriginalVersion() throws {
        let item = try ItemFixture.item()
        for action in [LedgerItemAction.sell, .retire, .idle] {
            var draft = LedgerItemDraft(action: action, item: item)
            draft.date = ItemFixture.endDate.addingTimeInterval(20)
            draft.sale = "60.01"
            let write = try draft.request(userID: "fixture")
            XCTAssertEqual(write.body["expectedUpdatedAt"], .integer(5))
            XCTAssertEqual(write.body["expectedRefundCents"], .integer(2000))
            XCTAssertEqual(write.body["expectedUserId"], .string("fixture"))
            XCTAssertEqual(write.body["salePriceCents"], action == .sell ? .integer(6001) : .null)
            if action != .idle {
                XCTAssertEqual(write.body["closedDate"], .integer(ItemFixture.endDay))
                draft.date = ItemFixture.purchaseDate.addingTimeInterval(-1)
                XCTAssertThrowsError(try draft.request(userID: "fixture"))
            } else {
                XCTAssertEqual(write.method, "PATCH")
                XCTAssertEqual(write.body["status"], .string("idle"))
            }
        }
    }
}

final class LedgerItemEditorStoreTests: LedgerBillTestCase {
    @MainActor func testCreateTimeoutReadsOnlyOriginalReceiptAndNotifiesOnce() async throws {
        let client = try api()
        defer { client.invalidate() }
        let scope = client.baseURL.absoluteString + "|fixture"
        let store = LedgerItemEditorStore(api: client, userID: "fixture", draft: ItemFixture.creation())
        var calls: [String] = []
        var operationID = ""
        CoreMockURLProtocol.setHandler { request in
            let path = try XCTUnwrap(request.url?.path)
            calls.append(path)
            if path == "/api/v1/items" {
                XCTAssertEqual(request.httpMethod, "POST")
                operationID = try XCTUnwrap(Self.body(request)["operationId"].stringValue)
                throw URLError(.timedOut)
            }
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(path, "/api/v1/financial-planning/operations/" + operationID)
            return try Self.respond(request, """
            {"operationId":"\(operationID)","method":"POST","resource":"/api/v1/items",
             "statusCode":201,"response":\(ItemFixture.json)}
            """)
        }
        let other = await store.save(scope: scope + "2")
        XCTAssertFalse(other)
        XCTAssertTrue(calls.isEmpty)
        let first = await store.save(scope: scope)
        XCTAssertFalse(first)
        XCTAssertTrue(store.frozen)
        let duplicate = await store.save(scope: scope)
        XCTAssertFalse(duplicate)
        XCTAssertEqual(client.ledgerRevision, 0)
        let found = await store.save(scope: scope, checking: true)
        XCTAssertTrue(found)
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(client.ledgerRevision, 1)
    }

    @MainActor func testCostSaveConflictOrWrongItemFreezesUntilRefresh() async throws {
        let client = try api()
        defer { client.invalidate() }
        let scope = client.baseURL.absoluteString + "|fixture"
        for status in [409, 404, 200] {
            let draft = LedgerItemDraft(action: .cost, item: try ItemFixture.item())
            let store = LedgerItemEditorStore(api: client, userID: "fixture", draft: draft)
            var calls = 0
            CoreMockURLProtocol.setHandler { request in
                calls += 1
                XCTAssertEqual(request.httpMethod, "PUT")
                XCTAssertEqual(request.url?.path, "/api/v1/items/item-one/cost")
                XCTAssertEqual(try Self.body(request)["expectedUpdatedAt"], .integer(5))
                return try Self.respond(request, ItemFixture.text(["item-one": "item-two"]), status: status)
            }
            let first = await store.save(scope: scope)
            XCTAssertFalse(first)
            XCTAssertTrue(store.frozen)
            XCTAssertNotNil(store.error)
            let second = await store.save(scope: scope)
            XCTAssertFalse(second)
            XCTAssertEqual(calls, 1)
        }
        XCTAssertEqual(client.ledgerRevision, 0)
    }

    @MainActor func testCostSaveChecksChangedValuesAndSessionBeforeBroadcast() async throws {
        let client = try api()
        defer { client.invalidate() }
        let scope = client.baseURL.absoluteString + "|fixture"
        let draft = LedgerItemDraft(action: .cost, item: try ItemFixture.item())
        let store = LedgerItemEditorStore(api: client, userID: "fixture", draft: draft)
        store.draft.repair = "6"
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(try Self.body(request)["repairCents"], .integer(600))
            let response = ItemFixture.text([#""updatedAt":5"#: #""updatedAt":6"#, ":500": ":600",
                                             ":8500": ":8600", #""dailyCostCents":850"#: #""dailyCostCents":860"#])
            return try Self.respond(request, response)
        }
        let saved = await store.save(scope: scope)
        XCTAssertTrue(saved)
        XCTAssertEqual(client.ledgerRevision, 1)
        client.invalidate()
        let expired = LedgerItemEditorStore(api: client, userID: "fixture", draft: draft)
        let accepted = await expired.save(scope: scope)
        XCTAssertFalse(accepted)
        XCTAssertEqual(client.ledgerRevision, 1)
    }
}

#if canImport(SwiftUI)
import SwiftUI

extension LedgerItemEditorStoreTests {
    @MainActor func testItemCostAt375PointsWithPrivacyAndLargeText() async throws {
        let item = try ItemFixture.item()
        for hidden in [false, true] {
            try await captureJizhangPreview(hidden ? "items-hidden" : "items-cost-375",
                                            appearance: hidden ? .light : .dark, captureBottom: !hidden) {
                ScrollView {
                    LedgerItemCostCard(item: item, hidden: hidden, editable: true) { _ in }
                        .padding()
                }.environment(\.dynamicTypeSize, .accessibility1)
            }
        }
        let client = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { client.invalidate(); privacy.isBalanceHidden = previous }
        privacy.isBalanceHidden = false
        try await captureJizhangPreview("items-edit-375", wrapsInNavigationStack: false) {
            LedgerItemEditor(api: client, userID: "fixture", draft: LedgerItemDraft(action: .cost, item: item),
                             metadata: .empty)
                .environment(\.jizhangAccountScope, client.baseURL.absoluteString + "|fixture")
        }
    }
}
#endif
