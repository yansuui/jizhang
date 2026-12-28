import SwiftUI
import XCTest
@testable import Jizhang

final class LedgerEditorAuditTests: XCTestCase {
    override func tearDown() {
        EditorAuditProtocol.configure(nil)
        super.tearDown()
    }

    @MainActor
    func testLoadedAmountStartsFreshButActivelyTypedTwoDecimalsRejectAnotherDigit() {
        let store = LedgerTransactionEditorStore(transaction: expense(amountCents: 1_234))
        XCTAssertTrue(store.applyKeypad(.digit(5)))
        XCTAssertEqual(store.draft.amount, "5")
        XCTAssertTrue(store.applyKeypad(.decimal))
        XCTAssertTrue(store.applyKeypad(.digit(6)))
        XCTAssertTrue(store.applyKeypad(.digit(7)))
        XCTAssertFalse(store.applyKeypad(.digit(8)), "A rejected key must not count as an accepted tap")
        XCTAssertEqual(store.draft.amount, "5.67")
    }

    @MainActor
    func testQuickAmountCanContinueArithmeticAndResultStartsFreshOnNextDigit() {
        let store = LedgerTransactionEditorStore()
        XCTAssertTrue(store.setAmount(cents: 1_234))
        XCTAssertTrue(store.applyKeypad(.plus))
        XCTAssertTrue(store.applyKeypad(.digit(2)))
        XCTAssertEqual(store.draft.amount, "12.34+2")
        XCTAssertTrue(store.commitAmountExpression())
        XCTAssertEqual(store.draft.amount, "14.34")
        XCTAssertTrue(store.applyKeypad(.digit(9)))
        XCTAssertEqual(store.draft.amount, "9")
        XCTAssertTrue(store.setAmount(cents: 5_000))
        XCTAssertTrue(store.applyKeypad(.decimal))
        XCTAssertEqual(store.draft.amount, "0.")
        XCTAssertTrue(store.applyKeypad(.digit(5)))
        XCTAssertEqual(store.draft.amount, "0.5")
    }

    @MainActor
    func testBackspaceOptsIntoEditingLoadedAmountAndClearResetsInputIntent() {
        let store = LedgerTransactionEditorStore(transaction: expense(amountCents: 1_234))
        XCTAssertTrue(store.applyKeypad(.backspace))
        XCTAssertEqual(store.draft.amount, "12.3")
        XCTAssertTrue(store.applyKeypad(.digit(5)))
        XCTAssertEqual(store.draft.amount, "12.35")
        XCTAssertTrue(store.applyKeypad(.clear))
        XCTAssertEqual(store.draft.amount, "")
        XCTAssertFalse(store.applyKeypad(.clear))
        XCTAssertFalse(store.applyKeypad(.backspace))
        XCTAssertFalse(store.applyKeypad(.plus))
        XCTAssertTrue(store.applyKeypad(.digit(7)))
        XCTAssertEqual(store.draft.amount, "7")
    }

    @MainActor
    func testRejectedKeyDoesNotConsumeReplacementIntentOrClearAmountError() {
        let store = LedgerTransactionEditorStore()
        store.draft.amount = "12+"
        XCTAssertFalse(store.commitAmountExpression())
        let error = store.error
        XCTAssertFalse(store.applyKeypad(.plus))
        XCTAssertEqual(store.error, error)
        XCTAssertEqual(store.draft.amount, "12+")
        XCTAssertTrue(store.applyKeypad(.digit(3)))
        XCTAssertNil(store.error)
        XCTAssertTrue(store.commitAmountExpression())
        XCTAssertFalse(store.applyKeypad(.digit(10)))
        XCTAssertTrue(store.applyKeypad(.digit(4)))
        XCTAssertEqual(store.draft.amount, "4")
    }

    func testAmountFilterAllowsIncompleteEditsWithoutRoundingOrStrippingInvalidPaste() throws {
        for valid in ["", "0", "0.", ".", ".5", "12.", "12.3", "12.34", "12.34+", "12.34+0.", "12+.",
                      "12.34-4.56", " 1 + 2.5 - 0.5 ", "90071992547409.91"] {
            XCTAssertTrue(LedgerAmountInput.acceptsEditingText(valid), valid)
        }
        for invalid in ["12.345", "12.34+5.678", "12..3", "12++3", "1e2", "¥12.34",
                        "1,234.56", "12abc34", "90071992547409.92", "90071992547410"] {
            XCTAssertFalse(LedgerAmountInput.acceptsEditingText(invalid), invalid)
        }
        let twentyTerms = Array(repeating: "1", count: 20).joined(separator: "+")
        XCTAssertTrue(LedgerAmountInput.acceptsEditingText(twentyTerms))
        XCTAssertFalse(LedgerAmountInput.acceptsEditingText(twentyTerms + "+1"))
        XCTAssertEqual(try LedgerAmountExpression.cents("90071992547409.91-90071992547409.90"), 1)
        XCTAssertThrowsError(try LedgerAmountExpression.cents("90071992547409.91+0.01"))
    }

    @MainActor
    func testNativeAmountBindingPreservesValidCursorEditsAndRejectsInvalidProposal() {
        let store = LedgerTransactionEditorStore()
        XCTAssertTrue(store.updateAmountFromTextInput("12.34"))
        XCTAssertFalse(store.updateAmountFromTextInput("12.345"))
        XCTAssertEqual(store.draft.amount, "12.34")
        XCTAssertTrue(store.updateAmountFromTextInput("102.34"), "Inserting an integer digit is a valid cursor edit")
        XCTAssertTrue(store.updateAmountFromTextInput("102."))
        XCTAssertEqual(store.draft.amount, "102.")
        XCTAssertTrue(store.updateAmountFromTextInput("102.3＋2.25"))
        XCTAssertEqual(store.draft.amount, "102.3+2.25")
        XCTAssertFalse(store.updateAmountFromTextInput("102.3+2.256"))
        XCTAssertEqual(store.draft.amount, "102.3+2.25")
        XCTAssertTrue(store.updateAmountFromTextInput(""))
        XCTAssertTrue(store.updateAmountFromTextInput("."))
        XCTAssertEqual(store.draft.amount, "0.")
        XCTAssertTrue(store.updateAmountFromTextInput("0.5+"))
        XCTAssertTrue(store.updateAmountFromTextInput("0.5+."))
        XCTAssertEqual(store.draft.amount, "0.5+0.")
    }

    @MainActor
    func testNativeLoadedQuickAndEvaluatedAmountsUseIntentNotDecimalCount() {
        let store = LedgerTransactionEditorStore(transaction: expense(amountCents: 1_234))
        XCTAssertTrue(store.updateAmountFromTextInput("12.345"))
        XCTAssertEqual(store.draft.amount, "5")
        XCTAssertTrue(store.setAmount(cents: 1_234))
        XCTAssertTrue(store.updateAmountFromTextInput("12.3"), "Deleting a digit explicitly starts editing the loaded value")
        XCTAssertTrue(store.updateAmountFromTextInput("12.35"))
        XCTAssertEqual(store.draft.amount, "12.35")
        XCTAssertTrue(store.setAmount(cents: 1_234))
        XCTAssertTrue(store.updateAmountFromTextInput("102.34"), "A mid-string edit must not be replaced by its last digit")
        XCTAssertEqual(store.draft.amount, "102.34")
        XCTAssertTrue(store.appendAmountOperator("+"))
        XCTAssertTrue(store.updateAmountFromTextInput("102.34+2"))
        XCTAssertTrue(store.commitAmountExpression())
        XCTAssertEqual(store.draft.amount, "104.34")
        XCTAssertTrue(store.updateAmountFromTextInput("104.349"))
        XCTAssertEqual(store.draft.amount, "9")
    }

    @MainActor
    func testKeypadAllowsSafeIntegerBoundaryAndRejectsExcessTerms() throws {
        let store = LedgerTransactionEditorStore()
        for digit in [9, 0, 0, 7, 1, 9, 9, 2, 5, 4, 7, 4, 0, 9] {
            XCTAssertTrue(store.applyKeypad(.digit(digit)))
        }
        XCTAssertTrue(store.applyKeypad(.decimal))
        XCTAssertTrue(store.applyKeypad(.digit(9)))
        XCTAssertTrue(store.applyKeypad(.digit(1)))
        XCTAssertEqual(try LedgerAmountExpression.cents(store.draft.amount), 9_007_199_254_740_991)
        XCTAssertFalse(store.applyKeypad(.digit(2)))
        store.draft.amount = Array(repeating: "1", count: 20).joined(separator: "+")
        XCTAssertFalse(store.applyKeypad(.plus))
        XCTAssertEqual(try LedgerAmountExpression.cents(store.draft.amount), 2_000)
    }

    @MainActor
    func testCatalogCreationsPostToTheirOwnEndpointsAndRefreshOnlyOnValidReceipts() async throws {
        let api = try client()
        defer { api.invalidate() }
        EditorAuditProtocol.configure { transport in
            XCTAssertEqual(transport.request.httpMethod, "POST")
            let body = transport.body()
            switch transport.request.url?.path {
            case "/api/v1/categories":
                XCTAssertEqual(body["type"] as? Int, 0)
                XCTAssertEqual(body["parentId"] as? String, "food")
                XCTAssertEqual(body["name"] as? String, "早餐")
                transport.respond(["id": "breakfast", "name": "早餐", "type": 0, "parentId": "food",
                                   "icon": "other", "color": 0, "isBuiltin": false], status: 201)
            case "/api/v1/tags/hierarchy":
                XCTAssertNil(body["parentId"])
                XCTAssertNil(body["type"])
                transport.respond(["id": "trip", "name": "出差", "parentId": NSNull(), "count": 0], status: 201)
            default:
                XCTFail("Unexpected catalog route")
                transport.respond([:], status: 404)
            }
        }
        var category = LedgerCatalogDraft(categories: [
            LedgerCategory(id: "food", name: "餐饮", type: 0, parentId: nil, icon: "food", color: 0, isBuiltin: true)
        ])
        category.name = " 早餐 "
        category.parentID = "food"
        try await category.create(api: api)
        XCTAssertEqual(api.ledgerRevision, 1)
        var tag = LedgerCatalogDraft(tags: [])
        tag.name = "出差"
        try await tag.create(api: api)
        XCTAssertEqual(api.ledgerRevision, 2)
        tag.name = "另一个标签"
        do {
            try await tag.create(api: api)
            XCTFail("A mismatched receipt must not close the editor as a successful save")
        } catch let error as APIError {
            XCTAssertEqual(error, .invalidResponse)
        }
        XCTAssertEqual(api.ledgerRevision, 2)
    }

    @MainActor
    func testOrdinaryIncomeFromPlanPostsATransactionWithoutCreatingSalary() async throws {
        let api = try client()
        defer { api.invalidate() }
        let writes = EditorAuditWrites()
        EditorAuditProtocol.configure { transport in
            if transport.request.httpMethod == "POST" {
                XCTAssertEqual(transport.request.url?.path, "/api/v1/transactions")
                let body = transport.body()
                writes.append(body)
                transport.respond(Self.savedRow(body, id: "ordinary"))
            } else { Self.metadata(transport) }
        }
        let store = LedgerTransactionEditorStore(initialType: .income)
        await store.load(api: api)
        XCTAssertEqual(store.editorMode, .income)
        XCTAssertEqual(store.draft.categoryId, "income")
        XCTAssertFalse(store.hasUnsavedChanges)
        store.draft.amount = "12.50"
        let saved = await store.save(api: api)
        XCTAssertTrue(saved)
        XCTAssertEqual(writes.count, 1)
        let body = try XCTUnwrap(writes.values.first)
        XCTAssertEqual(body["type"] as? Int, 1)
        XCTAssertEqual(body["isRefund"] as? Bool, false)
        XCTAssertEqual(body["amountCents"] as? Int, 1250)
        XCTAssertNil(body["expectedFundConfigRevision"])
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor
    func testNextEntryEvaluatesSavesAndResetsInOneActionWithDistinctOperationIDs() async throws {
        let api = try client()
        defer { api.invalidate() }
        let writes = EditorAuditWrites()
        EditorAuditProtocol.configure { transport in
            if transport.request.httpMethod == "POST" {
                let body = transport.body()
                writes.append(body)
                transport.respond(Self.savedRow(body, id: "created-\(writes.count)"))
            } else { Self.metadata(transport) }
        }
        let store = LedgerTransactionEditorStore()
        await store.load(api: api)
        XCTAssertTrue(store.ready)
        XCTAssertFalse(store.hasUnsavedChanges, "Loading defaults alone is not a dirty draft")
        let date = store.draft.date
        store.draft.note = "保留到提交"
        store.draft.tags = "测试"
        let keys: [LedgerKeypadKey] = [.digit(1), .digit(2), .decimal, .digit(5), .plus, .digit(2), .decimal, .digit(2), .digit(5)]
        for key in keys {
            XCTAssertTrue(store.applyKeypad(key))
        }
        XCTAssertEqual(store.draft.amount, "12.5+2.25")
        let saved = await store.saveAndResetForNextEntry(api: api)
        XCTAssertTrue(saved)
        XCTAssertEqual(writes.count, 1, "Next-entry must not stop at = or send two writes")
        XCTAssertEqual(writes.values[0]["amountCents"] as? Int, 1_475)
        XCTAssertEqual(writes.values[0]["note"] as? String, "保留到提交")
        XCTAssertEqual(store.draft.amount, "")
        XCTAssertEqual(store.draft.note, "")
        XCTAssertEqual(store.draft.tags, "")
        XCTAssertEqual(store.draft.categoryId, "food")
        XCTAssertEqual(store.draft.accountId, "cash")
        XCTAssertEqual(store.draft.date, date)
        XCTAssertFalse(store.hasUnsavedChanges)
        XCTAssertTrue(store.applyKeypad(.digit(3)))
        let second = await store.saveAndResetForNextEntry(api: api)
        XCTAssertTrue(second)
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes.values[1]["amountCents"] as? Int, 300)
        let firstID = try XCTUnwrap(writes.values[0]["operationId"] as? String)
        let secondID = try XCTUnwrap(writes.values[1]["operationId"] as? String)
        XCTAssertNotNil(UUID(uuidString: firstID))
        XCTAssertNotNil(UUID(uuidString: secondID))
        XCTAssertNotEqual(firstID, secondID)
        XCTAssertEqual(api.ledgerRevision, 2)
    }

    @MainActor
    func testFailedNextEntryRetainsExpressionNoteAndRefundSelection() async throws {
        let api = try client()
        defer { api.invalidate() }
        let writes = EditorAuditWrites()
        EditorAuditProtocol.configure { transport in
            if transport.request.httpMethod == "POST" {
                writes.append(transport.body())
                transport.respond(["error": ["code": "INVALID_AMOUNT"]], status: 400)
            } else { Self.metadata(transport) }
        }
        let store = LedgerTransactionEditorStore()
        await store.load(api: api)
        store.selectMode(.refund)
        store.toggleRefundSource(expense())
        store.updateAmountFromTextInput("12.5+2.25")
        store.draft.tags = "退款"
        let before = store.draft
        let saved = await store.saveAndResetForNextEntry(api: api)
        XCTAssertFalse(saved)
        XCTAssertEqual(store.draft, before)
        XCTAssertEqual(writes.count, 1)
        XCTAssertNotNil(store.error)
        XCTAssertTrue(store.hasUnsavedChanges)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor
    func testNextRefundEntrySavesEvaluatedCentsAndClearsOnlyEntrySpecificFields() async throws {
        let api = try client()
        defer { api.invalidate() }
        let writes = EditorAuditWrites()
        EditorAuditProtocol.configure { transport in
            if transport.request.httpMethod == "POST" {
                let body = transport.body()
                writes.append(body)
                transport.respond(Self.savedRow(body, id: "refund-created"))
            } else { Self.metadata(transport) }
        }
        let store = LedgerTransactionEditorStore()
        await store.load(api: api)
        store.selectMode(.refund)
        let original = expense(id: "source", amountCents: 10_000, note: "预付费")
        store.toggleRefundSource(original)
        XCTAssertTrue(store.setAmount(cents: 1_234))
        XCTAssertTrue(store.appendAmountOperator("+"))
        XCTAssertTrue(store.applyKeypad(.digit(2)))
        let date = store.draft.date
        let saved = await store.saveAndResetForNextEntry(api: api)
        XCTAssertTrue(saved)
        XCTAssertEqual(writes.count, 1)
        let body = try XCTUnwrap(writes.values.first)
        XCTAssertEqual(body["amountCents"] as? Int, 1_434)
        XCTAssertEqual(body["type"] as? Int, 1)
        XCTAssertEqual(body["isRefund"] as? Bool, true)
        XCTAssertEqual(body["refundLinkedTxIds"] as? [String], ["source"])
        XCTAssertEqual(body["note"] as? String, "退款：预付费")
        XCTAssertTrue(body["fundPurpose"] is NSNull)
        XCTAssertEqual(original.amountCents, 10_000, "The client must not rewrite original expense money")
        XCTAssertEqual(store.editorMode, .refund)
        XCTAssertEqual(store.draft.categoryId, "refund")
        XCTAssertEqual(store.draft.accountId, "bank")
        XCTAssertEqual(store.draft.date, date)
        XCTAssertEqual(store.draft.refundLinkedTxIds, [])
        XCTAssertEqual(store.draft.amount, "")
        XCTAssertEqual(store.draft.note, "")
        XCTAssertFalse(store.hasUnsavedChanges)
    }

    @MainActor
    func testAmbiguousNextEntryRetainsDraftAndReplaysIdenticalOperationAndPayload() async throws {
        let api = try client()
        defer { api.invalidate() }
        let writes = EditorAuditWrites()
        EditorAuditProtocol.configure { transport in
            if transport.request.httpMethod == "POST" {
                let body = transport.body()
                writes.append(body)
                if writes.count == 1 { transport.fail(URLError(.networkConnectionLost)) }
                else if writes.count == 2 { transport.respond(["error": ["code": "RATE_LIMITED"]], status: 429) }
                else { transport.respond(Self.savedRow(body, id: "confirmed")) }
            } else { Self.metadata(transport) }
        }
        let store = LedgerTransactionEditorStore()
        await store.load(api: api)
        store.updateAmountFromTextInput("12.5+2.25")
        store.draft.note = "保持原提交"
        let draft = store.draft
        let first = await store.saveAndResetForNextEntry(api: api)
        XCTAssertFalse(first)
        XCTAssertEqual(store.draft, draft)
        XCTAssertTrue(store.awaitingReconciliation)
        let accidentalNext = await store.saveAndResetForNextEntry(api: api)
        XCTAssertFalse(accidentalNext)
        XCTAssertEqual(writes.count, 1, "A frozen submission cannot create a new next-entry operation")
        let throttled = await store.save(api: api, retryPending: true)
        XCTAssertFalse(throttled)
        XCTAssertTrue(store.awaitingReconciliation, "Throttling a retry says nothing about the first POST")
        XCTAssertEqual(store.draft, draft)
        XCTAssertFalse(store.applyKeypad(.clear))
        XCTAssertEqual(api.ledgerRevision, 0)
        let replayed = await store.save(api: api, retryPending: true)
        XCTAssertTrue(replayed)
        let requests = writes.values
        XCTAssertEqual(requests.count, 3)
        let operationID = try XCTUnwrap(requests.first?["operationId"] as? String)
        for request in requests {
            XCTAssertEqual(request["operationId"] as? String, operationID)
            XCTAssertEqual(request["amountCents"] as? Int, 1_475)
            XCTAssertEqual(request["note"] as? String, "保持原提交")
        }
        XCTAssertEqual(api.ledgerRevision, 1)
        store.resetForNextEntry()
        XCTAssertEqual(store.draft.amount, "")
    }

    @MainActor
    func testConflictBlocksInputUntilRefreshAndRebasesDirtyDraftWithoutDiscardingEdits() async throws {
        let api = try client()
        defer { api.invalidate() }
        let reads = EditorAuditWrites()
        EditorAuditProtocol.configure { transport in
            switch transport.request.url?.path {
            case "/api/v1/financial-planning/bill-purposes/original":
                transport.respond(["billPurpose": ["transactionId": "original", "transactionToken": String(repeating: "a", count: 64),
                                                  "fundPurposeRevision": 2, "fundPurpose": NSNull()]])
            case "/api/v1/transactions/original":
                if transport.request.httpMethod == "PATCH" {
                    transport.respond(["error": ["code": "FINANCIAL_SOURCE_CHANGED"]], status: 409)
                } else {
                    reads.append([:])
                    var row = Self.row(id: "original")
                    row["accountId"] = "bank"
                    row["amountCents"] = reads.count == 1 ? 1_234 : 2_000
                    row["note"] = reads.count == 1 ? "测试消费" : "他端备注"
                    transport.respond(row)
                }
            default: Self.metadata(transport)
            }
        }
        let store = LedgerTransactionEditorStore(transaction: expense(amountCents: 1_234))
        await store.load(api: api)
        XCTAssertFalse(store.hasUnsavedChanges)
        store.draft.note = "我的未保存修改"
        let saved = await store.save(api: api)
        XCTAssertFalse(saved)
        XCTAssertFalse(store.ready)
        XCTAssertFalse(store.applyKeypad(.digit(5)))
        XCTAssertFalse(store.updateAmountFromTextInput("50"))
        XCTAssertFalse(store.toggleRefundSource(expense(id: "another")))
        XCTAssertEqual(store.exitDisposition, .confirmDiscard)
        await store.load(api: api)
        XCTAssertTrue(store.ready)
        XCTAssertEqual(store.draft.note, "我的未保存修改")
        XCTAssertEqual(store.draft.amount, "20.00")
        XCTAssertEqual(store.conflictSource?.note, "他端备注")
        XCTAssertTrue(store.hasUnsavedChanges)
        XCTAssertTrue(store.applyKeypad(.digit(5)), "Refreshed, untouched amount is a loaded value, not active typing")
        XCTAssertEqual(store.draft.amount, "5")
    }

    @MainActor
    func testRejectedCreateConflictUnlocksAfterReloadWithoutResettingDraft() async throws {
        let api = try client()
        defer { api.invalidate() }
        let writes = EditorAuditWrites()
        EditorAuditProtocol.configure { transport in
            if transport.request.httpMethod == "POST" {
                let body = transport.body()
                writes.append(body)
                if writes.count == 1 {
                    transport.respond(["error": ["code": "FINANCIAL_SOURCE_CHANGED"]], status: 409)
                } else { transport.respond(Self.savedRow(body, id: "created")) }
            } else { Self.metadata(transport) }
        }
        let store = LedgerTransactionEditorStore()
        await store.load(api: api)
        store.updateAmountFromTextInput("12.34")
        store.draft.note = "保留草稿"
        let before = store.draft
        let rejected = await store.saveAndResetForNextEntry(api: api)
        XCTAssertFalse(rejected)
        XCTAssertFalse(store.ready)
        XCTAssertFalse(store.applyKeypad(.backspace))
        await store.load(api: api)
        XCTAssertTrue(store.ready)
        XCTAssertEqual(store.draft, before)
        XCTAssertTrue(store.applyKeypad(.backspace))
        XCTAssertTrue(store.applyKeypad(.digit(5)))
        XCTAssertEqual(store.draft.amount, "12.35")
        let saved = await store.saveAndResetForNextEntry(api: api)
        XCTAssertTrue(saved)
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes.values[1]["amountCents"] as? Int, 1_235)
        XCTAssertEqual(writes.values[1]["note"] as? String, "保留草稿")
    }

    @MainActor
    func testReopenedEditKeepsItsBaselineAfterAnAmbiguousWriteThenAConflict() async throws {
        let api = try client()
        defer { api.invalidate() }
        let writes = EditorAuditWrites()
        EditorAuditProtocol.configure { transport in
            switch transport.request.url?.path {
            case "/api/v1/financial-planning/bill-purposes/original":
                transport.respond(["billPurpose": ["transactionId": "original", "transactionToken": String(repeating: "a", count: 64),
                                                  "fundPurposeRevision": writes.count, "fundPurpose": NSNull()]])
            case "/api/v1/transactions/original":
                if transport.request.httpMethod == "PATCH" {
                    writes.append(transport.body())
                    if writes.count == 1 { transport.fail(URLError(.timedOut)) }
                    else { transport.respond(["error": ["code": "FINANCIAL_SOURCE_CHANGED"]], status: 409) }
                } else {
                    var row = Self.row(id: "original")
                    row["amountCents"] = writes.count == 0 ? 1_234 : 2_345
                    transport.respond(row)
                }
            default: Self.metadata(transport)
            }
        }
        let first = LedgerTransactionEditorStore(transaction: expense())
        await first.load(api: api)
        first.draft.note = "我的草稿"
        let saved = await first.save(api: api)
        XCTAssertFalse(saved)
        let reopened = LedgerTransactionEditorStore(transaction: expense())
        await reopened.load(api: api)
        XCTAssertTrue(reopened.awaitingReconciliation)
        let retried = await reopened.save(api: api, retryPending: true)
        XCTAssertFalse(retried)
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes.values.first?["operationId"] as? String, writes.values.last?["operationId"] as? String)
        await reopened.load(api: api)
        XCTAssertTrue(reopened.ready)
        XCTAssertEqual(reopened.draft.note, "我的草稿")
        XCTAssertEqual(reopened.draft.amount, "23.45")
        XCTAssertNotNil(reopened.conflictSource)
        XCTAssertEqual(reopened.exitDisposition, .confirmDiscard)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor
    func testPickingInactiveRefundAccountNeverFallsBackToDefaultCash() async throws {
        let api = try client()
        defer { api.invalidate() }
        let writes = EditorAuditWrites()
        EditorAuditProtocol.configure { transport in
            if transport.request.httpMethod == "POST" {
                writes.append(transport.body())
                transport.respond(Self.savedRow(transport.body(), id: "refund-created"))
            } else { Self.metadata(transport) }
        }
        let store = LedgerTransactionEditorStore()
        await store.load(api: api)
        XCTAssertEqual(store.draft.accountId, "cash")
        store.selectMode(.refund)
        store.setAmount(cents: 500)
        store.toggleRefundSource(expense(accountId: "archived"))
        XCTAssertNotNil(store.error)
        let rejected = await store.save(api: api)
        XCTAssertFalse(rejected)
        XCTAssertEqual(writes.count, 0)
        store.draft.accountId = "bank"
        let saved = await store.save(api: api)
        XCTAssertTrue(saved)
        XCTAssertEqual(writes.values.first?["accountId"] as? String, "bank")
    }

    @MainActor
    func testClearedRefundSelectionDoesNotReappearAfterModeSwitch() {
        let store = LedgerTransactionEditorStore()
        store.selectMode(.refund)
        store.toggleRefundSource(expense(note: "旧原单"))
        store.selectMode(.income)
        store.selectMode(.refund)
        XCTAssertEqual(store.draft.refundLinkedTxIds, ["original"])
        store.clearRefundSources()
        store.selectMode(.expense)
        store.selectMode(.refund)
        XCTAssertTrue(store.draft.refundLinkedTxIds.isEmpty)
        store.toggleRefundSource(expense(id: "next", note: "新原单"))
        XCTAssertEqual(store.draft.note, "退款：新原单")
        store.draft.note = "用户填写"
        store.removeRefundSource(id: "next")
        store.toggleRefundSource(expense())
        XCTAssertEqual(store.draft.note, "用户填写")
    }

    private func sharedSource(_ id: String, amount: Int, share: Int?, state: String,
                              receiptID: String = "shared") throws -> LedgerTransaction {
        var row = Self.row(id: id)
        row["amountCents"] = amount
        var summary: [String: Any] = ["refundCount": 1, "totalRefundCents": 3000, "hasSharedRefund": true,
                                      "attributedRefundCents": share ?? 0, "remainingRefundableCents": NSNull()]
        if state == "split", let share { summary["remainingRefundableCents"] = amount - share }
        row["refundSummary"] = summary
        var detail: [String: Any] = ["id": receiptID, "amountCents": 3000, "note": "合并退款", "date": 100,
                                     "originalCount": 2, "attribution": state]
        detail["attributedCents"] = share
        row["refundDetails"] = [detail]
        return try JSONDecoder().decode(LedgerTransaction.self, from: JSONSerialization.data(withJSONObject: row))
    }

    func testSharedRefundOnlyOffersCombinedRemainderForCompleteGroup() throws {
        let a = try sharedSource("a", amount: 6000, share: nil, state: "shared")
        let b = try sharedSource("b", amount: 4000, share: nil, state: "shared")
        let c = expense(id: "c", amountCents: 2000)
        for source in [a, b] {
            XCTAssertEqual(source.refundSummary?.originalText(), "多单共享，待核对")
            XCTAssertEqual(source.refundDetails?.first?.receiptText, "整笔 ¥30.00 · 待核对")
            XCTAssertFalse(RefundQuickAmountCalculator.options(for: [source]).contains { ["last", "remaining"].contains($0.id) })
        }
        XCTAssertEqual(RefundQuickAmountCalculator.options(for: [a, b]).first { $0.id == "remaining" }?.cents, 7000)
        XCTAssertFalse(RefundQuickAmountCalculator.options(for: [a, c]).contains { $0.id == "remaining" })
        XCTAssertTrue(RefundQuickAmountCalculator.options(for: [a, a]).isEmpty)
        let partial = try sharedSource("a", amount: 6000, share: 1800, state: "review")
        XCTAssertEqual(partial.refundSummary?.originalText(), "多单共享，待核对 · 本单已确认 ¥18.00")
        XCTAssertFalse(RefundQuickAmountCalculator.options(for: [partial, b]).contains { $0.id == "remaining" })
    }

    func testConfirmedSharesDriveOriginalSummaryLastAndRemainingAmounts() throws {
        let a = try sharedSource("a", amount: 6000, share: 1800, state: "split")
        let b = try sharedSource("b", amount: 4000, share: 1200, state: "split")
        XCTAssertEqual(a.refundSummary?.originalText(), "本单已退 ¥18.00 · 剩余 ¥42.00")
        XCTAssertEqual(b.refundSummary?.originalText(), "本单已退 ¥12.00 · 剩余 ¥28.00")
        XCTAssertEqual(a.refundDetails?.first?.receiptText, "整笔 ¥30.00 · 本单 ¥18.00")
        for source in [a, b] {
            let options = RefundQuickAmountCalculator.options(for: [source])
            XCTAssertEqual(options.first { $0.id == "last" }?.cents, source.refundSummary?.attributedRefundCents)
            XCTAssertEqual(options.first { $0.id == "remaining" }?.cents, source.refundSummary?.remainingRefundableCents)
        }
        XCTAssertEqual(RefundQuickAmountCalculator.options(for: [a, b]).first { $0.id == "remaining" }?.cents, 7000)
        let unrelated = expense(id: "unrelated", amountCents: 2000)
        XCTAssertEqual(RefundQuickAmountCalculator.options(for: [a, unrelated]).first { $0.id == "remaining" }?.cents, 6200)
        let stale = try sharedSource("b", amount: 4000, share: 1100, state: "split")
        XCTAssertFalse(RefundQuickAmountCalculator.options(for: [a, stale]).contains { $0.id == "remaining" })
    }

    func testRefreshedListDropsStaleRefundDetailsEvenWithoutAnExpenseEdit() throws {
        let cached = try sharedSource("a", amount: 6000, share: 1800, state: "split")
        var row = Self.row(id: "a")
        row["amountCents"] = 6000
        row["refundSummary"] = ["refundCount": 1, "totalRefundCents": 3000, "hasSharedRefund": true,
                                "attributedRefundCents": 1800, "remainingRefundableCents": 4200] as [String: Any]
        let same = try JSONDecoder().decode(LedgerTransaction.self, from: JSONSerialization.data(withJSONObject: row))
        XCTAssertEqual(same.refundSource(replacing: cached).refundDetails?.first?.originalAmount, 1800)
        row["refundSummary"] = ["refundCount": 1, "totalRefundCents": 3000, "hasSharedRefund": true,
                                "attributedRefundCents": 0, "remainingRefundableCents": NSNull()] as [String: Any]
        let updated = try JSONDecoder().decode(LedgerTransaction.self, from: JSONSerialization.data(withJSONObject: row))
        let refreshed = updated.refundSource(replacing: cached)
        XCTAssertNil(refreshed.refundDetails)
        XCTAssertEqual(refreshed.refundSummary?.originalText(), "多单共享，待核对")
        XCTAssertFalse(RefundQuickAmountCalculator.options(for: [refreshed]).contains { ["last", "remaining"].contains($0.id) })
    }

    func testLegacyReceiptIsNotASingleExpenseAttribution() throws {
        var row = Self.row()
        row["amountCents"] = 6000
        row["refundSummary"] = ["totalRefundCents": 3000, "refundCount": 1]
        row["refundDetails"] = [["id": "legacy", "amountCents": 3000, "date": 100, "note": "合并退款"]]
        let original = try JSONDecoder().decode(LedgerTransaction.self, from: JSONSerialization.data(withJSONObject: row))
        XCTAssertEqual(original.refundSummary?.originalText(), "本单退款待核对，请升级服务端")
        XCTAssertFalse(RefundQuickAmountCalculator.options(for: [original]).contains { ["last", "remaining"].contains($0.id) })
    }

    func testRemainingRefundCountsEachLinkedRefundOnlyOnce() throws {
        let originals = try ["a", "b"].map { id -> LedgerTransaction in
            var row = Self.row(id: id)
            row["amountCents"] = 5_000
            row["refundSummary"] = ["totalRefundCents": 1_000, "refundCount": 1]
            row["refundDetails"] = [["id": "same-refund", "amountCents": 1_000, "date": 100, "note": "合并退款"]]
            return try JSONDecoder().decode(LedgerTransaction.self, from: JSONSerialization.data(withJSONObject: row))
        }
        let options = RefundQuickAmountCalculator.options(for: originals)
        XCTAssertEqual(options.first { $0.id == "remaining" }?.cents, 9_000)
        let large = [expense(id: "a", amountCents: 9_007_199_254_740_991), expense(id: "b", amountCents: 1)]
        XCTAssertFalse(RefundQuickAmountCalculator.options(for: large).contains { $0.id == "full" })
    }

    @MainActor
    func testRefundSelectionFillsSourceAccountNoteAndClearsValidationError() async throws {
        let api = try client()
        defer { api.invalidate() }
        EditorAuditProtocol.configure { Self.metadata($0) }
        let store = LedgerTransactionEditorStore()
        await store.load(api: api)
        store.selectMode(.refund)
        store.updateAmountFromTextInput("12.34")
        let rejected = await store.save(api: api)
        XCTAssertFalse(rejected)
        XCTAssertNotNil(store.error)
        XCTAssertTrue(store.toggleRefundSource(expense(id: "original", accountId: "bank", note: "订阅")))
        XCTAssertEqual(store.draft.refundLinkedTxIds, ["original"])
        XCTAssertEqual(store.draft.accountId, "bank")
        XCTAssertEqual(store.draft.note, "退款：订阅")
        XCTAssertNil(store.error)
        store.draft.note = "用户备注"
        XCTAssertTrue(store.toggleRefundSource(expense(id: "another", accountId: "cash", note: "另一笔")))
        XCTAssertEqual(store.draft.accountId, "bank", "Adding a second source must not replace the chosen account")
        XCTAssertEqual(store.draft.note, "用户备注")
        XCTAssertTrue(store.toggleRefundSource(expense(id: "original")))
        XCTAssertEqual(store.draft.refundLinkedTxIds, ["another"])
        store.clearRefundSources()
        XCTAssertEqual(store.draft.refundLinkedTxIds, [])
        XCTAssertEqual(store.draft.note, "用户备注")
        XCTAssertEqual(store.draft.accountId, "bank")
    }

    @MainActor
    func testInvalidRefundSourceDoesNotChangeDraftAndModeSwitchKeepsLinkedSources() throws {
        let store = LedgerTransactionEditorStore()
        store.selectMode(.refund)
        let invalid = try JSONDecoder().decode(LedgerTransaction.self, from: JSONSerialization.data(withJSONObject: Self.row(type: 1)))
        let before = store.draft
        XCTAssertFalse(store.toggleRefundSource(invalid))
        XCTAssertFalse(store.toggleRefundSource(expense(id: "")))
        XCTAssertEqual(store.draft, before)
        store.toggleRefundSource(expense(id: "original"))
        store.selectMode(.income)
        XCTAssertEqual(store.draft.refundLinkedTxIds, [])
        store.selectMode(.refund)
        XCTAssertEqual(store.draft.refundLinkedTxIds, ["original"])
        store.removeRefundSource(id: "original")
        XCTAssertEqual(store.draft.refundLinkedTxIds, [])
    }

    func testRefundRowsRemovePinnedDuplicatesAndInvalidOriginalsWithoutLosingOrder() throws {
        let pinned = expense(id: "pinned")
        let first = expense(id: "first")
        let second = expense(id: "second")
        let income = try JSONDecoder().decode(LedgerTransaction.self, from: JSONSerialization.data(withJSONObject: Self.row(id: "income", type: 1)))
        let rows = LedgerRefundSourceRows.unique([pinned, first, first, income, expense(id: ""), second], excluding: ["pinned"])
        XCTAssertEqual(rows.map(\.id), ["first", "second"])
    }

    @MainActor
    func testSharedRefundSelectionAt375Points() async throws {
        let shared = try sharedSource("a", amount: 6000, share: nil, state: "shared")
        let confirmed = try sharedSource("b", amount: 4000, share: 1200, state: "split", receiptID: "confirmed")
        try await captureJizhangPreview("refund-shared-375-large-dark", appearance: .dark) {
            ScrollView {
                LedgerRefundInlineSection(metadata: .empty, selectedIds: [shared.id], resolvedById: [shared.id: shared],
                    pinnedOriginals: [shared], recentOriginals: [confirmed], loadingSources: false, isPinned: { $0 == shared.id },
                    onToggleSource: { _ in }, onRemoveSelectedId: { _ in }, onTogglePin: { _ in }, onBrowseAll: {})
                    .padding(.horizontal, 16)
            }
            .environment(\.dynamicTypeSize, .accessibility1)
        }
    }

    @MainActor
    func testRefundSummaryWrapsBesideUnlinkAtCompactWidth() async throws {
        var row = Self.row()
        row["amountCents"] = 10_000
        row["refundSummary"] = ["totalRefundCents": 3_001, "refundCount": 1, "hasSharedRefund": false,
                                "attributedRefundCents": 3_001, "remainingRefundableCents": 6_999] as [String: Any]
        let original = try JSONDecoder().decode(LedgerTransaction.self, from: JSONSerialization.data(withJSONObject: row))
        let summary = LedgerRefundSourceSummary(transaction: original, refundTint: .primary)
        let host = UIHostingController(rootView: summary.environment(\.dynamicTypeSize, .large))
        let narrow = host.sizeThatFits(in: CGSize(width: 190, height: CGFloat.greatestFiniteMagnitude))
        let wide = host.sizeThatFits(in: CGSize(width: 500, height: CGFloat.greatestFiniteMagnitude))
        XCTAssertLessThanOrEqual(narrow.width, 190.5)
        XCTAssertGreaterThan(narrow.height, wide.height * 2, "Date, original and refunded amounts need separate lines")

        row["amountCents"] = 9_007_199_254_740_991 as Int64
        row["refundSummary"] = ["totalRefundCents": 3_001, "refundCount": 1, "hasSharedRefund": false,
                                "attributedRefundCents": 3_001, "remainingRefundableCents": 9_007_199_254_737_990 as Int64] as [String: Any]
        let large = try JSONDecoder().decode(LedgerTransaction.self, from: JSONSerialization.data(withJSONObject: row))
        try await captureJizhangPreview("refund-linked-source-375-accessibility-dark", appearance: .dark) {
            ScrollView {
                LedgerRefundInlineSection(metadata: .empty, selectedIds: [large.id], resolvedById: [large.id: large],
                    pinnedOriginals: [large], recentOriginals: [], loadingSources: false, isPinned: { _ in true },
                    onToggleSource: { _ in }, onRemoveSelectedId: { _ in }, onTogglePin: { _ in }, onBrowseAll: {})
                    .padding(.horizontal, 16)
            }
            .environment(\.dynamicTypeSize, .accessibility2)
        }
    }

    @MainActor
    func testDirtyExitDecisionTracksDraftAndDoesNotMutateInputs() {
        let store = LedgerTransactionEditorStore(transaction: expense(amountCents: 1_234))
        XCTAssertFalse(store.hasUnsavedChanges)
        XCTAssertEqual(store.exitDisposition, .allow)
        store.draft.note = "未保存的修改"
        XCTAssertTrue(store.hasUnsavedChanges)
        XCTAssertEqual(store.exitDisposition, .confirmDiscard)
        XCTAssertEqual(store.draft.note, "未保存的修改")
        store.draft.note = "测试消费"
        XCTAssertFalse(store.hasUnsavedChanges)
        XCTAssertEqual(store.exitDisposition, .allow)
    }

    @MainActor
    func testSavingBlocksExitAndInputThenAmbiguousSubmissionIsRetained() async throws {
        let api = try client()
        defer { api.invalidate() }
        let started = expectation(description: "Save is in flight")
        let held = EditorAuditHeldResponse()
        EditorAuditProtocol.configure { transport in
            if transport.request.httpMethod == "POST" {
                held.set(transport)
                started.fulfill()
            } else { Self.metadata(transport) }
        }
        let store = LedgerTransactionEditorStore()
        await store.load(api: api)
        store.updateAmountFromTextInput("12.34")
        let before = store.draft
        let save = Task { await store.saveAndResetForNextEntry(api: api) }
        await fulfillment(of: [started], timeout: 3)
        XCTAssertEqual(store.exitDisposition, .blocked)
        XCTAssertFalse(store.applyKeypad(.digit(5)))
        XCTAssertFalse(store.toggleRefundSource(expense()))
        XCTAssertEqual(store.draft, before)
        held.value?.fail(URLError(.networkConnectionLost))
        let result = await save.value
        XCTAssertFalse(result)
        XCTAssertTrue(store.awaitingReconciliation)
        XCTAssertEqual(store.exitDisposition, .retainSubmission)
        XCTAssertFalse(store.setAmount(cents: 2_000))
        XCTAssertFalse(store.updateAmountFromTextInput("20"))
        store.resetForNextEntry()
        XCTAssertEqual(store.draft, before)
    }

    @MainActor
    private func client() throws -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EditorAuditProtocol.self]
        return try APIClient(baseURL: URL(string: "https://editor-audit.example")!,
                             credentialStore: CoreMemoryCredentialStore(), restoreSession: false,
                             configuration: configuration)
    }

    private func expense(id: String = "original", amountCents: Int64 = 10_000,
                         accountId: String = "bank", note: String = "测试消费") -> LedgerTransaction {
        LedgerTransaction(id: id, type: .expense, amountCents: amountCents, categoryId: "food",
                          accountId: accountId, date: 1_700_000_000_000, note: note, tags: [], isRefund: false,
                          fundPurpose: nil, fundIncomeAllocated: nil, refundSummary: nil, refundDetails: [],
                          refundLinkedTxIds: nil, updatedAt: 1_700_000_000_000)
    }

    private static func savedRow(_ body: [String: Any], id: String) -> [String: Any] {
        var row = body
        row.removeValue(forKey: "operationId")
        row["id"] = id
        row["updatedAt"] = 1_700_000_000_000 as Int64
        return row
    }

    private static func row(id: String = "created", type: Int = 0) -> [String: Any] {
        ["id": id, "type": type, "amountCents": 1_475, "categoryId": type == 0 ? "food" : "income",
         "accountId": "cash", "date": 1_700_000_000_000 as Int64, "note": "测试消费", "tags": [],
         "isRefund": false, "fundPurpose": NSNull(), "updatedAt": 1_700_000_000_000 as Int64]
    }

    private static func metadata(_ transport: EditorAuditProtocol) {
        switch transport.request.url?.path {
        case "/api/v1/categories":
            transport.respond(["items": [
                ["id": "builtin-income-salary", "name": "工资", "type": 1, "parentId": NSNull(), "icon": "salary", "color": 0, "isBuiltin": true],
                ["id": "food", "name": "餐饮", "type": 0, "parentId": NSNull(), "icon": "food", "color": 0, "isBuiltin": true],
                ["id": "income", "name": "其他收入", "type": 1, "parentId": NSNull(), "icon": "", "color": 0, "isBuiltin": true],
                ["id": "refund", "name": "退款", "type": 1, "parentId": NSNull(), "icon": "", "color": 0, "isBuiltin": true]
            ]])
        case "/api/v1/accounts":
            transport.respond(["items": [
                ["id": "cash", "name": "现金", "type": 0, "initialBalanceCents": 0, "isBuiltin": false],
                ["id": "bank", "name": "银行卡", "type": 1, "initialBalanceCents": 0, "isBuiltin": false]
            ]])
        default:
            transport.respond(["error": ["code": "NOT_FOUND"]], status: 404)
        }
    }
}

private final class EditorAuditWrites {
    private let lock = NSLock()
    private var storage: [[String: Any]] = []
    var values: [[String: Any]] { lock.withLock { storage } }
    var count: Int { lock.withLock { storage.count } }
    func append(_ body: [String: Any]) { lock.withLock { storage.append(body) } }
}

private final class EditorAuditHeldResponse {
    private let lock = NSLock()
    private var storage: EditorAuditProtocol?
    var value: EditorAuditProtocol? { lock.withLock { storage } }
    func set(_ transport: EditorAuditProtocol) { lock.withLock { storage = transport } }
}

/// Mock only HTTP transport; tests use the real APIClient, input reducer, draft and editor store.
private final class EditorAuditProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((EditorAuditProtocol) -> Void)?
    static func configure(_ value: ((EditorAuditProtocol) -> Void)?) { lock.withLock { handler = value } }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "editor-audit.example" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if let callback = Self.lock.withLock({ Self.handler }) { callback(self) }
        else { fail(URLError(.badServerResponse)) }
    }
    override func stopLoading() {}
    func fail(_ error: Error) { client?.urlProtocol(self, didFailWithError: error) }
    func respond(_ object: Any, status: Int = 200) {
        do {
            let url = try XCTUnwrap(request.url)
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                       headerFields: ["Content-Type": "application/json"]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: object))
            client?.urlProtocolDidFinishLoading(self)
        } catch { fail(error) }
    }
    func body() -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1_024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}
