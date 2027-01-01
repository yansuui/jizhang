import Foundation
import XCTest
@testable import Jizhang

final class LedgerInvestmentTests: LedgerBillTestCase {
    static let full = """
    {"userId":"fixture","calculatedAt":1791432000000,"revision":1,"missingPriceCount":1,
     "feeCents":100,"costCents":10100,"dividendCents":0,"realizedCents":0,"valueCents":10100,
     "marketValueCents":null,"unrealizedCents":null,"totalGainCents":null,
     "accounts":[{"id":"cash","name":"结算","updatedAt":42,"disabled":false,"includeInAssets":true}],
     "items":[{"accountId":"cash","name":"示例组合","quantityMicros":10000000,"costCents":10100,"valueCents":10100,
     "feeCents":100,"realizedCents":0,"dividendCents":0,"priceCents":null,"priceAt":null,
     "marketValueCents":null,"unrealizedCents":null,"totalGainCents":null,
     "entries":[{"name":"示例组合","revision":1,"accountId":"cash","date":1790000000000,"kind":"buy",
     "quantityMicros":10000000,"amountCents":10000,"feeCents":100,"priceCents":0,"soldCostCents":0,
     "cashCents":-10100,"realizedCents":0,"remainingMicros":10000000,"remainingCostCents":10100}]}]}
    """
    static let empty = """
    {"userId":"fixture","calculatedAt":1791432000000,"revision":0,"missingPriceCount":0,"accounts":[],"items":[],
    "feeCents":0,"costCents":0,"dividendCents":0,"realizedCents":0,"valueCents":0,"marketValueCents":0,
    "unrealizedCents":0,"totalGainCents":0}
    """
    private func decode(_ page: String = full) throws -> LedgerInvestmentBook {
        try JSONDecoder().decode(LedgerInvestmentBook.self, from: Data(page.utf8))
    }
    private var draft: LedgerInvestmentDraft {
        .init(kind: .sell, accountID: "cash", name: "示例组合", quantity: "4", amount: "48", fee: "0.50",
              date: Date(timeIntervalSince1970: 1791432000))
    }

    func testMissingPriceCannotBecomeZeroAndEntriesMustReconcile() throws {
        XCTAssertTrue(try decode().valid)
        XCTAssertTrue(try decode(Self.empty).valid)
        for (key, value) in [("\"marketValueCents\":null", "\"marketValueCents\":0"),
                             ("\"missingPriceCount\":1", "\"missingPriceCount\":0"),
                             ("\"cashCents\":-10100", "\"cashCents\":-10000"),
                             ("\"remainingMicros\":10000000", "\"remainingMicros\":9999999"),
                             ("\"revision\":1", "\"revision\":2"), ("\"remainingCostCents\":10100", "\"remainingCostCents\":0")] {
            XCTAssertFalse(try decode(Self.full.replacingOccurrences(of: key, with: value)).valid)
        }
    }

    func testExactFractionalUnitsAndSafeRange() throws {
        for value: Int64 in [1, 10001, 1000000, 1000010, 9007199254740991] {
            XCTAssertEqual(try LedgerInvestmentDraft.micros(LedgerInvestmentDraft.units(value)), value)
        }
        for text in ["", ".1", "0", "1.0000001", "-2", "1e3", "1.", "9007199254.740992"] {
            XCTAssertThrowsError(try LedgerInvestmentDraft.micros(text))
        }
    }

    func testWriteLocksIdentityAccountRevisionTimeAndAmount() throws {
        let book = try decode()
        let write = try draft.write(book: book)
        XCTAssertEqual(write.body["expectedUserId"], .string("fixture"))
        XCTAssertEqual(write.body["expectedAccountUpdatedAt"], .integer(42))
        XCTAssertEqual(write.body["expectedRevision"], .integer(1))
        XCTAssertEqual(write.body["quantityMicros"], .integer(4000000))
        XCTAssertEqual(write.body["amountCents"], .integer(4800))
        XCTAssertEqual(write.body["feeCents"], .integer(50))
        XCTAssertNotEqual(write.id, try draft.write(book: book).id)
        XCTAssertFalse(write.matches(.object(["request": write.body, "revision": .integer(1)])))
        XCTAssertTrue(write.matches(.object(["request": write.body, "revision": .integer(2)])))
        var quote = draft
        quote.kind = .quote
        quote.amount = "0"
        let body = try quote.write(book: book).body
        for field in ["priceCents","amountCents","feeCents","quantityMicros"] { XCTAssertEqual(body[field], .integer(0)) }
    }

    func testRejectsDisabledAccountOversellAndInvalidTime() throws {
        let disabled = try decode(Self.full.replacingOccurrences(of: "false", with: "true"))
        let book = try decode()
        XCTAssertThrowsError(try draft.write(book: disabled))
        var order = draft
        order.quantity = "10.000001"
        XCTAssertThrowsError(try order.write(book: book))
        order = draft
        order.fee = "48.01"
        XCTAssertThrowsError(try order.write(book: book))
        order = draft
        XCTAssertThrowsError(try order.write(book: book, now: order.date.addingTimeInterval(-1)))
        order.date = Date(timeIntervalSince1970: 1780000000)
        XCTAssertThrowsError(try order.write(book: book))
    }

    @MainActor func testLostResponseIsRecoveredAcrossRestartWithOnePostAndNoCrossAccountLookup() async throws {
        let write = try draft.write(book: decode())
        let first = try api()
        let store = LedgerOnlineStore<LedgerInvestmentBook>(api: first)
        var posts = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "POST" {
                XCTAssertEqual(try Self.body(request), write.body)
                posts += 1
                throw URLError(.timedOut)
            }
            guard request.url?.path == "/api/v1/investments" else { throw URLError(.notConnectedToInternet) }
            return try Self.respond(request, Self.full)
        }
        await store.load()
        await store.confirm(write)
        XCTAssertEqual(store.pending, write)
        XCTAssertFalse(store.writable)
        first.invalidate()
        let other = try api(user: "other")
        defer { other.invalidate() }
        XCTAssertNil(try other.offlineBills?.onlineCheckpoint(LedgerInvestmentWrite.self, api: other, for: "other"))
        let second = try api()
        defer { second.invalidate() }
        let recovered = LedgerOnlineStore<LedgerInvestmentBook>(api: second)
        let receipt: JSONValue = .object(["operationId": .string(write.operationID), "method": .string("POST"),
            "resource": .string("/api/v1/investments"), "statusCode": .integer(201),
            "response": .object(["request": write.body, "revision": .integer(2)])])
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path == "/api/v1/investments" { return try Self.respond(request, Self.full) }
            XCTAssertEqual(request.url?.lastPathComponent, write.operationID)
            return try Self.respond(request, String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self))
        }
        await recovered.load()
        XCTAssertNil(recovered.pending)
        XCTAssertTrue(recovered.writable)
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(second.ledgerRevision, 1)
    }

    @MainActor func testConflictAndUnsupportedServerRequireReload() async throws {
        let client = try api()
        defer { client.invalidate() }
        let store = LedgerOnlineStore<LedgerInvestmentBook>(api: client)
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" { return try Self.respond(request, Self.full) }
            return try Self.respond(request, #"{"error":{"code":"CONFLICT","message":"fixture"}}"#, status: 409)
        }
        await store.load()
        await store.confirm(try draft.write(book: decode()))
        XCTAssertNil(store.pending)
        XCTAssertFalse(store.writable)
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return try Self.respond(request, "{}", status: 404)
        }
        await store.load()
        XCTAssertTrue(store.notice?.contains("升级") == true)
        XCTAssertFalse(store.writable)
        XCTAssertEqual(client.ledgerRevision, 0)
    }
}

#if canImport(SwiftUI)
import SwiftUI

extension LedgerInvestmentTests {
    @MainActor func testInvestmentsAt375PointsWithPrivacyAndLargeText() async throws {
        let client = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; client.invalidate() }
        for (name, hidden, dark, empty) in [
            ("investments", false, false, false), ("investments-dark", false, true, false),
            ("investments-private", true, true, false), ("investments-empty", false, false, true)
        ] {
            privacy.isBalanceHidden = hidden
            let ready = hidden ? nil : expectation(description: name)
            CoreMockURLProtocol.setHandler { request in
                XCTAssertFalse(hidden)
                XCTAssertEqual(request.httpMethod, "GET")
                ready?.fulfill()
                return try Self.respond(request, empty ? Self.empty : Self.full)
            }
            try await captureJizhangPreview(name, ready: ready, appearance: dark ? .dark : .light,
                                            captureBottom: dark && !hidden) {
                LedgerInvestmentsView(api: client)
                    .environment(\.dynamicTypeSize, dark ? .accessibility1 : .large)
                    .environment(\.scenePhase, .active)
            }
        }
        XCTAssertEqual(client.ledgerRevision, 0)
    }
}
#endif
