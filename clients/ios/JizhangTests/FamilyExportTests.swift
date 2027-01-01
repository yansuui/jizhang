import Foundation
import XCTest
@testable import Jizhang

enum FamilyExportFixture {
    static let owner = FamilyScope(userId: "11111111-1111-4111-8111-111111111111",
                                   spaceId: "22222222-2222-4222-8222-222222222222",
                                   grantId: "33333333-3333-4333-8333-333333333333", name: "共同生活", role: .owner)
    static let operation = "44444444-4444-4444-8444-444444444444"
    static let range = FamilyExportRange(fromDay: "2025-01-01", toDay: "2025-01-02")!
    static let header = "\u{FEFF}id,date,type,amountCents,accountName,categoryName"
    static let row = "bill,1735660800000,0,1234,现金,餐饮"
    static func csv(_ text: String = header + "\n" + row, operationId: String = operation,
                    overriding headers: [String: String] = [:]) -> FamilyDownload {
        let original = ["x-user-id": owner.userId, "x-space-id": owner.spaceId, "x-grant-id": owner.grantId,
                        "x-operation-id": operationId, "cache-control": "no-store"]
        return FamilyDownload(data: Data(text.utf8), mimeType: "text/csv", headers: original.merging(headers) { _, new in new })
    }

    static func metadata(operationId: String = operation, delivery: String = "finished", count: Int = 1,
                         overriding fields: [String: Any] = [:]) throws -> FamilyDownload {
        let original: [String: Any] = ["userId": owner.userId, "spaceId": owner.spaceId, "grantId": owner.grantId,
            "operationId": operationId, "fromDay": "2025-01-01", "toDay": "2025-01-02", "rowCount": count, "delivery": delivery]
        let data = try JSONSerialization.data(withJSONObject: original.merging(fields) { _, new in new })
        return FamilyDownload(data: data, mimeType: "application/json", headers: ["cache-control": "no-store"])
    }

    static func event(seq: Int, action: String = "created") -> [String: Any] {
        var item: [String: Any] = ["seq": seq, "event": action, "actorId": owner.userId, "createdAt": 1735660800000,
            "grantId": owner.grantId, "operationId": operation, "resourceId": owner.spaceId, "role": "owner"]
        if action == "export" {
            item["role"] = NSNull()
            item["resourceId"] = operation
            item["fromDay"] = "2025-01-01"
            item["toDay"] = "2025-01-02"
            item["delivery"] = "finished"
            item["rowCount"] = 1
        }
        return item
    }

    static func page(_ items: [[String: Any]], cursor: String? = nil) throws -> FamilyAuditPage {
        let data = try JSONSerialization.data(withJSONObject: ["items": items, "nextCursor": cursor as Any])
        return try JSONDecoder().decode(FamilyAuditPage.self, from: data)
    }
}

final class FamilyExportTests: XCTestCase {
    private typealias Fixture = FamilyExportFixture
    private let request = FamilyExportRequest(scope: Fixture.owner, range: Fixture.range, operationId: Fixture.operation)!

    func testInclusiveBeijingSelectionEncodesNextMidnightAndSixExplicitFields() throws {
        let first = Date(timeIntervalSince1970: 1_735_660_800)
        let last = Date(timeIntervalSince1970: 1_735_747_199)
        XCTAssertEqual(FamilyExportRange(first: first, last: last), Fixture.range)
        XCTAssertEqual(request.fields, ["fromDay": .string("2025-01-01"), "toDay": .string("2025-01-02"),
            "columns": .array([.string("id"), .string("date"), .string("type"), .string("amountCents"),
                               .string("accountName"), .string("categoryName")])])
        XCTAssertNil(FamilyExportRange(first: last.addingTimeInterval(1), last: first))
        XCTAssertNotNil(FamilyExportRange(fromDay: "2024-02-29", toDay: "2024-03-01"))
        for day in ["2024-02-30", "2024-1-1", "2024-01-00", "2024-02-01 ", "2025-01-02", "2025-01-03"] {
            XCTAssertNil(FamilyExportRange(fromDay: day, toDay: "2025-01-02"), day)
        }
    }

    func testOnlyOwnerCanFreezeAnExportAndOnlyTheirCurrentGrantCanQueryIt() throws {
        let own = Fixture.owner
        for role in [FamilyRole.viewer, .editor] {
            let scope = FamilyScope(userId: own.userId, spaceId: own.spaceId, grantId: own.grantId, name: own.name, role: role)
            XCTAssertNil(FamilyExportRequest(scope: scope, range: Fixture.range))
        }
        let item = Fixture.event(seq: 6, action: "export")
        let event = try XCTUnwrap(Fixture.page([item]).items.first)
        XCTAssertEqual(event.statusRequest(in: own)?.operationId, Fixture.operation)
        for key in ["actorId", "grantId"] {
            var other = item
            other[key] = "55555555-5555-4555-8555-555555555555"
            XCTAssertNil(try Fixture.page([other]).items.first?.statusRequest(in: own))
        }
        XCTAssertNil(try Fixture.page([Fixture.event(seq: 1)]).items.first?.statusRequest(in: own))
    }

    func testAuditStatusAcceptsAnExistingVersionSevenExportOperation() throws {
        var item = Fixture.event(seq: 6, action: "export")
        let operation = "44444444-4444-7444-8444-444444444444"
        item["operationId"] = operation
        item["resourceId"] = operation
        let event = try XCTUnwrap(Fixture.page([item]).items.first)
        let request = try XCTUnwrap(event.statusRequest(in: Fixture.owner))
        XCTAssertEqual(request.operationId, operation)
        XCTAssertEqual(try request.receipt(from: Fixture.metadata(operationId: operation)).delivery, .finished)
        XCTAssertNil(FamilyExportRequest(scope: Fixture.owner, range: Fixture.range, operationId: "invalid"))
    }

    func testCSVAcceptsOnlyBOMAndExactColumnsIncludingEscapedNamesAndNewlines() throws {
        XCTAssertEqual(try request.rowCount(in: Fixture.csv(Fixture.header)), 0)
        let text = Fixture.header + "\n" + Fixture.row + "\nb,1735747199999,1,9007199254740991,\"' \t+1,\"\"账户\"\"\r\n下一行\",\"'=1,餐饮\n分类\""
        XCTAssertEqual(try request.rowCount(in: Fixture.csv(text)), 2)
        for text in [String(Fixture.header.dropFirst()), Fixture.header + ",note", Fixture.header + "\n",
                     Fixture.header.replacingOccurrences(of: "accountName,categoryName", with: "categoryName,accountName")] {
            XCTAssertThrowsError(try request.rowCount(in: Fixture.csv(text)))
        }
    }

    func testCSVRejectsInvalidEncodingScopeMIMEOrCachePolicy() throws {
        for key in ["x-user-id", "x-space-id", "x-grant-id", "x-operation-id", "cache-control"] {
            XCTAssertThrowsError(try request.rowCount(in: Fixture.csv(overriding: [key: "wrong"])))
        }
        let good = Fixture.csv()
        XCTAssertThrowsError(try request.rowCount(in: FamilyDownload(data: good.data + Data([0xff]), mimeType: "text/csv", headers: good.headers)))
        XCTAssertThrowsError(try request.rowCount(in: FamilyDownload(data: good.data, mimeType: "text/plain", headers: good.headers)))
    }

    func testCSVRejectsTruncationOverflowExtraDataFormulaAndOutOfRangeRows() {
        for row in ["a,1735660800000,1,2,账户", Fixture.row + ",秘密", Fixture.row + "\n" + Fixture.row,
                    "a,1735660799999,0,1,a,b", "a,1735747200000,0,1,a,b", "a,1735660800000,2,1,a,b",
                    "a,1735660800000,0,0,a,b", "a,1735660800000,0,9007199254740992,a,b",
                    "a,1735660800000,0,1,\"a,b", "a,1735660800000,0,1,\"a\"b,c", "a,1735660800000,0,1,a,b\"",
                    "=1,1735660800000,0,1,a,b", "a,1735660800000,0,1,\u{200B} \t＝1,b", "a,1735660800000,0,1,a,@x"] {
            XCTAssertThrowsError(try request.rowCount(in: Fixture.csv(Fixture.header + "\n" + row)), row)
        }
    }

    func testJSONIsStatusOnlyAndBoundToReceiptScopeAndRange() throws {
        for state in ["started", "finished", "interrupted"] {
            let receipt = try request.receipt(from: Fixture.metadata(delivery: state))
            XCTAssertEqual(receipt.delivery.rawValue, state)
            XCTAssertEqual(receipt.rowCount, 1)
        }
        for key in ["userId", "grantId", "spaceId", "operationId", "fromDay", "toDay", "delivery"] {
            XCTAssertThrowsError(try request.receipt(from: Fixture.metadata(overriding: [key: "other"])))
        }
        XCTAssertThrowsError(try request.receipt(from: Fixture.metadata(count: -1)))
        XCTAssertThrowsError(try request.receipt(from: Fixture.csv()))
    }

    func testAuditNeverMergesAnOverlappingOrUnorderedPage() throws {
        var audit = FamilyAuditList()
        let recent = (2...51).reversed().map { Fixture.event(seq: $0) }
        let cursor = "50." + String(repeating: "a", count: 43)
        try audit.apply(Fixture.page(recent, cursor: cursor), after: nil)
        XCTAssertThrowsError(try audit.apply(Fixture.page([Fixture.event(seq: 2)]), after: cursor))
        XCTAssertThrowsError(try audit.apply(Fixture.page([Fixture.event(seq: 1)]), after: "old"))
        XCTAssertThrowsError(try audit.apply(Fixture.page([Fixture.event(seq: 3), Fixture.event(seq: 5)]), after: nil))
        XCTAssertEqual(audit.items.count, 50)
        try audit.apply(Fixture.page([Fixture.event(seq: 1)]), after: cursor)
        XCTAssertEqual(audit.items.count, 51)
        XCTAssertNil(audit.nextCursor)
        try audit.apply(Fixture.page([Fixture.event(seq: 3)]), after: nil)
        XCTAssertEqual(audit.items.map(\.seq), [3])
    }
}
