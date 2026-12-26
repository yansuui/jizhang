import XCTest
import SwiftUI
import UIKit
@testable import Jizhang

final class MyAuditRegressionTests: XCTestCase {
    override func tearDown() {
        MyAuditURLProtocol.setHandler(nil)
        super.tearDown()
    }

    func testCancelledReplacementDoesNotRouteNextSelectionToTheOldFile() {
        var selection = NativeBatchFileSelection()
        XCTAssertTrue(selection.begin(replacing: 2, allowed: true))
        XCTAssertEqual(selection.replacingIndex, 2)
        _ = selection.finish() // The importer also finishes on cancellation or a read error.
        XCTAssertNil(selection.replacingIndex)
        XCTAssertFalse(selection.pending)
        XCTAssertTrue(selection.begin(replacing: nil, allowed: true))
        XCTAssertNil(selection.finish())
    }

    func testReplacementTargetIsConsumedExactlyOnce() {
        var selection = NativeBatchFileSelection()
        XCTAssertTrue(selection.begin(replacing: 0, allowed: true))
        XCTAssertEqual(selection.finish(), 0)
        XCTAssertNil(selection.finish())
        XCTAssertNil(selection.replacingIndex)
    }

    func testFileSelectionRejectsPendingAndDisallowedActions() {
        var selection = NativeBatchFileSelection()
        XCTAssertFalse(selection.begin(replacing: nil, allowed: false))
        XCTAssertFalse(selection.begin(replacing: -1, allowed: true))
        XCTAssertTrue(selection.begin(replacing: 1, allowed: true))
        XCTAssertFalse(selection.begin(replacing: 4, allowed: true))
        XCTAssertEqual(selection.replacingIndex, 1)
        XCTAssertEqual(selection.finish(), 1)
    }

    @MainActor func testPendingPhotoSelectionLocksStagingAndMutations() async throws {
        let api = try client(); defer { api.invalidate() }
        let store = NativeItemPhotoStore(api: api, itemID: "item-one")
        store.stage(try photoBytes(.blue))
        let original = try XCTUnwrap(store.draft?.bytes)
        let ticket = try XCTUnwrap(store.beginSelection())
        XCTAssertTrue(store.selectionPending)
        XCTAssertTrue(store.locked)
        XCTAssertNil(store.beginSelection())
        MyAuditURLProtocol.setHandler { _ in
            XCTFail("A pending local photo read must not issue a mutation")
            throw URLError(.badURL)
        }
        store.stage(try photoBytes(.green))
        await store.save()
        await store.remove()
        await store.startCutout()
        await store.chooseCandidate("candidate-one")
        XCTAssertEqual(store.draft?.bytes, original)
        XCTAssertEqual(api.ledgerRevision, 0)
        store.finishSelection(ticket, data: nil)
        XCTAssertFalse(store.locked)
        XCTAssertEqual(store.draft?.bytes, original)
    }

    @MainActor func testLatePhotoReadCannotUnlockOrReplaceANewerSelection() throws {
        let api = try client(); defer { api.invalidate() }
        let store = NativeItemPhotoStore(api: api, itemID: "item-one")
        let old = try XCTUnwrap(store.beginSelection())
        store.finishSelection(old, data: nil)
        let current = try XCTUnwrap(store.beginSelection())
        store.finishSelection(old, data: try photoBytes(.blue))
        XCTAssertTrue(store.selectionPending)
        XCTAssertNil(store.draft)
        store.finishSelection(current, data: try photoBytes(.green))
        XCTAssertFalse(store.selectionPending)
        XCTAssertNotNil(store.draft)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testRunningBatchAnalysisLocksSelectionAndCannotBeSubmittedTwice() async throws {
        let api = try client(); defer { api.invalidate() }
        let file = NativeBillFile(name: "alipay.csv", bytes: Data("original".utf8))
        let calls = MyAuditCounter()
        MyAuditURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/import-batches") { calls.increment() }
            if path.hasSuffix("/analyse") || path.contains("/files/") {
                XCTFail("Running analysis must lock further analysis and file mutations")
            }
            return try Self.batchResponse(request, file: file, analysis: "running")
        }
        let store = NativeBatchImportStore(api: api, conversationID: "conversation-one", batchID: nil)
        await store.attach([file])
        let row = try XCTUnwrap(store.rows.first)
        XCTAssertTrue(store.analysisRunning)
        XCTAssertFalse(store.editable)
        XCTAssertTrue(store.canCancel)
        store.toggle(row, on: true)
        store.setNote("row-one", note: "changed")
        await store.analyse()
        await store.mutateFiles(index: 0, replacement: file)
        XCTAssertTrue(store.selected.isEmpty)
        XCTAssertTrue(store.notes.isEmpty)
        XCTAssertEqual(calls.value, 1)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testCompletedAnalysisReloadsRowsAndChoicesWithoutChangingRevision() async throws {
        let api = try client(); defer { api.invalidate() }
        let file = NativeBillFile(name: "alipay.csv", bytes: Data("original".utf8))
        MyAuditURLProtocol.setHandler { try Self.batchResponse($0, file: file, analysis: "running") }
        let store = NativeBatchImportStore(api: api, conversationID: "conversation-one", batchID: nil)
        await store.attach([file])
        XCTAssertTrue(store.analysisRunning)
        XCTAssertEqual(store.categories["items"].arrayValue, [])
        MyAuditURLProtocol.setHandler { request in
            switch request.url?.lastPathComponent {
            case "rows":
                let row: [String: Any] = ["itemId": "row-one", "dateLabel": "2026-12-24", "note": "source note",
                    "amountCents": 3_500, "type": 0, "existing": false, "ignored": false,
                    "fallback": ["effectiveExistingId": "other", "categoryName": "旧名称"],
                    "ai": ["status": "complete", "categoryId": "food"]]
                return try Self.json(request, ["batchId": "batch-one", "version": 1, "viewRevision": "revision-one", "items": [row]])
            case "categories":
                return try Self.json(request, ["batchId": "batch-one", "version": 1, "viewRevision": "revision-one",
                    "categories": [["id": "other", "name": "其他", "type": 0], ["id": "food", "name": "餐饮", "type": 0]],
                    "items": [["suggestionId": "new", "name": "午餐", "type": 0]]])
            default: return try Self.batchResponse(request, file: file, analysis: "complete")
            }
        }
        await store.refresh()
        XCTAssertTrue(store.editable)
        XCTAssertEqual(store.categories["items"].arrayValue?.first?["suggestionId"].stringValue, "new")
        let row = try XCTUnwrap(store.rows.first)
        XCTAssertEqual(store.defaultCategoryTitle(for: row), "默认 · 其他")
        let recommendation = try XCTUnwrap(store.recommendedAssignment(for: row))
        XCTAssertEqual(recommendation, "food")
        store.toggle(row, on: true)
        XCTAssertTrue(store.assignments.isEmpty)
        store.setAssignment("row-one", value: recommendation)
        XCTAssertEqual(store.assignments["row-one"]?["categoryId"].stringValue, "food")
        store.setAssignment("row-one", value: "")
        XCTAssertTrue(store.assignments.isEmpty)
        let proposed = JSONValue.object(["ai": .object(["status": .string("complete"), "newSuggestionId": .string("new")])])
        XCTAssertEqual(store.defaultCategoryTitle(for: proposed), "请选择分类")
        XCTAssertEqual(store.recommendedAssignment(for: proposed), "suggestion:new")
        XCTAssertTrue(store.approved.isEmpty)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testAnalysisRetryKeepsRequestIDOnlyUntilFilesChange() async throws {
        let api = try client(); defer { api.invalidate() }
        let original = NativeBillFile(name: "alipay.csv", bytes: Data("original".utf8))
        let replacement = NativeBillFile(name: original.name, bytes: Data("replacement".utf8))
        let lock = NSLock()
        var ids: [String] = []
        MyAuditURLProtocol.setHandler { request in
            if request.url?.lastPathComponent == "analyse" {
                let stream = try XCTUnwrap(request.httpBody.map { InputStream(data: $0) } ?? request.httpBodyStream)
                stream.open(); defer { stream.close() }
                let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: stream) as? [String: Any])
                let id = try XCTUnwrap(body["clientRequestId"] as? String)
                lock.withLock { ids.append(id) }
                throw URLError(.networkConnectionLost)
            }
            let changed = request.url?.lastPathComponent == "replace" || request.url?.query?.contains("includeVersion=2") == true
            return try Self.batchResponse(request, file: changed ? replacement : original, version: changed ? 2 : 1)
        }
        let store = NativeBatchImportStore(api: api, conversationID: "conversation-one", batchID: nil)
        await store.attach([original])
        await store.analyse()
        await store.refresh()
        await store.analyse()
        await store.mutateFiles(index: 0, replacement: replacement)
        XCTAssertNil(store.error)
        XCTAssertTrue(store.originalsAvailable)
        await store.analyse()
        let requests = lock.withLock { ids }
        XCTAssertEqual(requests.count, 3)
        guard requests.count == 3 else { return }
        XCTAssertEqual(requests[0], requests[1])
        XCTAssertNotEqual(requests[1], requests[2])
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testConflictSelectionKeepsOnlyOneRowAndRejectsExistingOrIgnoredRows() async throws {
        let api = try client(); defer { api.invalidate() }
        let file = NativeBillFile(name: "alipay.csv", bytes: Data("original".utf8))
        func row(_ id: String, existing: Bool = false, ignored: Bool = false) -> JSONValue {
            .object(["itemId": .string(id), "dateLabel": .string("2026-12-24"), "note": .string("source"),
                     "amountCents": .integer(101), "type": .integer(0), "existing": .bool(existing),
                     "ignored": .bool(ignored), "conflictGroup": .string("one-group")])
        }
        let sourceRows = [row("one"), row("two"), row("existing", existing: true), row("ignored", ignored: true)]
        MyAuditURLProtocol.setHandler { request in
            if request.url?.path.hasSuffix("/rows") == true {
                let value = JSONValue.object(["batchId": .string("batch-one"), "version": .integer(1),
                    "viewRevision": .string("revision-one"), "items": .array(sourceRows), "nextCursor": .null])
                return (try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                            httpVersion: nil, headerFields: ["Content-Type": "application/json"])), try JSONEncoder().encode(value))
            }
            return try Self.batchResponse(request, file: file)
        }
        let store = NativeBatchImportStore(api: api, conversationID: "conversation-one", batchID: nil)
        await store.attach([file])
        XCTAssertEqual(store.rows.count, 4)
        var staleFirst = try XCTUnwrap(sourceRows[0].objectValue)
        staleFirst["conflictGroup"] = .string("outdated-group")
        store.toggle(.object(staleFirst), on: true)
        store.toggle(sourceRows[1], on: true)
        var staleExisting = try XCTUnwrap(sourceRows[2].objectValue)
        staleExisting["existing"] = .bool(false)
        store.toggle(.object(staleExisting), on: true)
        store.toggle(sourceRows[2], on: true)
        store.toggle(sourceRows[3], on: true)
        XCTAssertEqual(store.selected, Set(["two"]))
        XCTAssertEqual(store.conflicts["one-group"], "two")
        store.toggle(sourceRows[1], on: false)
        XCTAssertTrue(store.selected.isEmpty)
        XCTAssertTrue(store.conflicts.isEmpty)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testUncertainConfirmCanOnlyRetryItsFrozenSelection() async throws {
        let api = try client(); defer { api.invalidate() }
        let file = NativeBillFile(name: "alipay.csv", bytes: Data("original".utf8))
        let confirms = MyAuditCounter()
        MyAuditURLProtocol.setHandler { request in
            if request.url?.path.hasSuffix("/confirm") == true {
                confirms.increment()
                if confirms.value == 1 { throw URLError(.networkConnectionLost) }
                return try Self.json(request, ["batch": ["batchId": "batch-one", "conversationId": "conversation-one",
                    "version": 1, "status": "confirmed", "viewRevision": "revision-one",
                    "files": [["fileIndex": 0, "fileName": file.name, "sha256": file.id]],
                    "analysis": ["state": "idle", "analysisRevision": 0], "result": ["inserted": 1]]])
            }
            return try Self.batchResponse(request, file: file)
        }
        let store = NativeBatchImportStore(api: api, conversationID: "conversation-one", batchID: nil)
        await store.attach([file])
        let row = try XCTUnwrap(store.rows.first)
        store.toggle(row, on: true)
        await store.prepareReview()
        await store.confirm()
        XCTAssertTrue(store.uncertain)
        XCTAssertTrue(store.canConfirm)
        XCTAssertFalse(store.editable)
        store.toggle(row, on: false)
        store.setNote("row-one", note: "not part of the frozen review")
        XCTAssertEqual(store.selected, Set(["row-one"]))
        XCTAssertTrue(store.notes.isEmpty)
        await store.confirm()
        XCTAssertEqual(store.result?["inserted"].intValue, 1)
        XCTAssertFalse(store.canConfirm)
        XCTAssertEqual(confirms.value, 2)
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testBatchRequestTimeoutAndInvalidReceiptPreserveReviewUntilConfirmed() async throws {
        let api = try client(); defer { api.invalidate() }
        let file = NativeBillFile(name: "alipay.csv", bytes: Data("original".utf8))
        let confirms = MyAuditCounter()
        MyAuditURLProtocol.setHandler { request in
            guard request.url?.path.hasSuffix("/confirm") == true else { return try Self.batchResponse(request, file: file) }
            confirms.increment()
            if confirms.value == 1 {
                return (try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 408,
                    httpVersion: nil, headerFields: nil)), Data())
            }
            var receipt: [String: Any] = ["batchId": "batch-one", "conversationId": "conversation-one",
                "version": 1, "status": "confirmed", "viewRevision": "revision-one",
                "files": [["fileIndex": 0, "fileName": file.name, "sha256": file.id]],
                "analysis": ["state": "idle", "analysisRevision": 0]]
            if confirms.value == 3 { receipt["result"] = ["inserted": -1] }
            if confirms.value == 4 { receipt["result"] = ["inserted": 2] }
            if confirms.value == 5 { receipt["result"] = ["inserted": 1] }
            return try Self.json(request, ["batch": receipt])
        }
        let store = NativeBatchImportStore(api: api, conversationID: "conversation-one", batchID: nil)
        await store.attach([file])
        store.toggle(try XCTUnwrap(store.rows.first), on: true)
        await store.prepareReview()
        let preview = try XCTUnwrap(store.review)
        for _ in 0..<4 {
            await store.confirm()
            XCTAssertTrue(store.uncertain)
            XCTAssertTrue(store.canConfirm)
            XCTAssertEqual(store.review, preview)
            XCTAssertFalse(store.terminal)
            XCTAssertEqual(api.ledgerRevision, 0)
        }
        await store.confirm()
        XCTAssertTrue(store.terminal)
        XCTAssertNil(store.review)
        XCTAssertEqual(store.result?["inserted"].intValue, 1)
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testReopeningUnchangedBatchKeepsLaterPageSelectionsVisible() async throws {
        let api = try client()
        defer { NativeWorkspaceSessions.clear(apiIdentity: api.identity); api.invalidate() }
        let file = NativeBillFile(name: "alipay.csv", bytes: Data("original".utf8))
        MyAuditURLProtocol.setHandler { request in
            guard let url = request.url, url.path.hasSuffix("/rows") else {
                return try Self.batchResponse(request, file: file)
            }
            let secondPage = url.query?.contains("cursor=row-one") == true
            let row: [String: Any] = ["itemId": secondPage ? "row-two" : "row-one", "dateLabel": "2026-12-24",
                "note": "测试", "amountCents": 3_500, "type": 0, "existing": false, "ignored": false]
            var page: [String: Any] = ["batchId": "batch-one", "version": 1, "viewRevision": "revision-one", "items": [row]]
            if !secondPage { page["nextCursor"] = "row-one" }
            return try Self.json(request, page)
        }
        let store = NativeWorkspaceSessions.batch(api, conversationID: "conversation-one", batchID: nil)
        await store.attach([file])
        await store.next()
        let row = try XCTUnwrap(store.rows.last)
        store.toggle(row, on: true)
        store.setNote("row-two", note: "第二页")
        await store.prepareReview()
        let reopened = NativeWorkspaceSessions.batch(api, conversationID: "conversation-one", batchID: "batch-one")
        XCTAssertTrue(reopened === store)
        await reopened.refresh()
        XCTAssertEqual(reopened.rows.compactMap { $0["itemId"].stringValue }, ["row-one", "row-two"])
        XCTAssertFalse(reopened.hasMore)
        XCTAssertEqual(reopened.selected, ["row-two"])
        XCTAssertEqual(reopened.notes["row-two"], "第二页")
        XCTAssertTrue(reopened.canConfirm)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testReopeningAnOldBatchNeverShowsItsReplacement() async throws {
        let api = try client()
        defer { NativeWorkspaceSessions.clear(apiIdentity: api.identity); api.invalidate() }
        let file = NativeBillFile(name: "alipay.csv", bytes: Data("original".utf8))
        MyAuditURLProtocol.setHandler { request in
            if request.url?.path.hasSuffix("/old") == true {
                return try Self.json(request, ["batch": ["batchId": "old", "conversationId": "conversation-one",
                    "version": 1, "status": "expired", "viewRevision": "previous", "files": []]])
            }
            return try Self.batchResponse(request, file: file)
        }
        let store = NativeWorkspaceSessions.batch(api, conversationID: "conversation-one", batchID: "old")
        await store.refresh()
        store.startNew()
        await store.attach([file])
        store.toggle(try XCTUnwrap(store.rows.first), on: true)
        let old = NativeWorkspaceSessions.batch(api, conversationID: "conversation-one", batchID: "old")
        XCTAssertFalse(old === store)
        XCTAssertEqual(old.batchID, "old")
        XCTAssertTrue(old.selected.isEmpty)
        let current = NativeWorkspaceSessions.batch(api, conversationID: "conversation-one", batchID: "batch-one")
        XCTAssertTrue(current === store)
        XCTAssertEqual(current.selected, ["row-one"])
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testChangedBatchCannotReuseSelectionsAfterAnIncompleteRefresh() async throws {
        let api = try client(); defer { api.invalidate() }
        let file = NativeBillFile(name: "alipay.csv", bytes: Data("original".utf8))
        MyAuditURLProtocol.setHandler { try Self.batchResponse($0, file: file) }
        let store = NativeBatchImportStore(api: api, conversationID: "conversation-one", batchID: nil)
        await store.attach([file])
        let row = try XCTUnwrap(store.rows.first)
        store.toggle(row, on: true)
        store.setNote("row-one", note: "edited")
        store.setAssignment("row-one", value: "food")
        await store.prepareReview()
        await store.refresh()
        XCTAssertEqual(store.selected, ["row-one"])
        XCTAssertEqual(store.notes["row-one"], "edited")
        XCTAssertTrue(store.canConfirm)

        MyAuditURLProtocol.setHandler { request in
            if request.url?.path.hasSuffix("/rows") == true { throw URLError(.networkConnectionLost) }
            return try Self.json(request, ["batch": ["batchId": "batch-one", "conversationId": "conversation-one",
                "version": 1, "status": "prepared", "viewRevision": "revision-two",
                "files": [["fileIndex": 0, "fileName": file.name, "sha256": file.id]],
                "analysis": ["state": "idle", "analysisRevision": 0]]])
        }
        await store.refresh()
        XCTAssertNotNil(store.error)
        XCTAssertFalse(store.canConfirm)
        XCTAssertNil(store.review)
        XCTAssertTrue(store.rows.isEmpty)
        XCTAssertTrue(store.notes.isEmpty)
        XCTAssertTrue(store.assignments.isEmpty)
        store.toggle(row, on: true)
        XCTAssertTrue(store.selected.isEmpty)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testCSVRequestTimeoutKeepsOriginalPreviewAndFile() async throws {
        let api = try client(); defer { api.invalidate() }
        let file = NativeBillFile(name: "source.csv", bytes: Data("id\none\n".utf8))
        let confirms = MyAuditCounter()
        MyAuditURLProtocol.setHandler { request in
            if request.url?.path.hasSuffix("/preview") == true {
                return try Self.json(request, ["preview": ["id": "preview-one", "kind": "transactions",
                    "columns": ["id"], "rows": [["one"]], "totalRows": 1, "rowsOmitted": false,
                    "result": ["inserted": 1, "skipped": 0]]])
            }
            XCTAssertTrue(request.url?.path.hasSuffix("/preview-one/confirm") == true)
            confirms.increment()
            if confirms.value == 1 {
                return (try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 408,
                    httpVersion: nil, headerFields: nil)), Data())
            }
            return try Self.json(request, ["result": ["inserted": 1, "skipped": 0]])
        }
        let store = NativeCSVImportStore(api: api)
        store.choose(file)
        await store.prepare()
        await store.confirm()
        XCTAssertTrue(store.uncertain)
        XCTAssertFalse(store.mayChoose)
        XCTAssertEqual(store.preview?["id"].stringValue, "preview-one")
        store.choose(NativeBillFile(name: "other.csv", bytes: Data([1])))
        XCTAssertEqual(store.file, file)
        await store.confirm()
        XCTAssertFalse(store.uncertain)
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testExpiredUncertainBatchCanStartAFreshEditableImport() async throws {
        let api = try client(); defer { api.invalidate() }
        let file = NativeBillFile(name: "alipay.csv", bytes: Data("original".utf8))
        let confirms = MyAuditCounter()
        MyAuditURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/confirm") {
                confirms.increment()
                throw URLError(.networkConnectionLost)
            }
            if path.hasSuffix("/batch-one"), confirms.value > 0 {
                return try Self.json(request, ["batch": ["batchId": "batch-one", "conversationId": "conversation-one",
                    "version": 1, "status": "expired", "viewRevision": "revision-one",
                    "files": [["fileIndex": 0, "fileName": file.name, "sha256": file.id]],
                    "analysis": ["state": "idle", "analysisRevision": 0]]])
            }
            return try Self.batchResponse(request, file: file)
        }
        let store = NativeBatchImportStore(api: api, conversationID: "conversation-one", batchID: nil)
        await store.attach([file])
        store.toggle(try XCTUnwrap(store.rows.first), on: true)
        await store.prepareReview()
        await store.confirm()
        XCTAssertTrue(store.uncertain)
        await store.refresh()
        XCTAssertTrue(store.terminal)
        XCTAssertFalse(store.canConfirm)
        store.startNew()
        XCTAssertNil(store.batchID)
        XCTAssertFalse(store.uncertain)
        XCTAssertTrue(store.editable)
        XCTAssertTrue(store.files.isEmpty)
        XCTAssertTrue(store.selected.isEmpty)
        XCTAssertNil(store.review)
        XCTAssertEqual(confirms.value, 1)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testUnresolvedFileMutationCannotConfirmAnOldReview() async throws {
        let api = try client(); defer { api.invalidate() }
        let file = NativeBillFile(name: "alipay.csv", bytes: Data("original".utf8))
        let confirms = MyAuditCounter()
        MyAuditURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/replace") { throw URLError(.networkConnectionLost) }
            if path.hasSuffix("/confirm") { confirms.increment(); XCTFail("An old review is not confirmable") }
            return try Self.batchResponse(request, file: file)
        }
        let store = NativeBatchImportStore(api: api, conversationID: "conversation-one", batchID: nil)
        await store.attach([file])
        store.toggle(try XCTUnwrap(store.rows.first), on: true)
        await store.prepareReview()
        XCTAssertTrue(store.canConfirm)
        await store.mutateFiles(index: 0, replacement: NativeBillFile(name: file.name, bytes: Data("replacement".utf8)))
        XCTAssertTrue(store.mutationPending)
        XCTAssertFalse(store.canConfirm)
        store.toggle(try XCTUnwrap(store.rows.first), on: false)
        store.setAssignment("row-one", value: "other-category")
        await store.confirm()
        XCTAssertEqual(store.selected, Set(["row-one"]))
        XCTAssertTrue(store.assignments.isEmpty)
        XCTAssertNil(store.result)
        XCTAssertEqual(confirms.value, 0)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    func testAsyncActionGateRejectsReentryAndIgnoresOldCompletion() throws {
        var gate = MyAsyncActionGate()
        let old = try XCTUnwrap(gate.begin())
        XCTAssertNil(gate.begin())
        XCTAssertFalse(gate.finish(UUID()))
        XCTAssertTrue(gate.pending)
        XCTAssertTrue(gate.finish(old))
        let current = try XCTUnwrap(gate.begin())
        XCTAssertFalse(gate.finish(old))
        XCTAssertTrue(gate.pending)
        XCTAssertTrue(gate.finish(current))
        XCTAssertFalse(gate.pending)
    }

    @MainActor func testLeavingInvitationsDoesNotUnlockAnInFlightCreate() async throws {
        let api = try client(); defer { api.invalidate() }
        let user = AuthenticatedUser(id: "owner", username: "owner", role: "admin",
                                     capabilities: ["manageInvitations"], expiresAt: 4_102_444_800_000)
        let store = InvitationStore(api: api, user: user)
        let started = expectation(description: "Only one invitation creation starts")
        started.assertForOverFulfill = true
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        MyAuditURLProtocol.setHandler { request in
            started.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
            return try Self.json(request, ["invitation": ["id": "invite-one", "createdAt": 1,
                "expiresAt": 4_102_444_800_000, "status": "active"], "code": "one-time-code"])
        }
        let pending = Task { await store.create() }
        await fulfillment(of: [started], timeout: 3)
        XCTAssertTrue(store.busy)
        store.leave()
        store.activate()
        XCTAssertTrue(store.busy)
        await store.create()
        release.signal()
        await pending.value
        XCTAssertFalse(store.busy)
        XCTAssertNil(store.created)
        XCTAssertTrue(store.invitations.isEmpty)
    }

    func testModelSearchTrimsWhitespaceAndPreservesProviderIdentifiers() {
        var picker = ProviderModelPickerState()
        let models = [ProviderModel(id: "Vendor/Chat-Alpha"), ProviderModel(id: "vendor/chat-beta")]
        picker.search = "  CHAT-a  \n"
        XCTAssertEqual(picker.filteredModels(models).map(\.id), ["Vendor/Chat-Alpha"])
        picker.search = "  "
        XCTAssertEqual(picker.filteredModels(models).map(\.id), models.map(\.id))
        picker.search = "missing"
        XCTAssertTrue(picker.filteredModels(models).isEmpty)
    }

    @MainActor func testModelSelectionRequiresCurrentModelsAndAnIdleStore() async throws {
        let api = try client(); defer { api.invalidate() }
        let started = expectation(description: "Connection test starts")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        MyAuditURLProtocol.setHandler { request in
            if request.url?.path.hasSuffix("/ai/test") == true {
                started.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
                return try Self.json(request, ["ok": true])
            }
            if request.url?.path.hasSuffix("/ai/models") == true {
                return try Self.json(request, ["items": [["id": "model-a"], ["id": "model-b"]]])
            }
            return try Self.json(request, Self.providerConfiguration)
        }
        let store = ProviderSettingsStore(api: api)
        await store.load()
        await store.fetchModels()
        XCTAssertTrue(store.showModels)
        XCTAssertFalse(store.chooseModel("not-in-the-current-response"))
        XCTAssertEqual(store.draft.model, "model-a")
        XCTAssertTrue(store.showModels)
        let pending = Task { await store.test() }
        await fulfillment(of: [started], timeout: 3)
        XCTAssertFalse(store.chooseModel("model-b"))
        XCTAssertEqual(store.draft.model, "model-a")
        XCTAssertTrue(store.showModels)
        release.signal()
        await pending.value
        XCTAssertTrue(store.chooseModel("model-b"))
        XCTAssertEqual(store.draft.model, "model-b")
        XCTAssertFalse(store.showModels)
        XCTAssertTrue(store.dirty)
        XCTAssertFalse(store.testPassed)
    }

    func testTrendRangeUsesTheReturnedMonthsInsteadOfTheRawWireLabel() {
        let december = point("2026-12", income: 1, expense: 2)
        let january = point("2027-01", income: 3, expense: 4)
        let range = LedgerTrendRange(from: 1, to: 2, months: 2, endMonth: january.month, label: "2026-12 – 2027-01")
        XCTAssertEqual(LedgerTrend(items: [december, january], range: range).displayRange, "2026年12月 至 2027年1月")
        XCTAssertEqual(LedgerTrend(items: [january], range: nil).displayRange, "2027年1月")
        XCTAssertNil(LedgerTrend(items: [], range: nil).displayRange)
    }

    func testChartAndMonthRowsResolveTheSameSelectionWithoutChangingAmounts() throws {
        let points = [point("2026-11", income: 12_345, expense: 8_765),
                      point("2026-12", income: 22_222, expense: 9_999)]
        var selection = LedgerStatisticsSelection()
        XCTAssertEqual(selection.highlighted(in: points)?.month, "2026-12")
        selection.select("2026-11", in: points)
        XCTAssertEqual(selection.highlighted(in: points)?.incomeCents, 12_345)
        selection.select(nil, in: points) // Ending a chart gesture must keep its selected month.
        XCTAssertEqual(selection.highlighted(in: points)?.month, "2026-11")
        selection.select("2026-12", in: points)
        XCTAssertEqual(selection.highlighted(in: points)?.netExpenseCents, 9_999)
        selection.select("unknown", in: points)
        XCTAssertEqual(selection.highlighted(in: points)?.month, "2026-12")
        XCTAssertEqual(selection.highlighted(in: [points[0]])?.month, "2026-11")
        XCTAssertNil(selection.highlighted(in: []))
    }

    func testCategoryDrilldownUsesTheDisplayedServerWindowAndExpenseType() throws {
        let window = LedgerStatsWindow(kind: "last30", from: 1_700_000_000_001, to: 1_702_592_000_001,
                                       timeZone: "Asia/Shanghai", label: "近 30 天")
        let share = LedgerCategoryShare(items: [], totalCents: 777, expenseCents: 987,
                                       expenseCount: 3, refundIncomeCents: 210, from: window.from, to: window.to)
        let data = LedgerStatisticsData(window: window, share: share)
        let query = data.billQuery(categoryID: "category/one")
        XCTAssertEqual(query.categoryId, "category/one")
        XCTAssertEqual(query.type, 0)
        XCTAssertEqual(query.from, window.from)
        XCTAssertEqual(query.to, window.to)
        XCTAssertEqual(data.share.expenseCents, 987) // Do not replace gross server expense with total/net.
        XCTAssertTrue(data.isCurrent(kind: "last30"))
        XCTAssertFalse(data.isCurrent(kind: "month"))
        let components = try XCTUnwrap(URLComponents(string: "https://example.com" + query.path()))
        let parameters = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(parameters["categoryId"], "category/one")
        XCTAssertEqual(parameters["type"], "0")
        XCTAssertEqual(parameters["to"], String(window.to))
    }

    @MainActor func testNativeReopenedBatchAt375PointsReadsStatusBeforeRows() async throws {
        let api = try client()
        defer { NativeWorkspaceSessions.clear(apiIdentity: api.identity); api.invalidate() }
        let file = NativeBillFile(name: "支付宝账单.csv", bytes: Data("original".utf8))
        let ready = expectation(description: "Reopened batch loaded the current revision")
        let lock = NSLock()
        var reads: [String] = []
        MyAuditURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            let resource = try XCTUnwrap(request.url?.lastPathComponent)
            lock.withLock { reads.append(resource) }
            if resource == "categories" { ready.fulfill() }
            return try Self.batchResponse(request, file: file, analysis: "running")
        }
        try await captureJizhangPreview("batch-reopen-375-large-dark", ready: ready, appearance: .dark, captureBottom: true) {
            NativeBatchImportView(api: api, conversationID: "conversation-one", batchID: "batch-one")
                .environment(\.dynamicTypeSize, .xxxLarge)
        }
        let store = NativeWorkspaceSessions.batch(api, conversationID: "conversation-one", batchID: "batch-one")
        XCTAssertEqual(Array(lock.withLock { reads }.prefix(3)), ["batch-one", "rows", "categories"])
        XCTAssertTrue(store.analysisRunning)
        XCTAssertFalse(store.editable)
        XCTAssertEqual(store.rows.count, 1)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testThumbnailCacheReturnsImagesPerSessionAndRevisionWithoutAListObserver() async throws {
        let api = try client(); defer { api.invalidate() }
        let otherAPI = try client(); defer { otherAPI.invalidate() }
        let calls = MyAuditCounter()
        let bytes = try photoBytes(.blue)
        MyAuditURLProtocol.setHandler { request in
            calls.increment()
            return (try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                        httpVersion: nil, headerFields: ["Content-Type": "image/png"])), bytes)
        }
        let cache = ItemThumbnailCache()
        let item = photoItem(updatedAt: 1)
        let first = await cache.loadImage(item: item, api: api)
        XCTAssertNotNil(first)
        let cached = await cache.loadImage(item: item, api: api)
        XCTAssertTrue(first === cached)
        XCTAssertEqual(calls.value, 1)
        _ = await cache.loadImage(item: photoItem(updatedAt: 2), api: api)
        _ = await cache.loadImage(item: item, api: otherAPI)
        XCTAssertEqual(calls.value, 3)
        cache.clear()
        _ = await cache.loadImage(item: item, api: api)
        XCTAssertEqual(calls.value, 4)
    }

    @MainActor func testClearingThumbnailsRejectsAnInFlightOldSessionImage() async throws {
        let api = try client(); defer { api.invalidate() }
        let started = expectation(description: "Thumbnail read starts")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let bytes = try photoBytes(.blue)
        MyAuditURLProtocol.setHandler { request in
            started.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
            return (try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                        httpVersion: nil, headerFields: ["Content-Type": "image/png"])), bytes)
        }
        let cache = ItemThumbnailCache()
        let item = photoItem(updatedAt: 1)
        let pending = Task { await cache.loadImage(item: item, api: api) }
        await fulfillment(of: [started], timeout: 3)
        cache.clear()
        release.signal()
        let image = await pending.value
        XCTAssertNil(image)
        XCTAssertNil(cache.image(for: item, apiIdentity: api.identity))
    }

    @MainActor private func client() throws -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MyAuditURLProtocol.self]
        return try APIClient(baseURL: XCTUnwrap(URL(string: "https://example.com")),
                             credentialStore: CoreMemoryCredentialStore(), restoreSession: false, configuration: configuration)
    }

    private func photoBytes(_ color: UIColor) throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            color.setFill(); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        return try XCTUnwrap(image.pngData())
    }

    private func photoItem(updatedAt: Int64) -> LedgerItem {
        LedgerItem(id: "item-one", name: "相机", category: "数码", brand: "", model: "", note: "",
                   purchasePriceCents: 12_345, purchaseDate: 1, status: .active, closedDate: nil,
                   salePriceCents: nil, purchaseTransactionId: nil, saleTransactionId: nil,
                   photoUrl: "/items/item-one/photo", heldDays: 30, netCostCents: 12_345, dailyCostCents: 411,
                   createdAt: 1, updatedAt: updatedAt)
    }

    private func point(_ month: String, income: Int64, expense: Int64) -> LedgerTrendPoint {
        LedgerTrendPoint(month: month, monthStart: 1, incomeCents: income, netExpenseCents: expense,
                         salaryIncomeCents: nil, refundIncomeCents: nil)
    }

    private static func batchResponse(_ request: URLRequest, file: NativeBillFile,
                                      analysis: String = "idle", version: Int = 1) throws -> (HTTPURLResponse, Data) {
        let path = request.url?.path ?? ""
        let revision = version == 1 ? "revision-one" : "revision-two"
        if path.hasSuffix("/rows") {
            return try json(request, ["batchId": "batch-one", "version": version, "viewRevision": revision,
                "items": [["itemId": "row-one", "dateLabel": "2026-12-24", "note": "source note",
                            "amountCents": 3_500, "type": 0, "existing": false, "ignored": false]],
                "nextCursor": NSNull()])
        }
        if path.hasSuffix("/categories") {
            return try json(request, ["batchId": "batch-one", "version": version, "viewRevision": revision,
                                      "categories": [], "items": []])
        }
        if path.hasSuffix("/review") {
            return try json(request, ["reviewToken": "review-one", "version": version, "viewRevision": revision,
                                      "summary": ["selected": 1, "expenseCents": 3_500]])
        }
        return try json(request, ["batch": ["batchId": "batch-one", "conversationId": "conversation-one",
            "version": version, "status": "prepared", "viewRevision": revision,
            "files": [["fileIndex": 0, "fileName": file.name, "sha256": file.id, "parseStatus": "ok"]],
            "analysis": ["state": analysis, "analysisRevision": 0]]])
    }

    private static var providerConfiguration: [String: Any] {
        ["configured": true, "enabled": true, "encryptionKeyConfigured": true, "hasSecret": true,
         "mode": "chat-completions", "name": "Provider", "url": "https://example.com/v1/chat/completions",
         "method": "POST", "model": "model-a", "timeoutMs": 20_000, "headers": [:],
         "auth": ["kind": "bearer"], "bodyTemplate": NSNull(), "responsePath": "choices[0].message.content", "updatedAt": 1]
    }

    private static func json(_ request: URLRequest, _ object: [String: Any]) throws -> (HTTPURLResponse, Data) {
        (try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                     httpVersion: nil, headerFields: ["Content-Type": "application/json"])),
         try JSONSerialization.data(withJSONObject: object))
    }
}

private final class MyAuditCounter {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

private final class MyAuditURLProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> (HTTPURLResponse, Data)
    private static let lock = NSLock()
    private static var handler: Handler?
    static func setHandler(_ value: Handler?) { lock.lock(); handler = value; lock.unlock() }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "example.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let handler = Self.handler; Self.lock.unlock()
        do {
            guard let handler else { throw URLError(.badServerResponse) }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
