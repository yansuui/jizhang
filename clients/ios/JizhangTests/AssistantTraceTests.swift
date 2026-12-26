import XCTest
@testable import Jizhang

/// The trace is diagnostic metadata. These tests pin the parts a user reads: duration,
/// status wording, failure emphasis and the "no reasoning, no ledger content" contract.
final class AssistantTraceTests: XCTestCase {

    private func entry(kind: String = "tool", status: String = "ok", toolName: String? = "spending.preview",
                       argumentSummary: String? = "startDate=2026-11-01", startedAt: Int64 = 1_000,
                       finishedAt: Int64? = 2_500) -> AssistantTraceEntry {
        AssistantTraceEntry(id: UUID().uuidString, step: 0, kind: kind, toolName: toolName,
                            argumentSummary: argumentSummary, status: status,
                            startedAt: startedAt, finishedAt: finishedAt)
    }

    func testToolStepTitleUsesToolName() {
        XCTAssertEqual(entry(toolName: "transactions.query").title, "transactions.query")
        XCTAssertEqual(entry(toolName: nil).title, "工具调用")
        XCTAssertEqual(entry(kind: "result", toolName: nil).title, "生成回复")
        XCTAssertEqual(entry(kind: "error", toolName: nil).title, "生成失败")
    }

    func testDurationIsSecondsFromMilliseconds() {
        XCTAssertEqual(entry(startedAt: 1_000, finishedAt: 2_500).duration ?? -1, 1.5, accuracy: 0.0001)
    }

    func testRunningStepHasNoDurationAndSaysSo() {
        let running = entry(status: "running", finishedAt: nil)
        XCTAssertNil(running.duration)
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(running.statusLabel, "进行中")
    }

    func testFailedStepIsMarkedForExpansion() {
        let failed = entry(status: "failed")
        XCTAssertTrue(failed.isFailed)
        XCTAssertFalse(failed.isRunning)
        XCTAssertEqual(failed.statusLabel, "失败")
    }

    func testCompletedStepShowsItsDuration() {
        XCTAssertEqual(entry(status: "ok", startedAt: 0, finishedAt: 840).statusLabel, "0.8s")
    }

    func testNegativeDurationIsRejected() {
        XCTAssertNil(entry(startedAt: 5_000, finishedAt: 1_000).duration)
    }

    func testDetailCarriesOnlyTheArgumentSummary() {
        XCTAssertEqual(entry(argumentSummary: "runId=r1").detail, "runId=r1")
        XCTAssertNil(entry(argumentSummary: nil).detail)
        XCTAssertNil(entry(argumentSummary: "").detail)
    }

    func testDecodesTheServerTracePayload() throws {
        let json = """
        {"items":[{"id":"a","step":0,"kind":"tool","toolName":"spending.preview",
        "argumentSummary":"runId=r1","status":"ok","startedAt":10,"finishedAt":20},
        {"id":"b","step":8,"kind":"error","toolName":null,"argumentSummary":"ASSISTANT_STREAM_BOUNDS",
        "status":"failed","startedAt":30,"finishedAt":31}]}
        """
        let decoded = try JSONDecoder().decode(AssistantTraceItems.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.items.count, 2)
        XCTAssertEqual(decoded.items[0].toolName, "spending.preview")
        XCTAssertEqual(decoded.items[1].kind, "error")
        XCTAssertNil(decoded.items[1].toolName)
        XCTAssertTrue(decoded.items[1].isFailed)
    }

    func testDecodesWithoutOptionalFields() throws {
        let json = """
        {"items":[{"id":"a","step":0,"kind":"result","status":"ok","startedAt":10}]}
        """
        let decoded = try JSONDecoder().decode(AssistantTraceItems.self, from: Data(json.utf8))
        let only = try XCTUnwrap(decoded.items.first)
        XCTAssertNil(only.toolName)
        XCTAssertNil(only.argumentSummary)
        XCTAssertNil(only.finishedAt)
    }

    func testFailureRefreshDoesNotReopenManuallyCollapsedSteps() {
        var disclosure = AssistantTraceDisclosureState(autoExpand: true)
        disclosure.receive(hasEntries: false, hasFailure: false)
        disclosure.receive(hasEntries: true, hasFailure: true)
        XCTAssertTrue(disclosure.isExpanded)
        disclosure.toggle(hasEntries: true)
        disclosure.receive(hasEntries: true, hasFailure: true)
        XCTAssertFalse(disclosure.isExpanded)
    }

    @MainActor func testWaitingProcessingAndTerminalUseOneStepIdentity() async {
        let running = AssistantTraceEntry(id: "p", step: 0, kind: "thinking", toolName: nil,
            argumentSummary: nil, status: "running", startedAt: 100, finishedAt: nil)
        let done = AssistantTraceEntry(id: "p", step: 0, kind: "thinking", toolName: nil,
            argumentSummary: nil, status: "ok", startedAt: 100, finishedAt: 1200)
        let result = entry(kind: "result", toolName: nil)
        var reads = 0
        weak var observed: AssistantTraceStore?
        let store = AssistantTraceStore {
            reads += 1
            switch reads {
            case 1: return AssistantTraceItems(items: [], generationStatus: .running)
            case 2:
                XCTAssertTrue(observed?.loaded == true)
                return AssistantTraceItems(items: [running], generationStatus: .running)
            case 3:
                XCTAssertEqual(observed?.entries, [running])
                return AssistantTraceItems(items: [done], generationStatus: .running)
            default:
                XCTAssertEqual(observed?.entries, [done])
                return AssistantTraceItems(items: [done, result], generationStatus: .completed)
            }
        }
        observed = store
        await store.observe(active: true, interval: .zero, maximumReads: 8)
        XCTAssertEqual(reads, 4)
        XCTAssertEqual(store.terminal, .completed)
        XCTAssertNil(store.pause)
        XCTAssertEqual(store.entries.first?.statusLabel, "1.1s")
        XCTAssertEqual(running.displayTitle, "AI 处理请求")
    }

    @MainActor func testFailedReadsPausePreserveRowsAndCanResume() async {
        let first = entry(status: "running", finishedAt: nil)
        let last = entry(kind: "result")
        var reads = 0
        let store = AssistantTraceStore {
            reads += 1
            if reads == 1 { return AssistantTraceItems(items: [first]) }
            if reads <= 4 { throw URLError(.timedOut) }
            return AssistantTraceItems(items: [last], generationStatus: .completed)
        }
        await store.observe(active: true, interval: .zero)
        XCTAssertEqual(reads, 4)
        XCTAssertEqual(store.pause, .unavailable)
        XCTAssertEqual(store.entries, [first])
        XCTAssertFalse(store.loading)
        await store.observe(active: true, interval: .zero)
        XCTAssertNil(store.pause)
        XCTAssertEqual(store.entries, [last])
        XCTAssertEqual(reads, 5)
    }

    @MainActor func testFinalReadRetriesOnlyWhileRunningAndNeverInventsSuccess() async {
        let stale = entry(status: "running", finishedAt: nil)
        let failed = entry(status: "failed")
        var reads = 0
        let store = AssistantTraceStore {
            reads += 1
            return AssistantTraceItems(items: [reads == 1 ? stale : failed])
        }
        await store.observe(active: false, finalInterval: .zero)
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(store.entries, [failed])
        XCTAssertNil(store.pause)
        reads = 0
        let stuck = AssistantTraceStore {
            reads += 1
            return AssistantTraceItems(items: [stale], generationStatus: .interrupted)
        }
        await stuck.observe(active: true, interval: .zero, finalInterval: .zero)
        XCTAssertEqual(reads, 3)
        XCTAssertEqual(stuck.pause, .incomplete)
        XCTAssertEqual(stale.statusLabel(updating: false), "状态未确认")
    }

    @MainActor func testEmptyAndUnavailableAreDistinctAndReadsAreBounded() async {
        let unavailable = AssistantTraceStore { throw URLError(.cannotConnectToHost) }
        await unavailable.observe(active: true, interval: .zero)
        XCTAssertFalse(unavailable.loaded)
        XCTAssertEqual(unavailable.pause, .unavailable)
        let empty = AssistantTraceStore { AssistantTraceItems(items: []) }
        await empty.observe(active: false)
        XCTAssertTrue(empty.loaded)
        XCTAssertNil(empty.pause)
        await empty.observe(active: true, interval: .zero, maximumReads: 2)
        XCTAssertEqual(empty.pause, .limit)
    }

    @MainActor func testLateActiveReadCannotOverwriteTerminalRefresh() async {
        var pending: CheckedContinuation<AssistantTraceItems, Never>?
        var first = true
        let terminal = entry(status: "failed")
        let store = AssistantTraceStore {
            if first {
                first = false
                return await withCheckedContinuation { pending = $0 }
            }
            return AssistantTraceItems(items: [terminal], generationStatus: .cancelled)
        }
        let poll = Task { await store.observe(active: true, interval: .zero, maximumReads: 2) }
        while pending == nil { await Task.yield() }
        await store.observe(active: false)
        pending?.resume(returning: AssistantTraceItems(items: [], generationStatus: .running))
        await poll.value
        XCTAssertEqual(store.terminal, .cancelled)
        XCTAssertEqual(store.entries, [terminal])
        XCTAssertNil(store.pause)
        XCTAssertFalse(store.loading)
    }
}
