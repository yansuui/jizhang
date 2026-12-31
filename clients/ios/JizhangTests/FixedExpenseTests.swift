import Foundation
import XCTest
@testable import Jizhang

final class FixedExpenseTests: LedgerBillTestCase {
    static let empty = """
    {"userId":"fixture","calculatedAt":1791428400000,"from":1790784000000,"to":1793462400000,
     "month":"2026-10","estimatedCents":0,"actualCents":0,"budgetUsedCents":0,"budgetTotalCents":null,"items":[],"occurrences":[]}
    """
    static let page = """
    {"userId":"fixture","calculatedAt":1791428400000,"from":1790784000000,"to":1793462400000,
     "month":"2026-10","estimatedCents":253000,"actualCents":0,"budgetUsedCents":3250,"budgetTotalCents":400000,
     "items":[{"id":"rent","name":"房租","type":0,"accountName":"现金","frequency":"monthly","amountCents":250000,
        "estimatedCents":250000,"nextDate":1791561600000,"nextDueDate":1791561600000,"updatedAt":7,
        "enabled":true,"disabled":false,"hasOlderDue":false,"dueCount":0,"reminderDays":3,"reminder":true},
       {"id":"sub","name":"影音会员","type":0,"accountName":"现金","frequency":"monthly","amountCents":3000,
        "estimatedCents":3000,"nextDate":1794067200000,"nextDueDate":1794067200000,"updatedAt":9,
        "enabled":true,"disabled":false,"hasOlderDue":false,"dueCount":0,"reminderDays":null,"reminder":false}],
     "occurrences":[{"id":"due","ruleId":"sub","accountId":"cash","accountName":"现金","categoryName":"娱乐",
        "note":"影音会员","amountCents":3000,"plannedDate":1791388800000,"updatedAt":8,"disabled":false,
        "status":"pending","transactionId":null,"actualDate":null,"actualCents":null}]}
    """
    static let candidates = """
    {"userId":"fixture","occurrenceId":"due","revision":"fixture-revision","updatedAt":8,"offset":0,"hasMore":false,"items":[
     {"id":"import","date":1791422400000,"amountCents":3250,"categoryName":"娱乐","accountId":"cash",
      "note":"影音续费","updatedAt":11,"accountUpdatedAt":12}]}
    """

    private func book(_ json: String = page) throws -> FixedExpenseBook {
        try JSONDecoder().decode(FixedExpenseBook.self, from: Data(json.utf8))
    }
    private func choices(_ json: String = candidates) throws -> FixedExpenseCandidates {
        try JSONDecoder().decode(FixedExpenseCandidates.self, from: Data(json.utf8))
    }

    func testChecksBeijingMonthReminderTotalsAndExpenseDirection() throws {
        let result = try book()
        XCTAssertTrue(result.valid)
        XCTAssertTrue(try book(Self.empty).valid)
        XCTAssertEqual(result.pending.map(\.id), ["due"])
        XCTAssertEqual(result.upcoming.first?.id, "rent")
        XCTAssertTrue(result.upcoming[0].canSkip)
        for (from, to) in [("2026-10", "2026-11"), ("253000", "253001"), ("1790784000000", "1790784000001"),
                           (#""type":0"#, #""type":1"#), (#""reminderDays":3"#, #""reminderDays":1"#),
                           (#""enabled":true"#, #""enabled":false"#), (#""actualCents":0"#, #""actualCents":3250"#),
                           (#""transactionId":null"#, #""transactionId":"bill""#)] {
            XCTAssertFalse(try book(Self.page.replacingOccurrences(of: from, with: to)).valid, from)
        }
    }

    func testClosedRuleHistoryStillReconcilesAndActualAmountCanDiffer() throws {
        var fields = try XCTUnwrap(JSONDecoder().decode(JSONValue.self, from: Data(Self.page.utf8)).objectValue)
        fields["items"] = .array([])
        fields["estimatedCents"] = .integer(3000)
        fields["actualCents"] = .integer(3250)
        var row = try XCTUnwrap(fields["occurrences"]?.arrayValue?.first?.objectValue)
        row["status"] = .string("confirmed")
        row["transactionId"] = .string("import")
        row["actualDate"] = .integer(1791422400000)
        row["actualCents"] = .integer(3250)
        fields["occurrences"] = .array([.object(row)])
        let result: FixedExpenseBook = try JSONValue.object(fields).decode()
        XCTAssertTrue(result.valid)
        XCTAssertTrue(result.pending.isEmpty)
        fields["budgetUsedCents"] = .integer(3000)
        let invalid: FixedExpenseBook = try JSONValue.object(fields).decode()
        XCTAssertFalse(invalid.valid)
    }

    func testCandidateRequiresPendingAccountWindowVersionAndMatchingPage() throws {
        let item = try book().pending[0]
        XCTAssertTrue(try choices().valid(user: "fixture", item: item, start: 0))
        for (from, to) in [("fixture", "other"), ("cash", "card"), ("due", "another"), ("1791422400000", "1790784000000"),
                           (#""updatedAt":8"#, #""updatedAt":9"#), ("false", "true"), ("3250", "0")] {
            let page = try choices(Self.candidates.replacingOccurrences(of: from, with: to))
            XCTAssertFalse(page.valid(user: "fixture", item: item, start: 0), from)
        }
        XCTAssertFalse(try choices().valid(user: "fixture", item: item, start: 50))
    }

    func testActionsBindRuleVersionAndDistinguishConfirmationFromMatching() throws {
        let rule = try book().items[0]
        let item = try book().pending[0]
        let off = FixedExpenseWrite(user: "fixture", action: .reminder(rule, nil))
        XCTAssertEqual(off.body.objectValue?["reminderDays"], .null)
        XCTAssertEqual(off.body["expectedReminderDays"], .integer(3))
        let skip = FixedExpenseWrite(user: "fixture", action: .skip(rule))
        XCTAssertEqual(skip.body["expectedUpdatedAt"], .integer(7))
        XCTAssertEqual(skip.body["plannedDate"], .integer(1791561600000))
        XCTAssertFalse(skip.matches(.object(["request": skip.body, "transactionId": .string("wrong")])))
        let match = FixedExpenseWrite(user: "fixture", action: .match(item, try choices().items[0]))
        XCTAssertEqual(match.body["source"]["amountCents"], .integer(3250))
        XCTAssertEqual(match.body["expectedUpdatedAt"], .integer(8))
        XCTAssertTrue(match.matches(.object(["request": match.body, "transactionId": .string("import")])))
        XCTAssertFalse(match.matches(.object(["request": match.body, "transactionId": .string("other")])))
        let confirm = FixedExpenseWrite(user: "fixture", action: .confirm(item, revision: "fixture-revision"))
        XCTAssertEqual(confirm.body["expectedCandidateRevision"], .string("fixture-revision"))
        XCTAssertNil(confirm.body.objectValue?["source"])
        XCTAssertFalse(confirm.matches(.object(["request": confirm.body, "transactionId": .null])))
    }

    @MainActor func testLostResponseChecksOriginalReceiptAfterRestartWithoutAnotherPost() async throws {
        let write = FixedExpenseWrite(user: "fixture", action: .match(try book().pending[0], try choices().items[0]))
        let first = try api()
        let store = FixedExpenseStore(api: first)
        var calls = [String]()
        CoreMockURLProtocol.setHandler { request in
            if request.url?.path == "/api/v1" + FixedExpenseBook.path { return try Self.respond(request, Self.page) }
            if request.httpMethod == "POST" {
                calls.append("post")
                XCTAssertEqual(try Self.body(request), write.body)
            }
            throw URLError(.timedOut)
        }
        await store.load()
        await store.confirm(write)
        XCTAssertEqual(store.pending, write)
        XCTAssertEqual(first.ledgerRevision, 0)
        first.invalidate()
        let other = try api(user: "other")
        defer { other.invalidate() }
        XCTAssertNil(try other.offlineBills?.onlineCheckpoint(FixedExpenseWrite.self, api: other, for: "other"))
        let second = try api()
        defer { second.invalidate() }
        let recovered = FixedExpenseStore(api: second)
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path == "/api/v1" + FixedExpenseBook.path { return try Self.respond(request, Self.page) }
            XCTAssertEqual(request.url?.path, "/api/v1" + write.receiptPath)
            calls.append("lookup")
            let receipt = JSONValue.object(["operationId": .string(write.operationID), "method": .string("POST"),
                "resource": .string("/api/v1" + write.path), "statusCode": .integer(201),
                "response": .object(["request": write.body, "transactionId": .string("import")])])
            return try Self.respond(request, String(decoding: JSONEncoder().encode(receipt), as: UTF8.self))
        }
        await recovered.load()
        XCTAssertNil(recovered.pending)
        XCTAssertTrue(recovered.writable)
        XCTAssertEqual(calls, ["post", "lookup"])
        XCTAssertEqual(second.ledgerRevision, 1)
    }

    @MainActor func testOlderServerShowsUpgradeAndBlocksChanges() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = FixedExpenseStore(api: api)
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return try Self.respond(request, "{}", status: 404)
        }
        await store.load()
        XCTAssertTrue(store.notice?.contains("升级") == true)
        XCTAssertFalse(store.writable)
    }
}
