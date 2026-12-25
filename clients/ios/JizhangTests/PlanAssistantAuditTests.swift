import XCTest
@testable import Jizhang

final class PlanAssistantAuditTests: XCTestCase {
    override func tearDown() {
        CoreMockURLProtocol.setHandler(nil)
        PlanAssistantHeldURLProtocol.setHandler(nil)
        super.tearDown()
    }

    func testMissingLazyBottomNeverCountsAsBottom() {
        var follow = AssistantScrollFollowState()
        follow.observe(bottom: 390, viewportHeight: 400, contentOffset: 100)
        XCTAssertTrue(follow.contentChanged())
        follow.observe(bottom: nil, viewportHeight: 400, contentOffset: 20)
        XCTAssertFalse(follow.positionAvailable)
        XCTAssertFalse(follow.nearBottom)
        XCTAssertFalse(follow.contentChanged())
        XCTAssertTrue(follow.hasNewContent)
    }

    func testFingerLiftDoesNotEndHistoricalScrollOrInertia() {
        var follow = AssistantScrollFollowState()
        follow.observe(bottom: 400, viewportHeight: 400, contentOffset: 500)
        follow.setScrollActive(true)
        follow.observe(bottom: 435, viewportHeight: 400, contentOffset: 465)
        follow.setScrollActive(false)
        XCTAssertFalse(follow.contentChanged(), "The finger lifted, but deceleration may still be running")
        follow.observe(bottom: 800, viewportHeight: 400, contentOffset: 100)
        follow.settleUserScroll(ifUnchangedSince: follow.motionRevision)
        XCTAssertFalse(follow.following)
        XCTAssertTrue(follow.hasNewContent)
    }

    func testCancelledDragRearmsFollowingOnlyAfterVisibleBottomSettles() throws {
        var follow = AssistantScrollFollowState()
        follow.observe(bottom: 400, viewportHeight: 400, contentOffset: 100)
        follow.setScrollActive(true)
        XCTAssertNil(follow.settleRevision)
        XCTAssertFalse(follow.contentChanged())

        // GestureState resets without onEnded, and there may be no more geometry updates.
        follow.setScrollActive(false)
        let revision = try XCTUnwrap(follow.settleRevision)
        XCTAssertFalse(follow.canPerformScroll)
        follow.settleUserScroll(ifUnchangedSince: revision)
        XCTAssertTrue(follow.contentChanged())
        XCTAssertFalse(follow.hasNewContent)
        XCTAssertNil(follow.settleRevision)
    }

    func testCancelledDragCannotSettleAfterMotionOrAnotherGesture() throws {
        var follow = AssistantScrollFollowState()
        follow.observe(bottom: 400, viewportHeight: 400, contentOffset: 100)
        follow.setScrollActive(true)
        follow.setScrollActive(false)
        let beforeInertia = try XCTUnwrap(follow.settleRevision)
        follow.observe(bottom: 401, viewportHeight: 400, contentOffset: 99)
        follow.settleUserScroll(ifUnchangedSince: beforeInertia)
        XCTAssertFalse(follow.canPerformScroll)

        let beforeNextDrag = try XCTUnwrap(follow.settleRevision)
        follow.setScrollActive(true)
        follow.setScrollActive(false)
        follow.settleUserScroll(ifUnchangedSince: beforeNextDrag)
        XCTAssertFalse(follow.canPerformScroll)
        follow.observe(bottom: nil, viewportHeight: 400, contentOffset: 20)
        follow.settleUserScroll(ifUnchangedSince: follow.motionRevision)
        XCTAssertFalse(follow.userScrollInProgress)
        XCTAssertFalse(follow.contentChanged())
        XCTAssertTrue(follow.hasNewContent)
    }

    func testReturningToBottomOnlyRearmsAfterASettledVisiblePosition() {
        var follow = AssistantScrollFollowState()
        follow.setScrollActive(true)
        follow.observe(bottom: 900, viewportHeight: 400, contentOffset: 10)
        follow.setScrollActive(false)
        follow.settleUserScroll(ifUnchangedSince: follow.motionRevision)
        XCTAssertFalse(follow.contentChanged())
        follow.setScrollActive(true)
        follow.observe(bottom: 405, viewportHeight: 400, contentOffset: 505)
        follow.setScrollActive(false)
        XCTAssertFalse(follow.contentChanged())
        follow.settleUserScroll(ifUnchangedSince: follow.motionRevision)
        XCTAssertTrue(follow.following)
        XCTAssertFalse(follow.hasNewContent)
        XCTAssertTrue(follow.contentChanged())
    }

    func testStreamingGrowthIsNotMistakenForAScrollAway() {
        var follow = AssistantScrollFollowState()
        follow.observe(bottom: 400, viewportHeight: 400, contentOffset: 200)
        XCTAssertTrue(follow.contentChanged())
        follow.observe(bottom: 520, viewportHeight: 400, contentOffset: 200)
        XCTAssertTrue(follow.following, "Content grew; the reader did not scroll")
        XCTAssertTrue(follow.canPerformScroll)
        follow.observe(bottom: 540, viewportHeight: 400, contentOffset: 180)
        XCTAssertFalse(follow.following, "Accessibility/keyboard scrolling must also detach without a drag gesture")
        XCTAssertFalse(follow.canPerformScroll)
    }

    func testExplicitReturnAllowsScrollWithAnUnmountedTailButIsCancelledByUserScroll() {
        var follow = AssistantScrollFollowState()
        follow.observe(bottom: nil, viewportHeight: 400, contentOffset: 0)
        follow.returnToBottom()
        XCTAssertTrue(follow.canPerformScroll)
        follow.setScrollActive(true)
        XCTAssertFalse(follow.canPerformScroll)
        follow.setScrollActive(false)
        follow.settleUserScroll(ifUnchangedSince: follow.motionRevision)
        XCTAssertFalse(follow.following)
    }

    func testAccessibilityScrollCancelsAQueuedExplicitReturnWithoutADrag() {
        var follow = AssistantScrollFollowState()
        follow.observe(bottom: 900, viewportHeight: 400, contentOffset: 200)
        follow.returnToBottom()
        follow.observe(bottom: nil, viewportHeight: 400, contentOffset: 199.5)
        XCTAssertFalse(follow.canPerformScroll)
        XCTAssertTrue(follow.userScrollInProgress)
        follow.settleUserScroll(ifUnchangedSince: follow.motionRevision)
        XCTAssertFalse(follow.following)
    }

    func testSubpixelInertiaStillChangesTheQuiescenceRevision() {
        var follow = AssistantScrollFollowState()
        follow.observe(bottom: 400, viewportHeight: 400, contentOffset: 100)
        follow.setScrollActive(true); follow.setScrollActive(false)
        let revision = follow.motionRevision
        follow.observe(bottom: 400.3, viewportHeight: 400, contentOffset: 99.7)
        XCTAssertGreaterThan(follow.motionRevision, revision)
        XCTAssertFalse(follow.canPerformScroll)
    }

    func testInitialBottomPositionIsRequestedOnlyOnceAndNeverAfterHistoricalNavigation() {
        var follow = AssistantScrollFollowState()
        XCTAssertTrue(follow.positionInitialHistory())
        XCTAssertFalse(follow.positionInitialHistory())
        var historical = AssistantScrollFollowState()
        historical.setScrollActive(true)
        historical.setScrollActive(false)
        historical.settleUserScroll(ifUnchangedSince: historical.motionRevision)
        XCTAssertFalse(historical.positionInitialHistory())
    }

    func testComposerUsesUTF16LimitAndNeverSendsWhileLocked() {
        XCTAssertTrue(AssistantComposerPolicy.canSend("午餐", locked: false))
        XCTAssertFalse(AssistantComposerPolicy.canSend("  \n ", locked: false))
        XCTAssertFalse(AssistantComposerPolicy.canSend("午餐", locked: true))
        XCTAssertTrue(AssistantComposerPolicy.canSend(String(repeating: "🍜", count: 1_000), locked: false))
        XCTAssertFalse(AssistantComposerPolicy.canSend(String(repeating: "🍜", count: 1_001), locked: false))
    }

    @MainActor func testOversizedUntrimmedDraftNeverStartsAnAssistantRequest() async throws {
        let api = try makeClient()
        defer { api.invalidate() }
        CoreMockURLProtocol.setHandler { _ in XCTFail("An over-limit draft must not reach the API"); throw URLError(.cancelled) }
        let assistant = AssistantStore(api: api)
        let draft = String(repeating: " ", count: 2_000) + "午餐"
        assistant.setDraft(draft, for: "chat")
        await assistant.sendText(in: "chat")
        XCTAssertEqual(assistant.thread("chat").draft, draft)
        XCTAssertNil(assistant.thread("chat").pendingSubmission)
        XCTAssertFalse(assistant.thread("chat").sending)
        XCTAssertNotNil(assistant.thread("chat").notice)
    }

    @MainActor func testFirstExistingConversationReadFailureShowsRetryNotWelcome() async throws {
        let api = try makeClient()
        defer { api.invalidate() }
        CoreMockURLProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
        let assistant = AssistantStore(api: api)
        await assistant.open("existing")
        let failed = assistant.thread("existing")
        guard case .loadError = failed.timelinePresentation else { return XCTFail("A failed read is not a new empty conversation") }
        XCTAssertTrue(failed.composerLocked)
        CoreMockURLProtocol.setHandler { try Self.response($0, json: #"{"items":[]}"#) }
        await assistant.open("existing")
        XCTAssertEqual(assistant.thread("existing").timelinePresentation, .welcome)
        XCTAssertFalse(assistant.thread("existing").composerLocked)
    }

    func testMarkdownRendersBlocksAndKeepsUnclosedStreamedCode() {
        let blocks = AssistantMarkdown.blocks("# 收支复盘\n\n- **午餐** 28 元\n1. 检查分类\n\n```swift\nlet cents = 2800\nlet partial")
        XCTAssertEqual(blocks.map(\.kind), [.heading(1), .listItem("•"), .listItem("1."), .code("swift")])
        XCTAssertEqual(blocks.last?.text, "let cents = 2800\nlet partial")
        XCTAssertEqual(String(AssistantMarkdown.inline("**午餐** 与 `code`").characters), "午餐 与 code")
        XCTAssertTrue(String(AssistantMarkdown.inline("尚未完成 **午").characters).contains("午"))
    }

    func testDraftChoicesDisplayActualSelectedNamesAndRespectEditedType() {
        let choices = AssistantDraftChoices(accounts: [Self.account("cash", "现金"), Self.account("bank", "工资卡")],
            categories: [Self.category("food", "餐饮", type: 0), Self.category("bonus", "奖金", type: 1)])
        XCTAssertEqual(choices.name(resource: "accounts", selected: "cash"), "现金")
        XCTAssertEqual(choices.name(resource: "accounts", selected: "bank"), "工资卡")
        XCTAssertEqual(choices.name(resource: "categories", selected: "bonus"), "奖金")
        XCTAssertEqual(choices.name(resource: "accounts", selected: "null"), "请选择")
        XCTAssertFalse(choices.name(resource: "accounts", selected: "deleted-secret-id").contains("deleted-secret-id"))
        let type = AssistantDraftEditing.transactionType(original: .integer(0), edits: ["type": "1"])
        XCTAssertEqual(choices.items(resource: "categories", type: type, query: "").map(\.id), ["bonus"])
        XCTAssertFalse(choices.categoryMatches("food", type: type))
        XCTAssertTrue(choices.categoryMatches("bonus", type: type))
        XCTAssertEqual(choices.items(resource: "accounts", type: type, query: "工资").map(\.id), ["bank"])
    }

    func testDraftCategoryPickerDistinguishesBookableCategoriesFromParents() throws {
        let choices = AssistantDraftChoices(categories: [Self.category("food", "餐饮", type: 0),
            Self.category("lunch", "午餐", type: 0, parentId: "food"), Self.category("taxi", "打车", type: 0),
            Self.category("bonus", "奖金", type: 1)])
        XCTAssertEqual(choices.items(resource: "categories", type: 0, query: "").map(\.id), ["lunch", "taxi"])
        XCTAssertFalse(choices.categoryMatches("food", type: 0))
        XCTAssertEqual(choices.items(resource: "categories", type: nil, query: "餐饮").count, 0)
        XCTAssertEqual(choices.items(resource: "parents", type: 0, query: "").map(\.id), ["null", "food", "taxi"])
        XCTAssertFalse(choices.categoryMatches("lunch", type: 0, parent: true))
        let income = AssistantDraftEditing.transactionType(original: .integer(0), edits: ["type": "income"])
        XCTAssertFalse(choices.categoryMatches("food", type: income, parent: true))
        XCTAssertEqual(choices.items(resource: "parents", type: income, query: "").map(\.id), ["null"])
        let schema: JSONValue = .object(["properties": .object(["parentId": .object(["type": .array([.string("string"), .string("null")])])])])
        let original: JSONValue = .object(["parentId": .string("food")])
        XCTAssertEqual(try AssistantDraftEditing.arguments(original: original, schema: schema, edits: [:]), original)
        let cleared = try AssistantDraftEditing.arguments(original: original, schema: schema, edits: ["parentId": "null"])
        XCTAssertEqual(cleared.objectValue?["parentId"], .null)
    }

    func testIncompleteImageAndLinkedRefundNeedExplicitCorrections() throws {
        let card: JSONValue = .object(["toolName": .string("transaction.create"),
            "preview": .object(["missing": .array([.string("date")])])])
        XCTAssertTrue(AssistantDraftEditing.requiresCompletion(card))
        let original: JSONValue = .object(["type": .integer(1), "amountCents": .integer(500), "categoryId": .string("returns"),
            "accountId": .string("cash"), "date": .null, "isRefund": .bool(true), "refundLinkedTxIds": .array([.string("bill")])])
        XCTAssertEqual(AssistantDraftEditing.transactionIssue(original: original, edits: [:]), "请补充日期。")
        let schema: JSONValue = .object(["properties": .object(["date": .object(["type": .array([.string("string"), .string("integer")])])])])
        XCTAssertEqual(try AssistantDraftEditing.arguments(original: original, schema: schema, edits: [:]), original)
        let dated = try AssistantDraftEditing.arguments(original: original, schema: schema, edits: ["date": "1793923200000"])
        XCTAssertEqual(dated["date"], .integer(1_793_923_200_000))
        XCTAssertEqual(dated["refundLinkedTxIds"], original["refundLinkedTxIds"])
        XCTAssertNil(AssistantDraftEditing.transactionIssue(original: dated, edits: [:]))
        XCTAssertNotNil(AssistantDraftEditing.transactionIssue(original: dated, edits: ["type": "expense"]))
        XCTAssertNotNil(AssistantDraftEditing.transactionIssue(original: dated, edits: ["isRefund": "false"]))
        XCTAssertNotNil(AssistantDraftEditing.transactionIssue(original: dated, edits: ["fundPurpose": "growth"]))
        XCTAssertNil(AssistantDraftEditing.transactionIssue(original: dated, edits: ["isRefund": "false", "refundLinkedTxIds": "[]"]))
    }

    func testNormalizedTransactionDraftUsesServerEnumsAndBeijingDates() throws {
        XCTAssertEqual(AssistantPreviewFormat.scalar(.integer(946_742_400_000), key: "date"), "2000年1月2日")
        let original: JSONValue = .object(["type": .integer(0), "date": .integer(1_793_836_800_000)])
        let schema: JSONValue = .object(["properties": .object([
            "type": .object(["enum": .array([.string("expense"), .string("income")])]),
            "date": .object(["type": .array([.string("string"), .string("integer")])]),
            "fundPurpose": .object(["enum": .array([.string("growth"), .null])])
        ])])
        XCTAssertEqual(AssistantDraftEditing.transactionType(original: .string("expense"), edits: [:]), 0)
        XCTAssertEqual(AssistantDraftEditing.transactionType(original: original["type"], edits: ["type": "income"]), 1)
        XCTAssertEqual(AssistantPreviewFormat.scalar(.string("income"), key: "type", context: "transaction.create"), "收入")
        let revised = try AssistantDraftEditing.arguments(original: original, schema: schema,
            edits: ["type": "income", "date": "1793923200000", "fundPurpose": "null"])
        XCTAssertEqual(revised["type"], .string("income"))
        XCTAssertEqual(revised["date"], .integer(1_793_923_200_000))
        XCTAssertEqual(revised.objectValue?["fundPurpose"], .null)
        XCTAssertThrowsError(try AssistantDraftEditing.arguments(original: original, schema: schema, edits: ["type": "refund"]))
        XCTAssertEqual(try AssistantDraftEditing.arguments(original: original, schema: schema, edits: [:]), original)
    }

    func testDraftPickerMatchesNormalizedTypesWithoutCoercingOtherFields() throws {
        let strings: JSONValue = .object(["enum": .array([.string("expense"), .string("income")])])
        let numbers: JSONValue = .object(["enum": .array([.integer(0), .integer(1)])])
        XCTAssertEqual(AssistantDraftEditing.fieldText(.integer(0), field: "type", schema: strings), "expense")
        XCTAssertEqual(AssistantDraftEditing.fieldText(.integer(1), field: "type", schema: strings), "income")
        XCTAssertEqual(AssistantDraftEditing.fieldText(.string("income"), field: "type", schema: numbers), "1")
        XCTAssertEqual(AssistantPreviewFormat.scalar(.integer(0), key: "type", context: "account.create"), "现金")
        XCTAssertNil(AssistantDraftEditing.transactionType(original: .integer(0), edits: ["type": "refund"]))
        let date: JSONValue = .object(["type": .array([.string("string"), .string("integer")])])
        let schema: JSONValue = .object(["properties": .object(["date": date, "type": strings, "note": date])])
        let revised = try AssistantDraftEditing.arguments(original: .object([:]), schema: schema,
            edits: ["date": "2026-11-29", "type": "expense", "note": "0012"])
        XCTAssertEqual(revised["date"], .string("2026-11-29"))
        XCTAssertEqual(revised["note"], .string("0012"))
        XCTAssertThrowsError(try AssistantDraftEditing.arguments(original: .object(["type": .string("income")]),
            schema: schema, edits: ["type": "refund"]))
    }

    func testDraftRevisionsKeepIntegerCentsAndImmutableSourceFacts() throws {
        let original: JSONValue = .object(["amountCents": .integer(100), "accountId": .string("cash"),
            "categoryId": .string("food"), "expectedRevision": .integer(7), "expectedTransactionToken": .string("source")])
        let schema: JSONValue = .object(["properties": .object(["amountCents": .object(["type": .string("integer")]),
            "accountId": .object(["type": .string("string")]), "categoryId": .object(["type": .string("string")]),
            "expectedRevision": .object(["type": .string("integer")])])])
        let revised = try AssistantDraftEditing.arguments(original: original, schema: schema,
            edits: ["amountCents": "12345", "accountId": "bank", "categoryId": "bonus", "expectedRevision": "0"])
        XCTAssertEqual(revised["amountCents"], .integer(12_345))
        XCTAssertEqual(revised["accountId"], .string("bank"))
        XCTAssertEqual(revised["categoryId"], .string("bonus"))
        XCTAssertEqual(revised["expectedRevision"], .integer(7))
        XCTAssertEqual(revised["expectedTransactionToken"], .string("source"))
        XCTAssertNil(AssistantDraftEditing.moneyCents("1.001"))
    }

    func testNullableDraftChoiceRemainsNullRatherThanALiteralIdentifier() throws {
        let revised = try AssistantDraftEditing.arguments(original: .object(["categoryId": .string("food")]),
            schema: .object(["properties": .object(["categoryId": .object(["type": .array([.string("string"), .string("null")])])])]),
            edits: ["categoryId": "null"])
        XCTAssertEqual(revised["categoryId"], .null)
    }

    func testEmptyTraceCannotExpandAndAnEmptyReloadCollapsesIt() {
        var trace = AssistantTraceDisclosureState(autoExpand: true)
        trace.receive(hasEntries: false, hasFailure: false)
        trace.toggle(hasEntries: false)
        XCTAssertFalse(trace.isExpanded)
        trace.receive(hasEntries: true, hasFailure: false)
        XCTAssertTrue(trace.isExpanded)
        trace.toggle(hasEntries: true)
        XCTAssertFalse(trace.isExpanded)
        trace.receive(hasEntries: true, hasFailure: true)
        XCTAssertTrue(trace.isExpanded)
        trace.receive(hasEntries: false, hasFailure: false)
        XCTAssertFalse(trace.isExpanded)
    }

    func testNarrowMoneyKeepsEveryIntegerCentIncludingTheExtremeNegativeValue() {
        for cents in [Int64(0), 12_345, 9_007_199_254_740_991, Int64.min] {
            let wrapped = LedgerFormat.wrappingMoney(cents)
            XCTAssertEqual(wrapped.replacingOccurrences(of: "\u{200B}", with: ""), LedgerFormat.money(cents))
            if cents.magnitude >= 100_000 { XCTAssertTrue(wrapped.contains(",\u{200B}")) }
        }
    }

    func testFourFundCardsUseOneMeasuredHeightAt375Points() {
        let grid = PlanFundGridMetrics(width: 375 - 36, heights: [248, 360, 280, 320])
        XCTAssertEqual(grid.cellWidth, 163.5)
        XCTAssertEqual(grid.size.height, 732)
        for index in 0..<4 {
            XCTAssertEqual(grid.frame(at: index).height, 360)
            XCTAssertEqual(grid.frame(at: index).width, 163.5)
        }
        XCTAssertEqual(grid.frame(at: 1).minX - grid.frame(at: 0).maxX, 12)
        XCTAssertEqual(grid.frame(at: 2).minY - grid.frame(at: 0).maxY, 12)
    }

    func testRatioTotalsAndDifferenceUseExactBasisPoints() {
        let valid = PlanRatioValidation([.growth: "25.01", .reserve: "14.99", .essentials: "50", .joy: "10"])
        XCTAssertEqual(valid.totalBps, 10_000)
        XCTAssertEqual(valid.differenceBps, 0)
        XCTAssertTrue(valid.isValid)
        let over = PlanRatioValidation([.growth: "25", .reserve: "15", .essentials: "50", .joy: "10.01"])
        XCTAssertEqual(over.differenceBps, -1)
        XCTAssertFalse(over.isValid)
        XCTAssertNil(PlanRatioValidation([.growth: "25.001", .reserve: "15", .essentials: "50", .joy: "10"]).totalBps)
    }

    func testPurposeProgressIncludesAuthoritativeOrdinaryIncomeButNeverRebuildsBalance() throws {
        let summary = try Self.summary(balance: 12_345, funded: 10_000, income: 5_000)
        XCTAssertEqual(summary.fundingCents(for: .growth), 15_000)
        XCTAssertEqual(summary.remainingFundingRatio(for: .growth), 0.823, accuracy: 0.0001)
        XCTAssertEqual(summary.balances.growth, 12_345)
        XCTAssertEqual(try Self.summary(balance: -100, funded: 0, income: 1_000).remainingFundingRatio(for: .growth), 0)
    }

    @MainActor func testFailedSalaryShareReadIsExplicitAndRetryable() async throws {
        let api = try makeClient()
        defer { api.invalidate() }
        let salary = try Self.salary()
        let records = LedgerFundRecordsStore(purpose: .growth)
        CoreMockURLProtocol.setHandler { _ in throw URLError(.timedOut) }
        await records.loadShare(for: salary, api: api)
        guard case .failed = records.shareStates[salary.id] else { return XCTFail("A failed read must not remain loading") }
        XCTAssertFalse(records.readingShares.contains(salary.id))
        XCTAssertNil(records.shares[salary.id])
        CoreMockURLProtocol.setHandler { try Self.response($0, json: Self.salaryJSON) }
        await records.loadShare(for: salary, api: api, retry: true)
        XCTAssertEqual(records.shares[salary.id], 2_500)
        XCTAssertEqual(records.shareStates[salary.id], .allocated(amount: 2_500, bps: 2_500, grouped: false))
    }

    @MainActor func testUnallocatedSalaryHasFallbackInsteadOfInventedZeroOrPermanentSpinner() async throws {
        let api = try makeClient()
        defer { api.invalidate() }
        let salary = try Self.salary()
        CoreMockURLProtocol.setHandler { try Self.response($0, json: Self.unallocatedSalaryJSON) }
        let records = LedgerFundRecordsStore(purpose: .growth)
        await records.loadShare(for: salary, api: api)
        XCTAssertEqual(records.shareStates[salary.id], .unallocated)
        XCTAssertEqual(records.shareText(salary), "未分配")
        XCTAssertNil(records.shares[salary.id])
        XCTAssertTrue(records.readingShares.isEmpty)
    }

    @MainActor func testCancelledShareReadCanLoadAgainOnTheNextAppearance() async throws {
        let api = try makeClient()
        defer { api.invalidate() }
        CoreMockURLProtocol.setHandler { try Self.response($0, json: Self.salaryJSON) }
        let records = LedgerFundRecordsStore(purpose: .growth)
        let salary = try Self.salary()
        let job = Task { @MainActor in await records.loadShare(for: salary, api: api) }
        job.cancel()
        await job.value
        XCTAssertNotEqual(records.shareStates[salary.id], .loading)
        XCTAssertTrue(records.readingShares.isEmpty)
        await records.loadShare(for: salary, api: api)
        XCTAssertEqual(records.shareStates[salary.id], .allocated(amount: 2_500, bps: 2_500, grouped: false))
    }

    @MainActor func testInactiveAndGroupedSalarySharesAreNotIndividualZeroAmounts() async throws {
        let api = try makeClient()
        defer { api.invalidate() }
        let salary = try Self.salary()
        let records = LedgerFundRecordsStore(purpose: .growth)
        CoreMockURLProtocol.setHandler { try Self.response($0, json: Self.salaryJSON.replacingOccurrences(of: #""status":"active""#, with: #""status":"inactive""#)) }
        await records.loadShare(for: salary, api: api)
        XCTAssertEqual(records.shareStates[salary.id], .unavailable("分配已停用"))
        XCTAssertNil(records.shares[salary.id])
        CoreMockURLProtocol.setHandler { try Self.response($0, json: Self.salaryJSON.replacingOccurrences(of: "salary:salary", with: "legacy-group:period")) }
        await records.loadShare(for: salary, api: api, retry: true)
        XCTAssertEqual(records.shareText(salary), "合并分配")
        XCTAssertEqual(records.shareStates[salary.id], .allocated(amount: 2_500, bps: 2_500, grouped: true))
    }

    @MainActor func testSalaryListFailureDoesNotHideThePurposeBills() async throws {
        let api = try makeClient()
        defer { api.invalidate() }
        CoreMockURLProtocol.setHandler { request in
            if request.url?.path == "/api/v1/salaries" { throw URLError(.notConnectedToInternet) }
            if request.url?.path == "/api/v1/transactions" { return try Self.response(request, json: Self.billPageJSON) }
            return try Self.response(request, json: #"{"items":[]}"#)
        }
        let records = LedgerFundRecordsStore(purpose: .growth)
        await records.load(api: api)
        XCTAssertNotNil(records.allocationsError)
        XCTAssertNil(records.billsError)
        XCTAssertEqual(records.bills.map(\.id), ["bill"])
        XCTAssertTrue(records.billsLoaded)
        XCTAssertFalse(records.loading)
    }

    @MainActor func testRefreshReloadsTopSummaryAndBothListsAndInvalidatesFrozenShareCache() async throws {
        let api = try makeClient()
        defer { api.invalidate() }
        let summary = LedgerResource<LedgerFundSummary>()
        let records = LedgerFundRecordsStore(purpose: .growth)
        let lock = NSLock()
        var reads: [String: Int] = [:]
        CoreMockURLProtocol.setHandler { request in
            let route = request.url?.path ?? ""
            let count = lock.withLock { reads[route, default: 0] += 1; return reads[route, default: 0] }
            switch route {
            case "/api/v1/financial-funds/summary": return try Self.response(request, json: Self.summaryJSON(balance: Int64(count * 100), funded: 1_000, income: 500))
            case "/api/v1/salaries": return try Self.response(request, json: #"{"items":["# + Self.unallocatedSalaryJSON + "]}")
            case "/api/v1/salaries/salary": return try Self.response(request, json: Self.salaryJSON)
            case "/api/v1/transactions": return try Self.response(request, json: Self.billPageJSON)
            default: return try Self.response(request, json: #"{"items":[]}"#)
            }
        }
        await LedgerFundRefresh.reload(summary: summary, records: records, api: api)
        await records.loadShare(for: try Self.salary(), api: api)
        XCTAssertNotNil(records.shares["salary"])
        await LedgerFundRefresh.reload(summary: summary, records: records, api: api)
        XCTAssertEqual(summary.value?.balances.growth, 200)
        XCTAssertNil(records.shares["salary"], "Refresh must not retain a now-stale salary grant")
        XCTAssertEqual(lock.withLock { reads["/api/v1/salaries"] }, 2)
        XCTAssertEqual(lock.withLock { reads["/api/v1/transactions"] }, 2)
        XCTAssertEqual(api.ledgerRevision, 0, "All audit refreshes are read-only")
    }

    @MainActor func testFundReadStateCannotBeReusedByAnotherAccount() async throws {
        let api = try makeClient()
        let other = try makeClient()
        defer { api.invalidate(); other.invalidate() }
        let records = LedgerFundRecordsStore(purpose: .growth)
        CoreMockURLProtocol.setHandler { request in
            if request.url?.path == "/api/v1/transactions" { return try Self.response(request, json: Self.billPageJSON) }
            return try Self.response(request, json: #"{"items":[]}"#)
        }
        await records.load(api: api)
        CoreMockURLProtocol.setHandler { _ in XCTFail("A bound store must never read another account"); throw URLError(.cancelled) }
        await records.load(api: other)
        await records.loadShare(for: try Self.salary(), api: other)
        XCTAssertEqual(records.bills.map(\.id), ["bill"])
    }

    @MainActor func testFrozenOrganizationPreviewCanRetryAfterTheSheetLosesItsLocalSelection() async throws {
        let api = try makeClient()
        defer { api.invalidate() }
        let assistant = AssistantStore(api: api)
        CoreMockURLProtocol.setHandler { try Self.response($0, json: #"{"items":[]}"#) }
        await assistant.open("chat")
        let lock = NSLock()
        var bodies: [JSONValue] = []
        CoreMockURLProtocol.setHandler { request in
            XCTAssertTrue(request.url?.path.hasSuffix("/organization/prepare") == true)
            let body = try Self.requestBody(request)
            let count = lock.withLock { bodies.append(body); return bodies.count }
            if count == 1 { throw URLError(.timedOut) }
            return try Self.response(request, json: #"{"messages":[{"id":"draft-message","conversationId":"chat","role":"assistant","kind":"tool-card","createdAt":1,"content":{"version":1,"card":{"version":1,"actionId":"draft","toolName":"spending.apply","status":"pending","fingerprint":"guard","summary":"整理预览","values":{},"preview":{},"warnings":[]}}}],"action":{"id":"draft","conversationId":"chat","status":"pending"}}"#)
        }
        let first = await assistant.prepareOrganization(in: "chat", messageID: "source", runID: "run", selected: ["chosen"])
        XCTAssertFalse(first)
        XCTAssertEqual(assistant.workspacePendingBodies["organization:source"]?["actionIds"], .array([.string("chosen")]))
        XCTAssertFalse(assistant.workspaceBusy.contains("organization:source"))
        let second = await assistant.prepareOrganization(in: "chat", messageID: "source", runID: "run", selected: [])
        XCTAssertTrue(second)
        let sent = lock.withLock { bodies }
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.first, sent.last, "The retry must preserve its client request id and explicit chosen scope")
        XCTAssertNil(assistant.workspacePendingBodies["organization:source"])
        XCTAssertEqual(api.ledgerRevision, 0, "Preparing an AI preview is not a ledger write")
    }

    @MainActor func testUncertainDraftCanOnlyRetryItsOwnOperationWithTheOriginalBody() async throws {
        let history = #"{"items":[{"id":"message","conversationId":"chat","role":"assistant","kind":"tool-card","createdAt":1,"content":{"version":1,"card":{"version":1,"actionId":"draft","toolName":"transaction.create","writes":true,"status":"pending","fingerprint":"guard"}}}]}"#
        for operation in ["confirm", "revise"] {
            let api = try makeClient()
            defer { api.invalidate() }
            let assistant = AssistantStore(api: api)
            let lock = NSLock()
            var posts: [JSONValue] = []
            CoreMockURLProtocol.setHandler { request in
                if request.httpMethod != "POST" {
                    return try Self.response(request, json: request.url?.path.hasSuffix("/messages") == true ? history : #"{"items":[]}"#)
                }
                XCTAssertTrue(request.url?.path.hasSuffix("/draft/" + operation) == true)
                let body = try Self.requestBody(request)
                let count = lock.withLock { posts.append(body); return posts.count }
                if count == 1 { throw URLError(.timedOut) }
                let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 429, httpVersion: nil, headerFields: nil))
                return (response, Data())
            }
            await assistant.open("chat")
            let card = try XCTUnwrap(assistant.thread("chat").messages.first?.content.card)
            XCTAssertTrue(assistant.canRevise(on: card, in: "chat"))
            XCTAssertTrue(assistant.canAct(on: card, in: "chat"))
            let original: JSONValue = .object(["amountCents": .integer(500)])
            if operation == "confirm" {
                await assistant.performAction(card, in: "chat", confirm: true, body: original)
            } else {
                let result = await assistant.reviseDraft(card, in: "chat", arguments: original)
                XCTAssertFalse(result)
            }
            await assistant.open("chat")
            await assistant.performAction(card, in: "chat", confirm: false)
            let changed: JSONValue = .object(["amountCents": .integer(999)])
            await assistant.performAction(card, in: "chat", confirm: true, body: changed)
            let revised = await assistant.reviseDraft(card, in: "chat", arguments: changed)
            XCTAssertFalse(revised)
            XCTAssertFalse(assistant.canAct(on: card, in: "chat", confirm: false))
            XCTAssertEqual(assistant.canAct(on: card, in: "chat"), operation == "confirm")
            XCTAssertEqual(assistant.canRevise(on: card, in: "chat"), operation == "revise")
            let sent = lock.withLock { posts }
            XCTAssertEqual(sent.count, 2)
            XCTAssertEqual(sent.first, sent.last)
            if operation == "revise" {
                XCTAssertNotNil(sent.first?["clientRequestId"].stringValue)
                XCTAssertEqual(sent.first?["arguments"], original)
                let closed = history.replacingOccurrences(of: "pending", with: "cancelled")
                CoreMockURLProtocol.setHandler { request in
                    XCTAssertEqual(request.httpMethod, "GET")
                    return try Self.response(request, json: request.url?.path.hasSuffix("/messages") == true ? closed : #"{"items":[]}"#)
                }
                await assistant.open("chat")
                XCTAssertNil(assistant.workspacePendingBodies["revise:draft"])
                XCTAssertFalse(assistant.canRevise(on: card, in: "chat"))
            } else { XCTAssertEqual(sent.first, original) }
            XCTAssertEqual(api.ledgerRevision, 0)
        }
    }

    @MainActor func testPendingSelectionCannotPageOrChangeItsFrozenChoices() async throws {
        let api = try makeClient()
        defer { api.invalidate() }
        let value: JSONValue = .object(["id": .string("selection"), "kind": .string("account"), "status": .string("pending"),
            "expiresAt": .integer(Int64(Date().timeIntervalSince1970 * 1_000) + 60_000), "multiple": .bool(true), "items": .array([])])
        let selection = AssistantSelectionStore(api: api, conversationID: "chat", value: value)
        selection.choose("cash")
        CoreMockURLProtocol.setHandler { _ in throw URLError(.timedOut) }
        let result = await selection.answer()
        XCTAssertNil(result)
        XCTAssertTrue(selection.editingLocked)
        CoreMockURLProtocol.setHandler { request in
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 429,
                httpVersion: nil, headerFields: nil))
            return (response, Data())
        }
        let throttled = await selection.answer()
        XCTAssertNil(throttled)
        XCTAssertTrue(selection.editingLocked, "Rate limiting cannot resolve the earlier timeout")
        CoreMockURLProtocol.setHandler { _ in XCTFail("Frozen selection must not fetch another page"); throw URLError(.cancelled) }
        await selection.page(30)
        selection.choose("bank")
        XCTAssertEqual(selection.selected, ["cash"])
        XCTAssertTrue(selection.canAnswer, "Only an explicit retry of the same answer remains available")
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    func testSpendingSuggestionsRequireExplicitEligibleSelection() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let card: JSONValue = .object(["status": .string("ready"), "runId": .string("run"),
            "expiresAt": .integer(1_700_000_060_000), "actions": .array([
                .object(["kind": .string("category"), "actionId": .string("chosen")]),
                .object(["kind": .string("tag"), "actionId": .string("chosen")]),
                .object(["kind": .string("category"), "actionId": .string("blocked"), "status": .string("blocked")]),
                .object(["kind": .string("template"), "actionId": .string("retired")])])])
        XCTAssertEqual(AssistantSpendingSelection.actions(card).compactMap { $0["actionId"].stringValue }, ["chosen"])
        XCTAssertNil(AssistantSpendingSelection.prompt(card: card, selected: [], now: now))
        XCTAssertNotNil(AssistantSpendingSelection.prompt(card: card, selected: ["chosen"], now: now))
        XCTAssertNil(AssistantSpendingSelection.prompt(card: card, selected: ["blocked"], now: now))
        XCTAssertNil(AssistantSpendingSelection.prompt(card: card, selected: ["retired"], now: now))
        XCTAssertNil(AssistantSpendingSelection.prompt(card: card, selected: ["chosen"], now: now.addingTimeInterval(61)))
    }

    @MainActor func testPurposeAssignmentUnknownOutcomeReplaysOneOperation() async throws {
        let api = try makeClient()
        defer { api.invalidate() }
        let billJSON = #"{"id":"bill","type":0,"amountCents":1200,"categoryId":"food","accountId":"cash","date":1793836800000,"note":"午餐","tags":[],"isRefund":false,"fundPurpose":null,"updatedAt":1793836800000}"#
        let bill = try JSONDecoder().decode(LedgerTransaction.self, from: Data(billJSON.utf8))
        let store = LedgerUnclassifiedBillsStore()
        let lock = NSLock()
        var writes: [JSONValue] = []
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "PATCH" {
                let body = try Self.requestBody(request)
                let count = lock.withLock { writes.append(body); return writes.count }
                if count == 1 { throw URLError(.networkConnectionLost) }
                if count == 2 {
                    let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 429,
                                                                httpVersion: nil, headerFields: nil))
                    return (response, Data())
                }
                return try Self.response(request, json: billJSON.replacingOccurrences(of: #""fundPurpose":null"#, with: #""fundPurpose":"joy""#))
            }
            return try Self.response(request, json: #"{"billPurpose":{"transactionId":"bill","transactionToken":"original-token","fundPurposeRevision":0,"fundPurpose":null}}"#)
        }
        await store.assign(.joy, to: bill, api: api)
        XCTAssertTrue(store.needsRetry.contains(bill.id))
        XCTAssertNil(store.assigning)
        await store.assign(.growth, to: bill, api: api)
        XCTAssertTrue(store.needsRetry.contains(bill.id))
        XCTAssertEqual(api.ledgerRevision, 0)
        await store.assign(.growth, to: bill, api: api)
        let sent = lock.withLock { writes }
        XCTAssertEqual(sent.count, 3)
        XCTAssertTrue(sent.allSatisfy { $0 == sent.first }, "A changed UI choice cannot replace an uncertain financial operation")
        XCTAssertEqual(sent.first?["fundPurpose"], .string("joy"))
        XCTAssertFalse(store.needsRetry.contains(bill.id))
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testSecondaryPlanningStoresRefuseCrossAccountReadsAndWrites() async throws {
        let api = try makeClient(); let other = try makeClient()
        defer { api.invalidate(); other.invalidate() }
        let unclassified = LedgerUnclassifiedBillsStore()
        let refunds = LedgerUnallocatedRefundStore()
        let allocations = LedgerIncomeAllocationStore()
        let history = PlanHistoryStore()
        let bill = try JSONDecoder().decode(LedgerTransaction.self, from: Data(#"{"id":"income","type":1,"amountCents":1200,"categoryId":"bonus","accountId":"cash","date":1793836800000,"note":"奖金","tags":[],"isRefund":false,"fundPurpose":null,"updatedAt":1793836800000}"#.utf8))
        let lock = NSLock()
        var attempted: JSONValue?
        CoreMockURLProtocol.setHandler { request in
            // Complete both concurrent reads. Lose the write response so there is a real
            // pending operation that must remain bound to its original account.
            switch request.url?.path {
            case "/api/v1/transactions":
                return try Self.response(request, json: #"{"items":[],"total":0,"limit":100,"offset":0}"#)
            case "/api/v1/financial-funds/migration-issues":
                return try Self.response(request, json: #"{"contractVersion":1,"items":[],"total":0,"limit":50,"offset":0}"#)
            case "/api/v1/financial-planning/bill-purposes/income":
                return try Self.response(request, json: #"{"billPurpose":{"transactionId":"income","transactionToken":"source","fundPurposeRevision":0,"fundPurpose":null}}"#)
            case "/api/v1/financial-funds/config":
                return try Self.response(request, json: #"{"contractVersion":1,"config":{"revision":3,"timeZone":"Asia/Shanghai","ratiosBps":{"growth":2500,"reserve":1500,"essentials":5000,"joy":1000}}}"#)
            case "/api/v1/financial-funds/income-allocations":
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try Self.requestBody(request)
                lock.withLock { attempted = body }
                throw URLError(.networkConnectionLost)
            case "/api/v1/categories", "/api/v1/accounts", "/api/v1/salaries":
                return try Self.response(request, json: #"{"items":[]}"#)
            default: throw URLError(.badServerResponse)
            }
        }
        await unclassified.reload(api: api); await refunds.reload(api: api); await history.load(api: api)
        XCTAssertTrue(unclassified.hasLoaded && refunds.hasLoaded)
        XCTAssertNil(history.error)
        let first = await allocations.allocate(bill, api: api)
        XCTAssertFalse(first)
        XCTAssertTrue(allocations.needsRetry.contains(bill.id))
        let original = try XCTUnwrap(lock.withLock { attempted })
        XCTAssertNotNil(original["operationId"].stringValue)
        CoreMockURLProtocol.setHandler { _ in XCTFail("A retained planning store must never use another account's client"); throw URLError(.cancelled) }
        await unclassified.reload(api: other); await unclassified.assign(.joy, to: bill, api: other)
        await refunds.reload(api: other); await history.load(api: other)
        let foreign = await allocations.allocate(bill, api: other)
        XCTAssertFalse(foreign)
        let foreignRetry = await allocations.retry(bill, api: other)
        XCTAssertFalse(foreignRetry)
        XCTAssertTrue(allocations.needsRetry.contains(bill.id))
        XCTAssertEqual(other.ledgerRevision, 0)
        XCTAssertEqual(api.ledgerRevision, 0)
        XCTAssertNil(unclassified.assigning)
        XCTAssertNil(allocations.busyId)

        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/api/v1/financial-funds/income-allocations")
            XCTAssertEqual(try Self.requestBody(request), original)
            return try Self.response(request, json: #"{"contractVersion":1,"allocation":{"transactionId":"income","revision":1,"amountCents":1200,"ratiosBps":{"growth":2500,"reserve":1500,"essentials":5000,"joy":1000},"targets":{"growth":300,"reserve":180,"essentials":600,"joy":120},"createdAt":1793836800000}}"#)
        }
        let recovered = await allocations.retry(bill, api: api)
        XCTAssertTrue(recovered)
        XCTAssertTrue(allocations.needsRetry.isEmpty)
        XCTAssertEqual(api.ledgerRevision, 1)
        XCTAssertEqual(other.ledgerRevision, 0)
    }

    @MainActor func testRefreshDuringPaginationDiscardsOldPageAndAllowsLoadingMore() async throws {
        for isRefund in [false, true] {
            let api = try makeClient(protocolClass: PlanAssistantHeldURLProtocol.self)
            defer { api.invalidate() }
            let refunds = LedgerUnallocatedRefundStore()
            let unclassified = LedgerUnclassifiedBillsStore()
            let held = expectation(description: "Hold the old second page, refund = \(isRefund)")
            let lock = NSLock()
            var pending: PlanAssistantHeldURLProtocol?
            func page(_ id: String, offset: Int) -> [String: Any] {
                let row: [String: Any] = ["id": id, "type": 1, "amountCents": 1100, "categoryId": "bonus",
                    "accountId": "cash", "date": 1793836800000, "note": "", "tags": [String](),
                    "isRefund": isRefund, "updatedAt": 1793836800000]
                return ["items": [row], "total": 2, "offset": offset, "limit": 100]
            }
            PlanAssistantHeldURLProtocol.setHandler { transport in
                guard let url = transport.request.url, url.path == "/api/v1/transactions" else {
                    try transport.respond(["items": []]); return
                }
                if url.query?.contains("offset=1") != true {
                    try transport.respond(page("first", offset: 0))
                } else if lock.withLock({ pending == nil }) {
                    lock.withLock { pending = transport }
                    held.fulfill()
                } else {
                    try transport.respond(page("new", offset: 1))
                }
            }
            @MainActor func reload() async {
                if isRefund { await refunds.reload(api: api) } else { await unclassified.reload(api: api) }
            }
            @MainActor func loadMore() async {
                if isRefund { await refunds.loadMore(api: api) } else { await unclassified.loadMore(api: api) }
            }
            await reload()
            let previous = Task { @MainActor in await loadMore() }
            await fulfillment(of: [held], timeout: 3)
            let response = try XCTUnwrap(lock.withLock { pending })
            await reload()
            try response.respond(page("obsolete", offset: 1))
            await previous.value
            XCTAssertFalse(isRefund ? refunds.loadingMore : unclassified.loadingMore)
            await loadMore()
            let rows = isRefund ? refunds.items : unclassified.items
            XCTAssertEqual(rows.map(\.id), ["first", "new"])
        }
    }

    @MainActor func testLedgerNameRefreshIsNotLostWhileTheInitialMetadataReadIsInFlight() async throws {
        let held = expectation(description: "Initial account-name read is held")
        let lock = NSLock(); var pending: PlanAssistantHeldURLProtocol?; var reads = 0
        PlanAssistantHeldURLProtocol.setHandler { transport in
            if transport.request.url?.path == "/api/v1/accounts" {
                let count = lock.withLock { reads += 1; return reads }
                if count == 1 { lock.withLock { pending = transport }; held.fulfill() }
                else { try transport.respond(["items": [["id": "bank", "name": "新账户", "type": 0, "initialBalanceCents": 0, "isBuiltin": false]]]) }
            } else { try transport.respond(["items": []]) }
        }
        let api = try makeClient(protocolClass: PlanAssistantHeldURLProtocol.self)
        defer { api.invalidate() }
        let assistant = AssistantStore(api: api)
        let job = Task { @MainActor in await assistant.loadLedgerMetadataIfNeeded() }
        await fulfillment(of: [held], timeout: 3)
        await assistant.loadLedgerMetadataIfNeeded(refresh: true)
        let transport = try XCTUnwrap(lock.withLock { pending })
        try transport.respond(["items": [["id": "bank", "name": "旧账户", "type": 0, "initialBalanceCents": 0, "isBuiltin": false]]])
        await job.value
        XCTAssertEqual(lock.withLock { reads }, 2)
        XCTAssertEqual(assistant.ledgerMetadata?.accountName("bank"), "新账户")
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor private func makeClient(protocolClass: AnyClass = CoreMockURLProtocol.self) throws -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [protocolClass]
        return try APIClient(baseURL: ServerAddress.parse("https://example.com"), credentialStore: CoreMemoryCredentialStore(), restoreSession: false, configuration: configuration)
    }

    private static func requestBody(_ request: URLRequest) throws -> JSONValue {
        if let bytes = request.httpBody { return try JSONDecoder().decode(JSONValue.self, from: bytes) }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open(); defer { stream.close() }
        var bytes = Data(); var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { throw URLError(.cannotDecodeContentData) }
            if count == 0 { break }
            bytes.append(contentsOf: buffer.prefix(count))
        }
        return try JSONDecoder().decode(JSONValue.self, from: bytes)
    }

    private static func response(_ request: URLRequest, json: String) throws -> (HTTPURLResponse, Data) {
        let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
        return (response, Data(json.utf8))
    }
    private static func account(_ id: String, _ name: String) -> LedgerAccount {
        LedgerAccount(id: id, name: name, type: 0, initialBalanceCents: 0, isBuiltin: false)
    }
    private static func category(_ id: String, _ name: String, type: Int, parentId: String? = nil) -> LedgerCategory {
        LedgerCategory(id: id, name: name, type: type, parentId: parentId, icon: "", color: 0, isBuiltin: false)
    }
    private static func salary() throws -> PlanSalary {
        try JSONDecoder().decode(PlanSalary.self, from: Data(unallocatedSalaryJSON.utf8))
    }
    private static func summary(balance: Int64, funded: Int64, income: Int64) throws -> LedgerFundSummary {
        try JSONDecoder().decode(LedgerFundSummary.self, from: Data(summaryJSON(balance: balance, funded: funded, income: income).utf8))
    }
    private static func summaryJSON(balance: Int64, funded: Int64, income: Int64) -> String {
        """
        {"contractVersion":1,"asOf":1793836800000,"snapshotToken":"snapshot","balances":{"growth":\(balance),"reserve":0,"essentials":0,"joy":0},"totals":{"funded":{"growth":\(funded),"reserve":0,"essentials":0,"joy":0},"income":{"growth":\(income),"reserve":0,"essentials":0,"joy":0},"grossSpent":{"growth":0,"reserve":0,"essentials":0,"joy":0},"refunded":{"growth":0,"reserve":0,"essentials":0,"joy":0}},"coverage":{"complete":true,"unallocatedSalaryCount":0,"unallocatedSalaryCents":0,"unassignedTransactionCount":0,"unassignedTransactionCents":0,"invalidRefundCount":0,"unresolvedRefundCents":0,"issueCount":0,"unknownUnallocatedSalaryCount":0}}
        """
    }
    private static let unallocatedSalaryJSON = #"{"id":"salary","amountCents":10000,"date":1793836800000,"note":"工资","accountId":"cash","updatedAt":1793836800000,"fundGrant":null}"#
    private static let salaryJSON = #"{"id":"salary","amountCents":10000,"date":1793836800000,"note":"工资","accountId":"cash","updatedAt":1793836800000,"fundGrant":{"grantId":"salary:salary","revision":1,"status":"active","sourceAmountCents":10000,"ratiosBps":{"growth":2500,"reserve":1500,"essentials":5000,"joy":1000},"targets":{"growth":2500,"reserve":1500,"essentials":5000,"joy":1000}}}"#
    private static let billPageJSON = #"{"items":[{"id":"bill","type":0,"amountCents":1200,"categoryId":"food","accountId":"cash","date":1793836800000,"note":"午餐","tags":[],"isRefund":false,"fundPurpose":"growth","updatedAt":1793836800000}],"total":1,"limit":100,"offset":0}"#
}

/// A held response exercises real async store scheduling, not source-string inspection.
private final class PlanAssistantHeldURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = (PlanAssistantHeldURLProtocol) throws -> Void
    private static let lock = NSLock()
    private static var handler: Handler?
    static func setHandler(_ value: Handler?) { lock.withLock { handler = value } }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "example.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.lock.withLock({ Self.handler }) else { throw URLError(.badServerResponse) }
            try handler(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
    func respond(_ value: Any) throws {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]) else { throw URLError(.badServerResponse) }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: value))
        client?.urlProtocolDidFinishLoading(self)
    }
}
