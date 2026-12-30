import Foundation
import XCTest
@testable import Jizhang

final class LedgerBillTemplateTests: LedgerBillTestCase {
    @MainActor func testSaveApplyEditUndoNeverWriteOrQueueAndKeepTheTargetDate() async throws {
        let api = try api()
        defer { api.invalidate() }
        let source = await editor(api)
        let target = LedgerTransactionEditorStore(initialType: .income)
        await target.load(api: api)
        target.draft.amount = "8+"
        target.draft.note = "原填写"
        let prior = target.draft
        let bills = try XCTUnwrap(api.offlineBills)
        CoreMockURLProtocol.setHandler { _ in
            XCTFail("模板管理和套用不能发送请求")
            throw URLError(.badURL)
        }
        try source.saveTemplate(named: "  早餐  ", api: api)
        let item = try XCTUnwrap(bills.templates.first)
        XCTAssertEqual(item.name, "早餐")
        XCTAssertEqual(item.amountCents, 1334)
        XCTAssertEqual(item.tags, ["早餐"])
        XCTAssertEqual(source.draft.amount, "12.34+1")
        try target.applyTemplate(item, api: api)
        XCTAssertEqual(target.editorMode, .expense)
        XCTAssertEqual(target.draft.date, prior.date)
        XCTAssertEqual(target.draft.accountId, "cash")
        XCTAssertEqual(target.draft.categoryId, "food")
        XCTAssertEqual(target.draft.tags, "早餐")
        XCTAssertEqual(target.draft.purpose, .joy)
        XCTAssertEqual(target.draft.note, "示例")
        XCTAssertEqual(target.draft.amount, "13.34")
        XCTAssertEqual(target.exitDisposition, .confirmDiscard)
        XCTAssertTrue(target.applyKeypad(.digit(6)))
        XCTAssertEqual(target.draft.amount, "6")
        target.draft.note = "仅本次"
        XCTAssertEqual(bills.templates, [item])
        target.undoTemplate(api: api)
        XCTAssertEqual(target.draft, prior)
        XCTAssertEqual(target.amountEntryIntent, .typing)
        XCTAssertFalse(target.canUndoTemplate)
        XCTAssertTrue(bills.items.isEmpty)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testOptionalAmountIncomeAndClearingUnrelatedFields() async throws {
        let api = try api()
        defer { api.invalidate() }
        let source = LedgerTransactionEditorStore(initialType: .income)
        let target = await editor(api)
        await source.load(api: api)
        try source.saveTemplate(named: "其他收入", api: api)
        let item = try XCTUnwrap(api.offlineBills?.templates.first)
        XCTAssertNil(item.amountCents)
        try target.applyTemplate(item, api: api)
        XCTAssertEqual(target.editorMode, .income)
        XCTAssertEqual(target.draft.categoryId, "builtin-income-other")
        XCTAssertTrue(target.draft.amount.isEmpty)
        XCTAssertNil(target.draft.purpose)
        XCTAssertTrue(target.draft.note.isEmpty)
        XCTAssertTrue(target.draft.tags.isEmpty)
        let invalid = await target.save(api: api)
        XCTAssertFalse(invalid)
        XCTAssertTrue(target.updateAmountFromTextInput("0.01"))
        XCTAssertTrue(target.saveDraft(api: api))
        let draft = try XCTUnwrap(api.offlineBills?.items.first)
        XCTAssertEqual(draft.status, .draft)
        XCTAssertNil(draft.request)
        XCTAssertFalse(target.canUseTemplates(api: api))
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testInvalidAndSpecialEntriesCannotBecomeTemplates() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = await editor(api)
        for invalid in ["", "  ", String(repeating: "名", count: 33)] {
            XCTAssertThrowsError(try editor.saveTemplate(named: invalid, api: api))
        }
        for amount in ["12+", "0", "1.001", "90071992547409.92"] {
            editor.draft.amount = amount
            XCTAssertThrowsError(try editor.saveTemplate(named: "无效", api: api))
        }
        editor.draft.amount = "1"
        editor.draft.tags = String(repeating: "长", count: 33)
        XCTAssertThrowsError(try editor.saveTemplate(named: "无效", api: api))
        editor.draft.tags = (0...20).map(String.init).joined(separator: ",")
        XCTAssertThrowsError(try editor.saveTemplate(named: "无效", api: api))
        editor.draft.tags = ""
        editor.selectMode(.income)
        for id in ["food", "builtin-income-salary", "builtin-income-refund", "missing"] {
            editor.draft.categoryId = id
            XCTAssertThrowsError(try editor.saveTemplate(named: "无效", api: api))
        }
        editor.selectMode(.refund)
        XCTAssertFalse(editor.canUseTemplates(api: api))
        XCTAssertThrowsError(try editor.saveTemplate(named: "退款", api: api))
        XCTAssertTrue(api.offlineBills?.templates.isEmpty == true)
        XCTAssertTrue(api.offlineBills?.items.isEmpty == true)
    }

    @MainActor func testRemovedReferencesMustBeReselectedEvenWithOtherDefaults() async throws {
        let api = try api()
        defer { api.invalidate() }
        let source = await editor(api)
        try source.saveTemplate(named: "早餐", api: api)
        let item = try XCTUnwrap(api.offlineBills?.templates.first)
        let updated = Self.choices.replacingOccurrences(of: "cash", with: "different")
            .replacingOccurrences(of: #""categories":["#, with: #""categories":[{"id":"new","name":"新分类","type":0,"parentId":"food","icon":"food","color":1,"isBuiltin":false,"updatedAt":18},"#)
        CoreMockURLProtocol.setHandler {
            XCTAssertEqual($0.httpMethod, "GET")
            return try Self.respond($0, updated)
        }
        let target = LedgerTransactionEditorStore()
        await target.load(api: api)
        XCTAssertEqual(target.draft.accountId, "different")
        XCTAssertEqual(target.draft.categoryId, "new")
        try target.applyTemplate(item, api: api)
        await target.load(api: api)
        XCTAssertTrue(target.draft.accountId.isEmpty)
        XCTAssertTrue(target.draft.categoryId.isEmpty)
        XCTAssertNotNil(target.templateWarning)
        XCTAssertEqual(target.draft.amount, "13.34")
        let missingBoth = await target.save(api: api)
        XCTAssertFalse(missingBoth)
        target.draft.categoryId = "new"
        let missingAccount = await target.save(api: api)
        XCTAssertFalse(missingAccount)
        XCTAssertTrue(api.offlineBills?.items.isEmpty == true)
        target.selectAccount("different")
        XCTAssertNil(target.templateWarning)
        XCTAssertTrue(target.saveDraft(api: api))
        XCTAssertEqual(api.offlineBills?.items.first?.draft.accountId, "different")
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testContinuousEntryClearsHiddenRefundSelectionsAndUsesNewOperationEachTime() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = await editor(api)
        try editor.saveTemplate(named: "早餐", api: api)
        let item = try XCTUnwrap(api.offlineBills?.templates.first)
        editor.selectMode(.refund)
        editor.draft.refundLinkedTxIds = ["original"]
        editor.selectMode(.expense)
        var ids = Set<String>()
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try Self.body(request)
            XCTAssertEqual(body["isRefund"], .bool(false))
            XCTAssertEqual(body["refundLinkedTxIds"], .array([]))
            XCTAssertEqual(body["amountCents"], .integer(2000))
            let operation = try XCTUnwrap(body["operationId"].stringValue)
            XCTAssertNotEqual(operation, item.id.uuidString.lowercased())
            XCTAssertTrue(ids.insert(operation).inserted)
            return try Self.respond(request, Self.saved(body), status: 201)
        }
        for _ in 0..<2 {
            try editor.applyTemplate(item, api: api)
            editor.selectMode(.refund)
            XCTAssertTrue(editor.draft.refundLinkedTxIds.isEmpty)
            editor.selectMode(.expense)
            XCTAssertTrue(editor.updateAmountFromTextInput("20"))
            let ok = await editor.saveAndResetForNextEntry(api: api)
            XCTAssertTrue(ok)
            XCTAssertFalse(editor.canUndoTemplate)
            XCTAssertTrue(editor.draft.amount.isEmpty)
        }
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(api.ledgerRevision, 2)
        XCTAssertEqual(api.offlineBills?.templates, [item])
    }

    @MainActor func testTemplateChangesAreExplicitAndStaleActionsCannotOverwriteAnotherEdit() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = await editor(api)
        let bills = try XCTUnwrap(api.offlineBills)
        try editor.saveTemplate(named: "早餐", api: api)
        let original = try XCTUnwrap(bills.templates.first)
        editor.draft.amount = "2"
        XCTAssertThrowsError(try editor.saveTemplate(named: " 早餐 ", api: api))
        try editor.saveTemplate(named: "早饭", replacing: original, api: api)
        let updated = try XCTUnwrap(bills.templates.first)
        XCTAssertEqual(updated.id, original.id)
        XCTAssertEqual(updated.amountCents, 200)
        XCTAssertThrowsError(try editor.saveTemplate(named: "过期", replacing: original, api: api))
        XCTAssertThrowsError(try editor.applyTemplate(original, api: api))
        XCTAssertThrowsError(try bills.changeTemplate(original, to: nil, api: api))
        XCTAssertEqual(bills.templates, [updated])
        try bills.changeTemplate(updated, to: nil, api: api)
        try bills.loadTemplates(api: api)
        XCTAssertTrue(bills.templates.isEmpty)
        XCTAssertEqual(editor.draft.amount, "2")
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testOfflineRestartSameOwnerOnlyAndPersistedFieldsExcludeSubmissionData() async throws {
        let first = try api()
        let editor = await editor(first)
        try editor.saveTemplate(named: "早餐", api: first)
        let original = try XCTUnwrap(first.offlineBills)
        let item = try XCTUnwrap(original.templates.first)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasSuffix(".templates.json") })
        let data = try Data(contentsOf: file)
        let stored = try JSONDecoder().decode(JSONValue.self, from: data)
        let saved = try XCTUnwrap(stored["templates"].arrayValue?.first?.objectValue)
        XCTAssertEqual(Set(saved.keys), ["id", "name", "type", "categoryId", "accountId", "amountCents", "purpose", "tags", "note"])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("fixture-token"))
        let other = try api(user: "another")
        let server = try api(port: ":9443")
        let legacy = try api(user: nil)
        defer { other.invalidate(); server.invalidate(); legacy.invalidate() }
        for client in [other, server] {
            let library = try XCTUnwrap(client.offlineBills)
            try library.loadTemplates(api: client)
            XCTAssertTrue(library.templates.isEmpty)
            XCTAssertThrowsError(try editor.applyTemplate(item, api: client))
            XCTAssertThrowsError(try original.changeTemplate(item, to: nil, api: client))
        }
        XCTAssertNil(legacy.offlineBills)
        first.invalidate()
        XCTAssertTrue(original.templates.isEmpty)
        XCTAssertThrowsError(try editor.applyTemplate(item, api: first))
        let next = try api()
        defer { next.invalidate() }
        CoreMockURLProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
        let target = LedgerTransactionEditorStore()
        await target.load(api: next)
        XCTAssertTrue(target.usingCachedOptions)
        try target.applyTemplate(item, api: next)
        XCTAssertEqual(target.draft.amount, "13.34")
        XCTAssertTrue(next.offlineBills?.items.isEmpty == true)
        XCTAssertTrue(target.saveDraft(api: next))
        XCTAssertEqual(next.offlineBills?.items.map(\.status), [.draft])
        XCTAssertEqual(next.ledgerRevision, 0)
    }

    @MainActor func testDamagedTemplateFileCannotBlockDraftRecoveryOrBeSilentlyReplaced() async throws {
        let api = try api()
        let editor = await editor(api)
        try editor.saveTemplate(named: "早餐", api: api)
        XCTAssertTrue(editor.saveDraft(api: api))
        api.invalidate()
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasSuffix(".templates.json") })
        let bad = Data("damaged".utf8)
        try bad.write(to: file)
        let next = try self.api()
        defer { next.invalidate() }
        let target = await self.editor(next)
        let bills = try XCTUnwrap(next.offlineBills)
        XCTAssertFalse(bills.storageUnavailable)
        XCTAssertThrowsError(try bills.loadTemplates(api: next))
        XCTAssertThrowsError(try target.saveTemplate(named: "新模板", api: next))
        XCTAssertEqual(try Data(contentsOf: file), bad)
        XCTAssertEqual(bills.items.map(\.status), [.draft])
        XCTAssertTrue(target.saveDraft(api: next))
        XCTAssertEqual(bills.items.count, 2)
    }

    @MainActor func testUncertainBillRemainsFrozenWhenAttemptingToUseTemplate() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = await editor(api)
        try editor.saveTemplate(named: "早餐", api: api)
        let bills = try XCTUnwrap(api.offlineBills)
        let item = try XCTUnwrap(bills.templates.first)
        try editor.applyTemplate(item, api: api)
        editor.draft.note = "核对"
        let frozen = editor.draft
        CoreMockURLProtocol.setHandler { _ in throw URLError(.timedOut) }
        let saved = await editor.save(api: api)
        XCTAssertFalse(saved)
        XCTAssertEqual(editor.localOutcome, .uncertain)
        XCTAssertThrowsError(try editor.applyTemplate(item, api: api))
        XCTAssertThrowsError(try editor.saveTemplate(named: "新模板", api: api))
        editor.undoTemplate(api: api)
        XCTAssertEqual(editor.draft, frozen)
        XCTAssertEqual(bills.items.map(\.draft), [frozen])
        XCTAssertEqual(bills.templates, [item])
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testOldServerConflictRefreshDoesNotFreezeOrRestoreAnInactiveReference() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = await editor(api)
        try editor.saveTemplate(named: "早餐", api: api)
        let template = try XCTUnwrap(api.offlineBills?.templates.first)
        var changed = false
        CoreMockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/api/v1/offline/bill-options": return try Self.respond(request, "{}", status: 404)
            case "/api/v1/categories":
                return try Self.respond(request, #"{"items":[{"id":"food","name":"餐饮","type":0,"icon":"food","color":1,"isBuiltin":true}]}"#)
            case "/api/v1/accounts":
                let json = #"{"items":[{"id":"cash","name":"现金","type":0,"isBuiltin":true,"initialBalanceCents":0}]}"#
                return try Self.respond(request, changed ? json.replacingOccurrences(of: "cash", with: "new") : json)
            case "/api/v1/transactions":
                changed = true
                return try Self.respond(request, #"{"error":{"code":"FINANCIAL_SOURCE_CHANGED"}}"#, status: 409)
            default: throw URLError(.badURL)
            }
        }
        let target = LedgerTransactionEditorStore()
        await target.load(api: api)
        try target.applyTemplate(template, api: api)
        let rejected = await target.save(api: api)
        XCTAssertFalse(rejected)
        XCTAssertFalse(target.ready)
        await target.load(api: api)
        XCTAssertTrue(target.ready)
        XCTAssertTrue(target.draft.accountId.isEmpty)
        XCTAssertTrue(target.applyKeypad(.digit(2)))
        target.undoTemplate(api: api)
        XCTAssertFalse(target.canUndoTemplate)
        XCTAssertTrue(target.draft.accountId.isEmpty)
        target.selectAccount("new")
        XCTAssertEqual(target.draft.accountId, "new")
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testCategoryChangedToSalaryCannotSilentlyConvertAnOrdinaryTemplate() async throws {
        let api = try api()
        defer { api.invalidate() }
        let source = await editor(api)
        source.selectMode(.income)
        try source.saveTemplate(named: "转卖闲置", api: api)
        let item = try XCTUnwrap(api.offlineBills?.templates.first)
        try source.applyTemplate(item, api: api)
        CoreMockURLProtocol.setHandler {
            XCTAssertEqual($0.httpMethod, "GET")
            return try Self.respond($0, Self.choices.replacingOccurrences(of: "其他收入", with: " 工资 "))
        }
        await source.load(api: api)
        XCTAssertTrue(source.draft.categoryId.isEmpty)
        XCTAssertEqual(source.draft.accountId, "cash")
        XCTAssertNotNil(source.templateWarning)
        let second = LedgerTransactionEditorStore()
        await second.load(api: api)
        try second.applyTemplate(item, api: api)
        XCTAssertTrue(second.draft.categoryId.isEmpty)
        let saved = await second.save(api: api)
        XCTAssertFalse(saved)
        XCTAssertTrue(api.offlineBills?.items.isEmpty == true)
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}
