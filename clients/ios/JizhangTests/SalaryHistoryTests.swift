import Foundation
import XCTest
@testable import Jizhang

final class SalaryHistoryTests: XCTestCase {
    private static let salary = #"{"id":"salary-example","amountCents":12345,"date":1797307200123,"note":"示例收入","accountId":"cash","updatedAt":2}"#
    private static let bill = #"{"id":"corrected-example","type":1,"amountCents":12345,"date":1797307200123,"note":"示例收入","accountId":"cash","categoryId":"builtin-income-other","tags":[],"isRefund":false,"updatedAt":3}"#
    private static let categories = #"{"items":[{"id":"builtin-income-other","name":"其他收入","type":1,"icon":"other","color":0,"isBuiltin":true},{"id":"builtin-income-refund","name":"退款","type":1,"icon":"refund","color":0,"isBuiltin":true}]}"#
    private static let accounts = #"{"items":[{"id":"cash","name":"示例账户","initialBalanceCents":0,"type":0,"isBuiltin":false}]}"#

    func testCategorizedSalaryRetainsBillIdentityAndUsesSalaryFilter() throws {
        let raw = #"{"id":"bill-example","source":"transaction","kind":"salary","categoryId":"builtin-income-salary","accountId":"cash","amountCents":12345,"date":1797307200123,"note":"工资"}"#
        let entry = try JSONDecoder().decode(LedgerEntry.self, from: Data(raw.utf8))
        guard case .bill("builtin-income-salary", "cash") = entry.destination else { return XCTFail("工资分类账单应打开原账单") }
        let query = LedgerEntriesQuery(bills: LedgerBillQuery(), filter: .salary)
        XCTAssertTrue(entry.matches(query))
        XCTAssertEqual(entry.id.source, .transaction)
        XCTAssertTrue(query.path().contains("kind=salary"))
        XCTAssertFalse(entry.matches(.init(bills: LedgerBillQuery(), filter: .ordinary)))
        XCTAssertFalse(entry.matches(.init(bills: LedgerBillQuery(), filter: .refund)))
    }

    func testCorrectionSnapshotIncludesOriginalFactsAndOldResponsesCannotOfferCorrection() throws {
        let salary = try source()
        let snapshot = try XCTUnwrap(salary.correctionSnapshot)
        XCTAssertEqual(snapshot["amountCents"], .integer(12345))
        XCTAssertEqual(snapshot["date"], .integer(1797307200123))
        XCTAssertEqual(snapshot["updatedAt"], .integer(2))
        XCTAssertEqual(snapshot["grantId"], .null)
        XCTAssertEqual(snapshot["grantRevision"], .null)
        // A response lacking a version cannot safely form a correction precondition.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.salary.utf8)) as? [String: Any])
        object.removeValue(forKey: "updatedAt")
        XCTAssertNil(try JSONDecoder().decode(LedgerSalaryDetail.self, from: JSONSerialization.data(withJSONObject: object)).correctionSnapshot)
    }

    @MainActor func testCorrectionLocksMoneyAndDirectionAndKeepsExactMilliseconds() throws {
        let store = LedgerTransactionEditorStore(correctingSalary: try source())
        XCTAssertTrue(store.isSalaryCorrection)
        XCTAssertEqual(store.availableModes, [.income, .refund])
        XCTAssertFalse(store.setAmount(cents: 999))
        XCTAssertFalse(store.updateAmountFromTextInput("999"))
        XCTAssertFalse(store.applyKeypad(.clear))
        store.selectMode(.expense)
        XCTAssertEqual(store.draft.type, .income)
        XCTAssertEqual(store.draft.amount, "123.45")
        XCTAssertEqual(LedgerBillDates.milliseconds(store.draft.date), 1797307200123)
    }

    func testSalaryHintExplainsVisibilityAndRefundWinsOverCategory() {
        var draft = LedgerTransactionDraft()
        draft.type = .income
        draft.categoryId = "builtin-income-salary"
        XCTAssertTrue(draft.purposeHint.contains("工资记录"))
        draft.isRefund = true
        XCTAssertFalse(draft.purposeHint.contains("只计入一次"))
    }

    @MainActor func testCorrectionSendsOneKeyedRequestAndRecoversLostResponseWithoutReposting() async throws {
        let api = try makeAPI()
        defer { api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        let store = LedgerTransactionEditorStore(correctingSalary: try source())
        var frozen: [String: Any]?
        var writes = 0
        CoreMockURLProtocol.setHandler { request in
            let path = try XCTUnwrap(request.url?.path)
            if request.httpMethod == "POST" {
                writes += 1
                XCTAssertEqual(path, "/api/v1/salaries/salary-example/correction")
                frozen = try Self.body(request)
                throw URLError(.timedOut)
            }
            if path.contains("/operations/") {
                let operation = try XCTUnwrap(frozen?["operationId"] as? String)
                return try Self.response(request, #"{"operationId":"\#(operation)","method":"POST","resource":"/api/v1/salaries/salary-example/correction","statusCode":201,"response":\#(Self.bill)}"#)
            }
            return try Self.response(request, path.hasSuffix("/accounts") ? Self.accounts : Self.categories)
        }
        await store.load(api: api)
        XCTAssertTrue(store.ready)
        let saved = await store.save(api: api)
        XCTAssertFalse(saved)
        XCTAssertTrue(store.awaitingReconciliation)
        let body = try XCTUnwrap(frozen)
        XCTAssertEqual(body["amountCents"] as? Int, 12345)
        XCTAssertEqual(body["date"] as? Int64, 1797307200123)
        XCTAssertNotNil(body["expectedSalary"])
        let recovered = await store.reconcile(api: api)
        XCTAssertTrue(recovered)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(api.ledgerRevision, 1)
        XCTAssertFalse(store.awaitingReconciliation)
    }

    @MainActor func testCorrectionAndPendingSubmissionCannotMoveToAnotherLogin() async throws {
        let api = try makeAPI(), other = try makeAPI()
        defer { api.invalidate(); other.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        var writes = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "POST" { writes += 1; return try Self.response(request, Self.bill) }
            return try Self.response(request, request.url?.path.hasSuffix("/accounts") == true ? Self.accounts : Self.categories)
        }
        let store = LedgerTransactionEditorStore(correctingSalary: try source())
        await store.load(api: api)
        let wrongOwner = await store.save(api: other)
        XCTAssertFalse(wrongOwner)
        XCTAssertEqual(writes, 0)
        let saved = await store.save(api: api)
        XCTAssertTrue(saved)
        XCTAssertEqual(writes, 1)
    }

    private func source() throws -> LedgerSalaryDetail {
        try JSONDecoder().decode(LedgerSalaryDetail.self, from: Data(Self.salary.utf8))
    }
    @MainActor private func makeAPI() throws -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        return try APIClient(baseURL: ServerAddress.parse("https://example.com"), credentialStore: CoreMemoryCredentialStore(),
            restoreSession: false, configuration: config)
    }
    private static func response(_ request: URLRequest, _ json: String) throws -> (HTTPURLResponse, Data) {
        let url = try XCTUnwrap(request.url)
        return (try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])), Data(json.utf8))
    }
    private static func body(_ request: URLRequest) throws -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeContentData) }
                if count == 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
