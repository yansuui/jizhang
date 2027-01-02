import Foundation
import XCTest
@testable import Jizhang

final class LedgerExchangeRateTests: XCTestCase {
    private let book = LedgerExchangeBook(userId: "fixture", today: "2026-02-01", baseCurrency: "CNY",
                                          currencies: LedgerExchangeBook.scale)
    private let date = Date(timeIntervalSince1970: 1_769_875_199.999)

    func testPrecisionAndSafeIntegerRendering() {
        for (currency, value, minor, display) in [
            ("JPY", "0001", Int64(1), "1 JPY"), ("KWD", "-0.001", -1, "−0.001 KWD"),
            ("CNY", "90071992547409.91", 9_007_199_254_740_991, "90071992547409.91 CNY"),
            ("USD", "1.2", 120, "1.20 USD")
        ] {
            let input = LedgerExchangeInput(currency: currency, amount: value, date: date)
            XCTAssertEqual(input.original?.minor, minor)
            XCTAssertEqual(input.original?.display, display)
        }
        for amount in ["1e2", "+1", " 1", ".1", "1.", "1.000", "90071992547409.92", "--1", "-"] {
            XCTAssertNil(LedgerExchangeInput(amount: amount).original)
        }
        XCTAssertNil(LedgerExchangeInput(currency: "JPY", amount: "1.0").original)
        XCTAssertTrue(LedgerExchangeInput.validRate("0.000000000001"))
        for value in ["", "0", "-1", "1.0000000000001", "7,1"] {
            XCTAssertFalse(LedgerExchangeInput.validRate(value))
        }
    }

    func testBeijingBoundaryAndMissingPrice() throws {
        let input = LedgerExchangeInput(date: date)
        XCTAssertEqual(input.day, "2026-01-31")
        XCTAssertEqual(LedgerExchangeInput(date: date.addingTimeInterval(0.001)).day, "2026-02-01")
        let request = try XCTUnwrap(input.request(book: book))
        let missing = LedgerExchangePreview(userId: "fixture", day: input.day, original: try XCTUnwrap(input.original),
                                            converted: nil, latest: nil, selected: nil, trialValue: nil)
        XCTAssertTrue(missing.matches(input, request: request))
        XCTAssertNil(missing.confirmation(input: input, book: book))
        XCTAssertFalse(missing.matches(input, request: .object(["expectedUserId": .string("other")])))
        let wrong = LedgerExchangePreview(userId: "fixture", day: input.day, original: missing.original,
                                          converted: .init(currency: "CNY", minor: 0),
                                          latest: nil, selected: nil, trialValue: nil)
        XCTAssertFalse(wrong.matches(input, request: request))
    }

    func testHistoricalVersionCannotBeSilentlyReplaced() throws {
        let input = LedgerExchangeInput(date: date)
        let id = UUID().uuidString
        func rate(_ revision: Int64, _ value: String) -> LedgerExchangeRate {
            LedgerExchangeRate(id: id, from: "USD", to: "CNY", day: input.day, value: value,
                               source: "manual", revision: revision, recordedAt: 1)
        }
        let latest = rate(2, "7.15")
        let request = try XCTUnwrap(input.request(book: book, previous: latest, revision: 1))
        let prior = LedgerExchangePreview(userId: "fixture", day: input.day, original: try XCTUnwrap(input.original),
                                         converted: .init(currency: "CNY", minor: 710), latest: latest,
                                         selected: rate(1, "7.10"), trialValue: nil)
        XCTAssertTrue(prior.matches(input, request: request))
        XCTAssertFalse(prior.matches(input, request: try XCTUnwrap(input.request(book: book))))
        XCTAssertNil(input.request(book: book, previous: latest, revision: 3))
        XCTAssertNil(prior.confirmation(input: input, book: book))
    }

    func testConfirmationContainsOnlyTheRateAndMatchesOneReceipt() throws {
        let input = LedgerExchangeInput(amount: "2", date: date, rate: "7.10")
        let preview = LedgerExchangePreview(userId: "fixture", day: input.day, original: try XCTUnwrap(input.original),
                                           converted: .init(currency: "CNY", minor: 1420), latest: nil,
                                           selected: nil, trialValue: "7.10")
        let write = try XCTUnwrap(preview.confirmation(input: input, book: book))
        XCTAssertNil(write.body.objectValue?["amount"])
        XCTAssertEqual(write.body["expectedRevision"], .integer(0))
        var fields = try XCTUnwrap(write.body.objectValue)
        fields["revision"] = .integer(1)
        fields["id"] = .string(UUID().uuidString)
        let response = JSONValue.object(["request": write.body, "revision": .integer(1), "rate": .object(fields)])
        XCTAssertTrue(write.matches(response))
        XCTAssertFalse(write.matches(.object(["request": write.body, "revision": .integer(2), "rate": .object(fields)])))
        XCTAssertFalse(write.matches(.object(["request": .null, "revision": .integer(1), "rate": .object(fields)])))
        var edited = input
        edited.amount = "3"
        XCTAssertNil(preview.confirmation(input: edited, book: book))
    }
}

#if canImport(SwiftUI)
import SwiftUI

final class LedgerExchangeScreenTests: LedgerBillTestCase {
    @MainActor func testExchangeRateEntryAndPrivacy() async throws {
        let client = try api()
        let privacy = HomePrivacyStore.shared
        let old = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = old; client.invalidate() }
        for hidden in [false, true] {
            privacy.isBalanceHidden = hidden
            let ready = hidden ? nil : expectation(description: "exchange")
            CoreMockURLProtocol.setHandler { request in
                XCTAssertFalse(hidden)
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertTrue(request.url?.path.hasSuffix("/exchange-rates") == true)
                ready?.fulfill()
                return try Self.respond(request, """
                {"userId":"fixture","today":"2026-02-01","baseCurrency":"CNY","currencies":{"CNY":2,"USD":2,"JPY":0,"KWD":3}}
                """)
            }
            try await captureJizhangPreview(hidden ? "exchange-private" : "exchange-large-dark", ready: ready,
                                            appearance: .dark, captureBottom: false) {
                LedgerExchangeRatesView(api: client)
                    .environment(\.dynamicTypeSize, .accessibility1).environment(\.scenePhase, .active)
            }
        }
        XCTAssertEqual(client.ledgerRevision, 0)
    }
}
#endif
