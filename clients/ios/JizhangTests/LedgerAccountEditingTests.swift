import Foundation
import XCTest
@testable import Jizhang

final class LedgerAccountEditingTests: XCTestCase {
    private let wallet = LedgerAccountBalance(
        accountId: "wallet", name: "备用卡", type: 2, balanceCents: 1000, initialBalanceCents: -1,
        incomeCents: 1001, expenseCents: 0, salaryCents: 0, transferInCents: 0, transferOutCents: 0,
        isBuiltin: false, disabled: false, updatedAt: 42
    )

    func testOpeningAllowsZeroAndSignedIntegerCentsOnly() throws {
        var draft = LedgerAccountDraft(account: wallet)
        XCTAssertEqual(draft.amount, "-0.01")
        XCTAssertEqual(try draft.initialCents(), -1)
        draft.toggleSign()
        XCTAssertEqual(try draft.initialCents(), 1)
        draft.toggleSign()
        XCTAssertEqual(try draft.initialCents(), -1)
        for text in ["0", "-0", "0.00", "−0.0"] {
            draft.amount = text
            XCTAssertEqual(try draft.initialCents(), 0)
            XCTAssertThrowsError(try LedgerTransactionDraft.cents(text))
        }
        draft.amount = "-90071992547409.91"
        XCTAssertEqual(try draft.initialCents(), -9_007_199_254_740_991)
        for invalid in ["", "--1", "-", "- 2", "1.005", "1.2.3", "3e4", "1-2", "-90071992547409.92"] {
            draft.amount = invalid
            XCTAssertThrowsError(try draft.initialCents(), invalid)
        }
    }

    func testImpactUsesOnlyTheOpeningDifferenceAndPatchIncludesOnlyChangedFields() throws {
        var draft = LedgerAccountDraft(account: wallet)
        draft.name = "  新名称 "
        XCTAssertEqual(try draft.impact(from: -1), "账户总余额不变。")
        XCTAssertEqual(try draft.body(editing: wallet), .object(["name": .string("新名称"), "expectedUpdatedAt": .integer(42)]))
        draft.amount = "12.34"
        XCTAssertTrue(try draft.impact(from: -1).contains("增加 ¥12.35"))
        XCTAssertTrue(try draft.impact(from: 1500).contains("减少 ¥2.66"))
        XCTAssertEqual(try draft.body(editing: wallet)["initialBalanceCents"], .integer(1234))
        XCTAssertEqual(try draft.body(editing: wallet)["balanceCents"], .null)
        draft.name = "  "
        XCTAssertThrowsError(try draft.body(editing: nil))
        draft.name = String(repeating: "🧾", count: 21)
        XCTAssertThrowsError(try draft.body(editing: nil))
        draft.name = "备用"
        draft.type = 6
        XCTAssertThrowsError(try draft.body(editing: nil))
    }

    func testAccountPreferencesOnlySendExplicitChangesAndCanBeReset() throws {
        var original = wallet
        original.color = 0
        var draft = LedgerAccountDraft(account: original)
        XCTAssertEqual(try draft.body(editing: original), .object(["expectedUpdatedAt": .integer(42)]))
        draft.isDefaultPayment = true
        draft.includeInAssets = false
        draft.icon = "creditcard"
        draft.colorHex = "336699"
        let changes: [String: JSONValue] = ["isDefaultPayment": .bool(true), "includeInAssets": .bool(false),
                                            "icon": .string("creditcard"), "color": .integer(0x336699)]
        for (key, value) in changes {
            XCTAssertEqual(try draft.body(editing: original)[key], value)
            XCTAssertEqual(try draft.body(editing: nil)[key], value)
        }
        original.isDefaultPayment = true
        original.includeInAssets = false
        original.icon = draft.icon
        original.color = 0x336699
        XCTAssertEqual(try LedgerAccountDraft(account: wallet).body(editing: original),
                       .object(["expectedUpdatedAt": .integer(42), "isDefaultPayment": .bool(false),
                                "includeInAssets": .bool(true), "icon": .string(""), "color": .integer(0)]))
    }

    func testSuspensionIncludesHistoryAndRefusesStaleOrBuiltinAccounts() throws {
        let usage = LedgerAccountUsage(transactions: 11, salaries: 3, transfers: 4, adjustments: 2, recurringRules: 2, pending: 5, updatedAt: 42)
        let message = try usage.confirmation(for: wallet)
        for value in ["11 笔账单", "3 笔工资", "4 笔转账", "2 条对账调整", "2 条周期规则", "5 笔待确认", "保留余额"] {
            XCTAssertTrue(message.contains(value))
        }
        var stale = wallet
        stale.updatedAt = 43
        XCTAssertThrowsError(try usage.confirmation(for: stale))
        var builtin = wallet
        builtin.isBuiltin = true
        XCTAssertThrowsError(try usage.confirmation(for: builtin))
        let legacy = try JSONDecoder().decode(LedgerAccountBalance.self, from: Data("""
            {"accountId":"cash","name":"现金","type":0,"balanceCents":500,"initialBalanceCents":0,
             "incomeCents":500,"expenseCents":0,"salaryCents":0,"transferInCents":0,"transferOutCents":0}
            """.utf8))
        XCTAssertNil(legacy.disabled)
        XCTAssertThrowsError(try usage.confirmation(for: legacy))
    }

    @MainActor private func client() throws -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        return try APIClient(baseURL: ServerAddress.parse("https://example.com"),
                             credentialStore: CoreMemoryCredentialStore(), restoreSession: false, configuration: config)
    }

    @MainActor func testSecondAccountRefreshesTransferOptionsAndPublishesExactlyOnce() async throws {
        let api = try client()
        let other = try client()
        defer { api.invalidate(); other.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        let cash = #"{"id":"cash","name":"默认账户","type":0,"initialBalanceCents":0,"isBuiltin":true}"#
        let bank = #"{"id":"bank","name":"备用卡","type":1,"initialBalanceCents":10000,"isBuiltin":false,"disabled":false}"#
        var created = false
        CoreMockURLProtocol.setHandler { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/api/v1/accounts")
            let json: String
            if request.httpMethod == "POST" {
                XCTAssertFalse(created)
                created = true
                json = bank
            } else {
                XCTAssertEqual(request.httpMethod, "GET")
                json = "{\"items\":[" + (created ? cash + "," + bank : cash) + "]}"
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: request.httpMethod == "POST" ? 201 : 200,
                                                        httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
            return (response, Data(json.utf8))
        }
        let transfer = LedgerTransferEditorStore()
        await transfer.load(api: api)
        XCTAssertTrue(transfer.needsAnotherAccount)
        XCTAssertFalse(transfer.ready)
        transfer.draft.amount = "10.00"
        let editor = LedgerAccountEditorStore(api: api)
        editor.draft.name = "备用卡"
        editor.draft.type = 1
        editor.draft.amount = "100"
        XCTAssertEqual(try editor.draft.body(editing: nil),
                       .object(["name": .string("备用卡"), "type": .integer(1), "initialBalanceCents": .integer(10_000)]))
        let crossSession = await editor.save(api: other)
        XCTAssertNil(crossSession)
        let saved = await editor.save(api: api)
        XCTAssertEqual(saved?.id, "bank")
        let duplicate = await editor.save(api: api)
        XCTAssertNil(duplicate)
        await transfer.load(api: api)
        XCTAssertFalse(transfer.needsAnotherAccount)
        XCTAssertTrue(transfer.ready)
        XCTAssertEqual(transfer.draft.fromAccountId, "cash")
        XCTAssertEqual(transfer.draft.toAccountId, "bank")
        XCTAssertEqual(try transfer.draft.body(usableAccounts: transfer.accounts)["amountCents"], .integer(1000))
        XCTAssertEqual(api.ledgerRevision, 1)
        XCTAssertEqual(other.ledgerRevision, 0)
    }

    @MainActor func testLostCreateResponseFreezesSubmissionAndRefreshesList() async throws {
        let api = try client()
        defer { api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        let editor = LedgerAccountEditorStore(api: api)
        let invalid = await editor.save(api: api)
        XCTAssertNil(invalid)
        XCTAssertFalse(editor.locked)
        XCTAssertEqual(api.ledgerRevision, 0)
        var writes = 0
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "POST")
            writes += 1
            throw URLError(.timedOut)
        }
        editor.draft.name = "备用卡"
        let first = await editor.save(api: api)
        XCTAssertNil(first)
        XCTAssertTrue(editor.locked)
        let second = await editor.save(api: api)
        XCTAssertNil(second)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testStaleEditCannotOverwriteAnotherUpdate() async throws {
        let api = try client()
        defer { api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        CoreMockURLProtocol.setHandler { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "PATCH")
            XCTAssertEqual(url.path, "/api/v1/accounts/wallet")
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 409, httpVersion: nil,
                                                        headerFields: ["Content-Type": "application/json"]))
            return (response, Data(#"{"error":{"code":"CONFLICT"}}"#.utf8))
        }
        let editor = LedgerAccountEditorStore(api: api, account: wallet)
        editor.draft.amount = "2.00"
        let saved = await editor.save(api: api)
        XCTAssertNil(saved)
        XCTAssertTrue(editor.locked)
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}
