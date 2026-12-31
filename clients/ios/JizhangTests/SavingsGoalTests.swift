import Foundation
import XCTest
@testable import Jizhang

final class SavingsGoalTests: LedgerBillTestCase {
    static let empty = """
    {"contractVersion":1,"savingsVersion":1,"source":"manual-confirmed","revision":0,"userId":"fixture",
     "calculatedAt":1793268000000,"progress":{"asOf":1793268000000,"reserve":null},"savings":null}
    """
    static let page = """
    {"contractVersion":1,"savingsVersion":1,"source":"manual-confirmed","revision":3,"userId":"fixture",
     "calculatedAt":1793268000000,"progress":{"asOf":1793268000000,"reserve":{"source":"manual-confirmed",
     "openingCents":20000,"openingAt":1790812800000,"depositCents":60000,"withdrawalCents":10000,"balanceCents":70000}},
     "savings":{"targetCents":100000,"dueDay":"2026-11-01","daysLeft":3,"gapCents":30000,"surplusCents":0,
     "progressBasisPoints":7000,"reminderDays":3,"reminder":"soon"}}
    """
    static let entries = """
    {"userId":"fixture","source":"manual-confirmed","revision":3,"contractVersion":1,"items":[
     {"id":"out","goal":"reserve","kind":"withdrawal","amountCents":10000,"date":1793200000000,"note":"临时取用"},
     {"id":"in","goal":"reserve","kind":"deposit","amountCents":60000,"date":1791000000001,"note":"本月存入"}],
     "total":2,"limit":50,"hasMore":false,"nextCursor":null}
    """
    private let now = Date(timeIntervalSince1970: 1793268000)

    private func book(_ text: String = page) throws -> SavingsGoalBook {
        try JSONDecoder().decode(SavingsGoalBook.self, from: Data(text.utf8))
    }
    private func entries(_ text: String = entries) throws -> SavingsGoalHistory.Page {
        try JSONDecoder().decode(SavingsGoalHistory.Page.self, from: Data(text.utf8))
    }

    func testSummaryVerifiesBeijingDateBalanceGapRatioAndReminder() throws {
        let current = try book()
        XCTAssertTrue(current.valid)
        XCTAssertTrue(try book(Self.empty).valid)
        XCTAssertEqual(current.target?.reminderText(hidden: true), "有一条存钱提醒")
        XCTAssertEqual(current.target?.reminderText(hidden: false), "距离目标日还有 3 天")
        for (before, after) in [("manual-confirmed", "other"), ("30000", "30001"), ("70000", "70001"),
                                ("7000,", "6999,"), ("2026-11-01", "2026-11-31"), ("soon", "overdue"),
                                (#""daysLeft":3"#, #""daysLeft":4"#), (#""reminderDays":3"#, #""reminderDays":null"#)] {
            XCTAssertFalse(try book(Self.page.replacingOccurrences(of: before, with: after)).valid, before)
        }
        XCTAssertThrowsError(try book(Self.empty.replacingOccurrences(of: #""savingsVersion":1,"#, with: "")))
    }

    func testTargetAndOpeningAreExplicitOnlyOnSetupAndReminderCanBeTurnedOff() throws {
        var draft = SavingsGoalDraft(book: try book(Self.empty), action: .target, now: now)
        XCTAssertThrowsError(try draft.write(now: now))
        draft.amount = "1000.01"
        draft.opening = "0"
        draft.reminders = true
        draft.lead = 0
        let first = try draft.write(now: now)
        XCTAssertEqual(first.method, "PUT")
        XCTAssertEqual(first.path, "/financial-goals/target")
        XCTAssertEqual(first.body["openingCents"], .integer(0))
        XCTAssertEqual(first.body["targetCents"], .integer(100001))
        XCTAssertEqual(first.body["reminderDays"], .integer(0))
        XCTAssertEqual(first.body["openingAt"], .integer(1793268000000))
        draft = SavingsGoalDraft(book: try book(), action: .target, now: now)
        draft.reminders = false
        let off = try draft.write(now: now)
        XCTAssertEqual(off.body.objectValue?["reminderDays"], .null)
        XCTAssertNil(off.body.objectValue?["openingCents"])
        XCTAssertEqual(off.body["dueDay"], .string("2026-11-01"))
        XCTAssertEqual(off.body["expectedRevision"], .integer(3))
        XCTAssertEqual(off.body["expectedUserId"], .string("fixture"))
    }

    func testDepositWithdrawalAndOpeningValidateAmountsAndTimes() throws {
        var draft = SavingsGoalDraft(book: try book(), action: .add, now: now)
        draft.amount = "700.01"
        draft.note = "  备用  "
        let deposit = try draft.write(now: now)
        XCTAssertEqual(deposit.body["note"], .string("备用"))
        XCTAssertEqual(deposit.body["goal"], .string("reserve"))
        XCTAssertEqual(deposit.expectedStatus, 201)
        draft.kind = .withdrawal
        XCTAssertThrowsError(try draft.write(now: now))
        draft.amount = "700"
        XCTAssertEqual(try draft.write(now: now).body["kind"], .string("withdrawal"))
        draft.date = Date(timeIntervalSince1970: 1790812799)
        XCTAssertThrowsError(try draft.write(now: now))
        draft = SavingsGoalDraft(book: try book(), action: .opening)
        draft.opening = "123.45"
        let corrected = try draft.write(now: now)
        XCTAssertEqual(corrected.path, "/financial-goals/opening")
        XCTAssertEqual(corrected.body["openingAt"], .integer(1790812800000))
        XCTAssertEqual(corrected.body["openingCents"], .integer(12345))
    }

    func testHistoryChecksScopeRevisionOrderAndCursorBeforeAppending() throws {
        let snapshot = try book()
        var history = SavingsGoalHistory()
        XCTAssertTrue(history.path.contains("goal=reserve"))
        for (before, after) in [("fixture", "other"), ("reserve", "investment"), ("out", "in"),
                                ("1793200000000", "1790999999999"), (#""revision":3"#, #""revision":2"#),
                                (#""nextCursor":null"#, #""nextCursor":"unexpected""#)] {
            let invalid = try entries(Self.entries.replacingOccurrences(of: before, with: after))
            XCTAssertThrowsError(try history.append(invalid, book: snapshot))
            XCTAssertTrue(history.entries.isEmpty)
        }
        try history.append(entries(), book: snapshot)
        XCTAssertEqual(history.entries.map(\.id), ["out", "in"])
        XCTAssertThrowsError(try history.append(entries(), book: snapshot))
    }

    func testNextPageRequiresSameRevisionAndNoDuplicateAcrossBoundary() throws {
        let snapshot = try book()
        let prototype = try entries().items[0]
        func row(_ index: Int) -> SavingsGoalEntry {
            SavingsGoalEntry(id: "row-\(index)", goal: prototype.goal, note: "", kind: .deposit,
                             amountCents: 100, date: prototype.date - Int64(index), deletedAt: nil)
        }
        func page(_ items: [SavingsGoalEntry], revision: Int64, next: String?) -> SavingsGoalHistory.Page {
            .init(userId: snapshot.userId, source: snapshot.state.source, contractVersion: 1, revision: revision,
                  items: items, total: 51, limit: 50, hasMore: next != nil, nextCursor: next)
        }
        var history = SavingsGoalHistory()
        try history.append(page((0..<50).map(row), revision: 3, next: "next"), book: snapshot)
        XCTAssertTrue(history.path.contains("cursor=next"))
        XCTAssertThrowsError(try history.append(page([row(50)], revision: 4, next: nil), book: snapshot))
        XCTAssertThrowsError(try history.append(page([row(49)], revision: 3, next: nil), book: snapshot))
        XCTAssertEqual(history.entries.count, 50)
        try history.append(page([row(50)], revision: 3, next: nil), book: snapshot)
        XCTAssertEqual(history.entries.count, 51)
        XCTAssertNil(history.cursor)
    }

    func testChangeAndDeletionMatchOnlyTheRightEntryAndReceipt() throws {
        let original = try entries().items[1]
        let edit = try SavingsGoalDraft(book: book(), action: .change, entry: original).write(now: now)
        XCTAssertEqual(edit.body["date"], .integer(1791000000001))
        XCTAssertEqual(edit.path, "/financial-goals/entries/in")
        XCTAssertEqual(edit.method, "PATCH")
        var result = try XCTUnwrap(JSONDecoder().decode(JSONValue.self, from: Data(Self.page.utf8)).objectValue)
        var row = try XCTUnwrap(edit.body.objectValue)
        row["id"] = .string("in")
        result["revision"] = .integer(4)
        result["entry"] = .object(row)
        XCTAssertTrue(edit.matches(.object(result)))
        row["amountCents"] = .integer(60001)
        result["entry"] = .object(row)
        XCTAssertFalse(edit.matches(.object(result)))
        let remove = try SavingsGoalDraft(book: book(), action: .remove, entry: original).write(now: now)
        XCTAssertEqual(remove.method, "DELETE")
        XCTAssertFalse(remove.matches(.object(result)))
        row["deletedAt"] = .integer(1793268000000)
        row["amountCents"] = .integer(60000)
        result["entry"] = .object(row)
        var receipt: [String: JSONValue] = ["method": .string("DELETE"), "operationId": .string(remove.operationID),
            "resource": .string("/api/v1" + remove.path), "statusCode": .integer(200), "response": .object(result)]
        XCTAssertTrue(remove.matchesReceipt(.object(receipt)))
        receipt["method"] = .string("POST")
        XCTAssertFalse(remove.matchesReceipt(.object(receipt)))
    }

    @MainActor func testTimeoutRestartAndExplicitRetryUseOriginalTargetRequest() async throws {
        let first = try api()
        let store = SavingsGoalStore(api: first)
        let original = try SavingsGoalDraft(book: book(), action: .target).write()
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" && request.url?.path == "/api/v1/financial-goals" {
                return try Self.respond(request, Self.page)
            }
            throw URLError(.timedOut)
        }
        await store.load()
        await store.confirm(original)
        XCTAssertEqual(store.pending, original)
        XCTAssertEqual(first.ledgerRevision, 0)
        first.invalidate()
        let other = try api(user: "other")
        defer { other.invalidate() }
        XCTAssertNil(try other.offlineBills?.onlineCheckpoint(SavingsGoalWrite.self, api: other, for: "other"))
        let second = try api()
        defer { second.invalidate() }
        let recovered = SavingsGoalStore(api: second)
        var actions = [String]()
        let updated = Self.page.replacingOccurrences(of: #""revision":3"#, with: #""revision":4"#)
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "PUT" {
                actions.append("put")
                XCTAssertEqual(try Self.body(request), original.body)
                return try Self.respond(request, updated)
            }
            if request.url?.path == "/api/v1/financial-goals" {
                return try Self.respond(request, actions.contains("put") ? updated : Self.page)
            }
            XCTAssertEqual(request.url?.path, "/api/v1" + original.receiptPath)
            actions.append("lookup")
            return try Self.respond(request, "{}", status: 404)
        }
        await recovered.load()
        XCTAssertEqual(actions, ["lookup"])
        XCTAssertTrue(recovered.canRetry)
        await recovered.load(retry: true)
        XCTAssertEqual(actions, ["lookup", "lookup", "put"])
        XCTAssertNil(recovered.pending)
        XCTAssertTrue(recovered.writable)
        XCTAssertEqual(second.ledgerRevision, 1)
    }

    @MainActor func testUnfundedCorrectionCanBeReviewedWithoutRetrying() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = SavingsGoalStore(api: api)
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" { return try Self.respond(request, Self.page) }
            return try Self.respond(request, #"{"error":{"code":"FINANCIAL_GOAL_HISTORY_CONFLICT"}}"#, status: 409)
        }
        await store.load()
        let remove = try SavingsGoalDraft(book: book(), action: .remove, entry: entries().items[1]).write()
        await store.confirm(remove)
        XCTAssertNil(store.pending)
        XCTAssertFalse(store.canRetry)
        XCTAssertTrue(store.notice?.contains("取出") == true)
        XCTAssertEqual(api.ledgerRevision, 0)
        await store.load()
        XCTAssertTrue(store.writable)
    }
}
