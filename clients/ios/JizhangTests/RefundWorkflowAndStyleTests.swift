import SwiftUI
import XCTest
@testable import Jizhang

final class RefundWorkflowAndStyleTests: XCTestCase {
    @MainActor
    func testPinStoreIsolatesAccountsAndCapsLists() {
        let suiteName = "RefundPinTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = RefundSourcePinStore(defaults: defaults)
        let scopeA = "https://a.example|user-1"
        let scopeB = "https://b.example|user-2"

        store.togglePin("tx-recharge", scope: scopeA)
        XCTAssertTrue(store.isPinned("tx-recharge", scope: scopeA))
        XCTAssertFalse(store.isPinned("tx-recharge", scope: scopeB))
        XCTAssertEqual(store.pinnedIds(scope: scopeA), ["tx-recharge"])
        XCTAssertEqual(store.pinnedIds(scope: scopeB), [])

        // Recent list excludes IDs already pinned.
        store.recordRecent(["tx-recharge", "tx-other"], scope: scopeA)
        XCTAssertEqual(store.recentIds(scope: scopeA), ["tx-other"])

        // Unpinning returns the ID to recents if present.
        store.togglePin("tx-recharge", scope: scopeA)
        XCTAssertFalse(store.isPinned("tx-recharge", scope: scopeA))
        XCTAssertEqual(store.recentIds(scope: scopeA), ["tx-recharge", "tx-other"])

        // Pin cap is enforced (max 20) and recent cap is enforced (max 8).
        for idx in 1...25 {
            store.togglePin("pin-\(idx)", scope: scopeB)
        }
        XCTAssertEqual(store.pinnedIds(scope: scopeB).count, RefundSourcePinStore.maxPinnedCount)
        XCTAssertEqual(store.pinnedIds(scope: scopeB).first, "pin-25")

        for idx in 1...12 {
            store.recordRecent(["rec-\(idx)"], scope: scopeB)
        }
        XCTAssertEqual(store.recentIds(scope: scopeB).count, RefundSourcePinStore.maxRecentCount)
        XCTAssertEqual(store.recentIds(scope: scopeB).first, "rec-12")
    }

    func testQuickAmountOptionsForSingleOriginalWithHistoryAndRemaining() {
        let original = makeExpense(
            id: "tx-1",
            amountCents: 10_000,
            refundedCents: 3_000,
            refundDetails: [
                LedgerRefundDetail(id: "r1", amountCents: 2_000, date: 1_700_000_000_000, note: "退款1",
                                   originalCount: 1, attribution: "direct", attributedCents: 2_000),
                LedgerRefundDetail(id: "r2", amountCents: 1_000, date: 1_700_100_000_000, note: "退款2",
                                   originalCount: 1, attribution: "direct", attributedCents: 1_000)
            ]
        )

        let options = RefundQuickAmountCalculator.options(for: [original])
        XCTAssertEqual(options.map(\.title), ["上次", "剩余", "全额", "1/2", "1/3", "1/4"])
        XCTAssertEqual(options.map(\.cents), [1_000, 7_000, 10_000, 5_000, 3_333, 2_500])
    }

    func testQuickAmountOptionsDeduplicatesAndNeverEmitsZero() {
        let oneCent = makeExpense(id: "tx-tiny", amountCents: 1)
        let tinyOptions = RefundQuickAmountCalculator.options(for: [oneCent])
        XCTAssertEqual(tinyOptions.map(\.title), ["全额"])
        XCTAssertEqual(tinyOptions.map(\.cents), [1])
        XCTAssertTrue(tinyOptions.allSatisfy { $0.cents > 0 })

        let halfRefunded = makeExpense(
            id: "tx-half",
            amountCents: 10_000,
            refundedCents: 5_000,
            refundDetails: [
                LedgerRefundDetail(id: "r1", amountCents: 5_000, date: 1_700_000_000_000, note: "退一半",
                                   originalCount: 1, attribution: "direct", attributedCents: 5_000)
            ]
        )
        let deduped = RefundQuickAmountCalculator.options(for: [halfRefunded])
        // `上次` (5000) keeps priority over duplicate `剩余` (5000) and `1/2` (5000).
        XCTAssertEqual(deduped.map(\.title), ["上次", "全额", "1/3", "1/4"])
        XCTAssertEqual(deduped.map(\.cents), [5_000, 10_000, 3_333, 2_500])
    }

    func testQuickAmountOptionsForMultipleOriginalsOmitsSingleLastRefund() {
        let first = makeExpense(
            id: "tx-a",
            amountCents: 6_000,
            refundedCents: 0,
            refundDetails: [
                LedgerRefundDetail(id: "r1", amountCents: 500, date: 1_700_000_000_000, note: "",
                                   originalCount: 1, attribution: "direct", attributedCents: 500)
            ]
        )
        let second = makeExpense(id: "tx-b", amountCents: 4_000)

        let options = RefundQuickAmountCalculator.options(for: [first, second])
        XCTAssertEqual(options.map(\.title), ["全额", "1/2", "1/3", "1/4"])
        XCTAssertEqual(options.map(\.cents), [10_000, 5_000, 3_333, 2_500])
    }

    func testCategoryVisualsResolvesKnownIconsAndHexColors() {
        XCTAssertEqual(LedgerCategoryVisuals.symbol(icon: "food", type: .expense), "fork.knife")
        XCTAssertEqual(LedgerCategoryVisuals.symbol(icon: "transport", type: .expense), "car.fill")
        XCTAssertEqual(LedgerCategoryVisuals.symbol(icon: "other", type: .expense, categoryName: "咖啡"), "cup.and.saucer.fill")
        XCTAssertEqual(LedgerCategoryVisuals.symbol(icon: "other", type: .expense, categoryName: "自定义分类"), "ticket.fill")
        XCTAssertEqual(LedgerCategoryVisuals.symbol(icon: "other", type: .income, categoryName: "其他收入"), "banknote.fill")
        XCTAssertEqual(LedgerCategoryVisuals.symbol(icon: "food", type: .income, isRefund: true), "arrow.uturn.backward")
        XCTAssertEqual(LedgerCategoryVisuals.symbol(icon: "unknown", type: .income), "arrow.down.left")
        XCTAssertEqual(LedgerCategoryVisuals.symbol(icon: nil, type: .expense), "arrow.up.right")

        let palette = AppThemePreset.lime.palette(for: .light)
        _ = LedgerCategoryVisuals.color(hexInt: 0xFF5733, fallbackIndex: 0, palette: palette)
        _ = LedgerCategoryVisuals.color(hexInt: 0, fallbackIndex: 2, palette: palette)
        _ = LedgerCategoryVisuals.color(hexInt: -1, fallbackIndex: 1, palette: palette)
    }

    func testOtherIconPreservesGenericGridAndUsesCustomNameFallback() {
        let grid = "square.grid.2x2.fill"
        XCTAssertEqual(LedgerCategoryVisuals.symbol(icon: "other", type: .expense), grid)
        XCTAssertEqual(LedgerCategoryVisuals.symbol(icon: "other", type: .expense, categoryName: "其他"), grid)
        XCTAssertEqual(LedgerCategoryVisuals.symbol(icon: "other", type: .expense, categoryName: "  "), grid)

        let weekend = LedgerCategoryVisuals.symbol(icon: "other", type: .expense, categoryName: "周末")
        XCTAssertEqual(weekend, "camera.fill")
        XCTAssertEqual(weekend, LedgerCategoryVisuals.symbol(icon: nil, type: .expense, categoryName: "周末"))
        XCTAssertEqual(weekend, LedgerCategoryVisuals.symbol(icon: " OTHER ", type: .expense, categoryName: " 周末 "))
    }

    func testKeypadInputHandlesDigitsDecimalsOperatorsAndBackspace() {
        XCTAssertEqual(LedgerKeypadInput.apply(.decimal, to: ""), "0.")
        XCTAssertEqual(LedgerKeypadInput.apply(.digit(5), to: "0"), "5")
        XCTAssertEqual(LedgerKeypadInput.apply(.digit(5), to: "12.34"), "12.34")
        XCTAssertEqual(LedgerKeypadInput.apply(.decimal, to: "12.3"), "12.3")
        XCTAssertEqual(LedgerKeypadInput.apply(.plus, to: ""), "")
        XCTAssertEqual(LedgerKeypadInput.apply(.plus, to: "0"), "0")
        XCTAssertEqual(LedgerKeypadInput.apply(.minus, to: "0.00"), "0.00")
        XCTAssertEqual(LedgerKeypadInput.apply(.plus, to: "12."), "12+")
        XCTAssertEqual(LedgerKeypadInput.apply(.minus, to: "12+"), "12-")

        var text = "12.3"
        text = LedgerKeypadInput.apply(.plus, to: text)
        text = LedgerKeypadInput.apply(.digit(4), to: text)
        text = LedgerKeypadInput.apply(.decimal, to: text)
        text = LedgerKeypadInput.apply(.digit(5), to: text)
        XCTAssertEqual(text, "12.3+4.5")
        XCTAssertTrue(LedgerKeypadInput.needsEvaluation(text))
        XCTAssertFalse(LedgerKeypadInput.needsEvaluation("12.30"))

        XCTAssertEqual(LedgerKeypadInput.apply(.backspace, to: "12.3"), "12.")
        XCTAssertEqual(LedgerKeypadInput.apply(.backspace, to: ""), "")
        XCTAssertEqual(LedgerKeypadInput.apply(.clear, to: "99+1"), "")
    }

    @MainActor
    func testEditorModeSwitchingAndRefundTogglePrefillAndResetForNextEntry() {
        let store = LedgerTransactionEditorStore()
        XCTAssertEqual(store.editorMode, .expense)

        store.selectMode(.refund)
        XCTAssertEqual(store.editorMode, .refund)
        XCTAssertEqual(store.draft.type, .income)
        XCTAssertTrue(store.draft.isRefund)
        XCTAssertNil(store.draft.purpose)

        let source = makeExpense(id: "orig-1", amountCents: 20_000)
        store.toggleRefundSource(source)
        XCTAssertEqual(store.draft.refundLinkedTxIds, ["orig-1"])
        XCTAssertEqual(store.draft.note, "退款：测试消费")

        // Manual note is preserved when adding another linked bill.
        store.draft.note = "自定义备注"
        let source2 = makeExpense(id: "orig-2", amountCents: 5_000)
        store.toggleRefundSource(source2)
        XCTAssertEqual(store.draft.refundLinkedTxIds, ["orig-1", "orig-2"])
        XCTAssertEqual(store.draft.note, "自定义备注")

        // Reset for next entry clears amount/note/tags/links while keeping mode.
        store.draft.amount = "50.00"
        store.draft.tags = "回款"
        store.resetForNextEntry()
        XCTAssertEqual(store.editorMode, .refund)
        XCTAssertEqual(store.draft.amount, "")
        XCTAssertEqual(store.draft.note, "")
        XCTAssertEqual(store.draft.tags, "")
        XCTAssertEqual(store.draft.refundLinkedTxIds, [])

        // Switching away from refund and back restores the previously linked original IDs.
        store.toggleRefundSource(source)
        XCTAssertEqual(store.draft.refundLinkedTxIds, ["orig-1"])
        store.selectMode(.income)
        XCTAssertEqual(store.editorMode, .income)
        XCTAssertEqual(store.draft.type, .income)
        XCTAssertFalse(store.draft.isRefund)
        XCTAssertEqual(store.draft.refundLinkedTxIds, [])

        store.selectMode(.refund)
        XCTAssertEqual(store.editorMode, .refund)
        XCTAssertEqual(store.draft.refundLinkedTxIds, ["orig-1"])
    }

    @MainActor
    func testBookkeepingStyleStorePersistsAndRecoversFromInvalidRawValue() {
        let suiteName = "BookkeepingStyleTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = BookkeepingStyleStore(defaults: defaults)
        XCTAssertEqual(store.style, .keypad)

        store.style = .cardForm
        let restored = BookkeepingStyleStore(defaults: defaults)
        XCTAssertEqual(restored.style, .cardForm)
        XCTAssertEqual(restored.style.toggled, .keypad)

        defaults.set("corrupted-value", forKey: BookkeepingStyleStore.storageKey)
        let recovered = BookkeepingStyleStore(defaults: defaults)
        XCTAssertEqual(recovered.style, .keypad)
    }

    private func makeExpense(
        id: String,
        amountCents: Int64,
        refundedCents: Int64 = 0,
        refundDetails: [LedgerRefundDetail]? = nil
    ) -> LedgerTransaction {
        LedgerTransaction(
            id: id,
            type: .expense,
            amountCents: amountCents,
            categoryId: "cat-1",
            accountId: "acc-1",
            date: 1_700_000_000_000,
            note: "测试消费",
            tags: [],
            isRefund: false,
            fundPurpose: nil,
            fundIncomeAllocated: nil,
            refundSummary: refundedCents > 0
                ? LedgerRefundSummary(totalRefundCents: refundedCents, refundCount: refundDetails?.count ?? 1,
                                      hasSharedRefund: false, attributedRefundCents: refundedCents,
                                      remainingRefundableCents: max(0, amountCents - refundedCents))
                : nil,
            refundDetails: refundDetails,
            refundLinkedTxIds: nil,
            updatedAt: 1_700_000_000_000
        )
    }
}
