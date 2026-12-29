import SwiftUI
import UIKit

/// Coordinator shell for recording and editing transactions. Owns the single source of truth
/// (`LedgerTransactionEditorStore`, `RefundSourcePinStore`, active modal sheet) so switching
/// between Mode A (Keypad) and Mode B (Card Form) never drops draft edits or pending operations.
@MainActor struct LedgerTransactionEditor: View {
    let api: APIClient
    let onSaved: () -> Void
    private let editing: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangAccountScope) private var accountScope
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var store: LedgerTransactionEditorStore
    @ObservedObject private var styleStore = BookkeepingStyleStore.shared
    @ObservedObject private var pinStore = RefundSourcePinStore.shared

    @State private var activeSheet: EditorSheet?
    @State private var showingExitConfirmation = false
    @State private var saveActionInFlight = false
    @State private var didStartInitialLoad = false
    @State private var resolvedOriginals: [String: LedgerTransaction]
    @State private var pinnedOriginals: [LedgerTransaction] = []
    @State private var recentOriginals: [LedgerTransaction] = []
    @State private var loadingRefundSources = false
    @State private var savedToastMessage: String?
    @State private var toastTask: Task<Void, Never>?

    /// One sheet binding for the whole editor: stacking a second `.sheet` on the same presenter
    /// is what silently drops a presentation on iOS.
    private enum EditorSheet: String, Identifiable {
        case tags, refundSources, dateTime, conflict
        var id: String { rawValue }
    }

    init(api: APIClient, transaction: LedgerTransaction? = nil, refundOf: LedgerTransaction? = nil,
         initialType: LedgerBillKind = .expense, correctingSalary: LedgerSalaryDetail? = nil, onSaved: @escaping () -> Void) {
        self.api = api
        self.onSaved = onSaved
        self.editing = transaction != nil || correctingSalary != nil
        _store = StateObject(wrappedValue: LedgerTransactionEditorStore(transaction: transaction, refundOf: refundOf,
            initialType: initialType, correctingSalary: correctingSalary))
        _resolvedOriginals = State(initialValue: refundOf.map { [$0.id: $0] } ?? [:])
    }

    private var categories: [LedgerCategory] {
        store.metadata.categories.filter { $0.type == store.draft.type.rawValue &&
            (!store.isSalaryCorrection || ($0.id != "builtin-income-salary" && $0.name.trimmingCharacters(in: .whitespacesAndNewlines) != "工资")) }
    }

    private var blocked: Bool {
        saveActionInFlight || store.loading || store.saving || store.awaitingReconciliation || !store.ready
    }

    private var quickAmountOptions: [RefundQuickAmountOption] {
        guard !store.isSalaryCorrection, store.editorMode == .refund else { return [] }
        let ids = store.draft.refundLinkedTxIds
        let originals = ids.compactMap { resolvedOriginals[$0] }
        guard originals.count == ids.count else { return [] }
        return RefundQuickAmountCalculator.options(for: originals)
    }

    private var pinHydrationKey: String {
        "\(accountScope)|\(store.editorMode.rawValue)|\(pinStore.version)"
    }

    private var selectedHydrationKey: String {
        "\(accountScope)|\(store.editorMode.rawValue)|\(store.draft.refundLinkedTxIds.joined(separator: ","))"
    }

    var body: some View {
        // Keep lifecycle modifiers on a stable container, not Group's changing child. Otherwise
        // switching style can rerun the initial load and overwrite an edited transaction draft.
        ZStack {
            switch styleStore.style {
            case .keypad:
                LedgerKeypadTransactionEditor(
                    store: store,
                    api: api,
                    editing: editing,
                    blocked: blocked,
                    categories: categories,
                    resolvedOriginals: resolvedOriginals,
                    pinnedOriginals: pinnedOriginals,
                    recentOriginals: recentOriginals,
                    loadingRefundSources: loadingRefundSources,
                    quickAmountOptions: quickAmountOptions,
                    savedToastMessage: savedToastMessage,
                    isPinned: { pinStore.isPinned($0, scope: accountScope) },
                    onToggleRefundSource: toggleRefundSource,
                    onRemoveSelectedRefundId: { store.removeRefundSource(id: $0) },
                    onTogglePin: togglePin,
                    onOpenRefundPicker: { activeSheet = .refundSources },
                    onOpenTags: { activeSheet = .tags },
                    onOpenDateTime: { if !store.isSalaryCorrection { activeSheet = .dateTime } },
                    onToggleStyle: { styleStore.style = .cardForm },
                    onSave: { continueRecording in save(continueRecording: continueRecording) },
                    onDismiss: requestDismiss,
                    onFinishReconciliation: { finish() },
                    onReviewConflict: { activeSheet = .conflict }
                )

            case .cardForm:
                LedgerCardFormTransactionEditor(
                    store: store,
                    api: api,
                    editing: editing,
                    blocked: blocked,
                    categories: categories,
                    resolvedOriginals: resolvedOriginals,
                    pinnedOriginals: pinnedOriginals,
                    recentOriginals: recentOriginals,
                    loadingRefundSources: loadingRefundSources,
                    quickAmountOptions: quickAmountOptions,
                    savedToastMessage: savedToastMessage,
                    isPinned: { pinStore.isPinned($0, scope: accountScope) },
                    onToggleRefundSource: toggleRefundSource,
                    onRemoveSelectedRefundId: { store.removeRefundSource(id: $0) },
                    onTogglePin: togglePin,
                    onOpenRefundPicker: { activeSheet = .refundSources },
                    onOpenTags: { activeSheet = .tags },
                    onOpenDateTime: { if !store.isSalaryCorrection { activeSheet = .dateTime } },
                    onToggleStyle: { styleStore.style = .keypad },
                    onSave: { continueRecording in save(continueRecording: continueRecording) },
                    onDismiss: requestDismiss,
                    onFinishReconciliation: { finish() },
                    onReviewConflict: { activeSheet = .conflict }
                )
            }
        }
        .safeAreaInset(edge: .top) {
            if store.isSalaryCorrection {
                Text("更正工资类型：请选择普通收入分类，或切到退款并关联原支出。保留原金额、日期、账户和已确认分配。")
                    .font(.footnote).padding(12).background(.regularMaterial)
            }
        }
        .interactiveDismissDisabled(saveActionInFlight || store.exitDisposition != .allow)
        .background {
            LedgerEditorDismissalObserver(disabled: saveActionInFlight || store.exitDisposition != .allow, onAttempt: requestDismiss)
                .allowsHitTesting(false)
        }
        .confirmationDialog(store.awaitingReconciliation ? "关闭并保留待核对提交？" : "放弃尚未保存的修改？",
                            isPresented: $showingExitConfirmation, titleVisibility: .visible) {
            if store.awaitingReconciliation {
                Button("关闭并保留提交") {
                    guard !saveActionInFlight, !store.saving else { return }
                    dismiss()
                }
            } else {
                Button("放弃修改", role: .destructive) {
                    guard !saveActionInFlight, !store.saving, !store.awaitingReconciliation else { return }
                    dismiss()
                }
            }
            Button(store.awaitingReconciliation ? "继续核对" : "继续编辑", role: .cancel) {}
        } message: {
            Text(store.awaitingReconciliation
                 ? "原草稿和提交编号不会丢失。重新打开记账入口后仍需先核对，避免重复记账。"
                 : "金额、备注及关联原支出等未保存内容将丢失。切换记账风格不会丢失这些内容。")
        }
        .onDisappear { toastTask?.cancel(); savedToastMessage = nil }
        .task {
            guard !didStartInitialLoad else { return }
            didStartInitialLoad = true
            await store.load(api: api)
        }
        .task(id: pinHydrationKey) {
            guard store.editorMode == .refund else { return }
            await hydratePinnedAndRecentSources()
        }
        .task(id: selectedHydrationKey) {
            guard store.editorMode == .refund else { return }
            await hydrateMissingSelectedSources()
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .tags:
                LedgerEditorTagPickerSheet(api: api, tagsText: $store.draft.tags)
            case .dateTime:
                LedgerEditorDateTimeSheet(date: $store.draft.date)
            case .conflict:
                if let latest = store.conflictSource {
                    LedgerEditorConflictSheet(transaction: latest, metadata: store.metadata)
                }
            case .refundSources:
                LedgerRefundSourcePicker(
                    api: api,
                    metadata: store.metadata,
                    selectedIds: store.draft.refundLinkedTxIds,
                    onToggleSource: toggleRefundSource,
                    onClearSelection: { store.clearRefundSources() },
                    suggestedAmountCents: try? LedgerAmountExpression.cents(store.draft.amount),
                    initialResolved: resolvedOriginals,
                    onResolvedTransactions: remember
                )
            }
        }
    }

    private func remember(_ items: [LedgerTransaction]) {
        for item in items {
            resolvedOriginals[item.id] = item.refundSource(replacing: resolvedOriginals[item.id])
        }
        updateLocalSourceGroups()
    }

    private func toggleRefundSource(_ transaction: LedgerTransaction) {
        remember([transaction])
        store.toggleRefundSource(transaction)
    }

    private func togglePin(_ id: String) {
        pinStore.togglePin(id, scope: accountScope)
        updateLocalSourceGroups()
    }

    private func updateLocalSourceGroups() {
        pinnedOriginals = LedgerRefundSourceRows.unique(pinStore.pinnedIds(scope: accountScope).compactMap { resolvedOriginals[$0] })
        recentOriginals = LedgerRefundSourceRows.unique(pinStore.recentIds(scope: accountScope).compactMap { resolvedOriginals[$0] },
                                                       excluding: Set(pinnedOriginals.map(\.id)))
    }

    private func hydratePinnedAndRecentSources() async {
        let ids = pinStore.pinnedIds(scope: accountScope) + pinStore.recentIds(scope: accountScope)
        updateLocalSourceGroups()
        // Pin/unpin is a local regroup of already fetched rows. Fetch only genuinely unknown
        // details, never reload all pins, recents or the paged API for a pin version change.
        let missing = ids.filter { id in
            guard let transaction = resolvedOriginals[id] else { return true }
            return transaction.type != .expense || transaction.isRefund
        }
        guard !missing.isEmpty else { return }
        loadingRefundSources = true
        defer { loadingRefundSources = false }
        let loaded = await RefundSourceDetailLoader.load(ids: missing, api: api, pinStore: pinStore, scope: accountScope)
        guard !Task.isCancelled else { return }
        remember(loaded)
    }

    /// Fetches full details (`refundDetails` for「上次」quick amount) only for selected original
    /// expenses that are not yet hydrated with `refundDetails`.
    private func hydrateMissingSelectedSources() async {
        let missingIds = store.draft.refundLinkedTxIds.filter { id in
            resolvedOriginals[id]?.refundDetails == nil
        }
        guard !missingIds.isEmpty else { return }

        let loaded = await RefundSourceDetailLoader.load(
            ids: missingIds,
            api: api,
            pinStore: pinStore,
            scope: accountScope
        )
        guard !Task.isCancelled else { return }
        remember(loaded)
    }

    private func requestDismiss() {
        guard !saveActionInFlight else { return }
        switch store.exitDisposition {
        case .blocked: return
        case .allow: dismiss()
        case .confirmDiscard, .retainSubmission: showingExitConfirmation = true
        }
    }

    private func save(continueRecording: Bool) {
        guard !blocked else { return }
        saveActionInFlight = true
        let linkedIdsSnapshot = store.draft.isRefund ? store.draft.refundLinkedTxIds : []
        Task {
            defer { saveActionInFlight = false }
            let continuing = continueRecording && !editing
            let saved: Bool
            if continuing {
                saved = await store.saveAndResetForNextEntry(api: api)
            } else {
                saved = await store.save(api: api)
            }
            guard saved else { return }
            if !linkedIdsSnapshot.isEmpty {
                if continuing {
                    // The new refund changes each linked bill's last/remaining amounts. Drop
                    // those snapshots before the pin-store version triggers the next fetch.
                    for id in linkedIdsSnapshot { resolvedOriginals[id] = nil }
                    updateLocalSourceGroups()
                }
                pinStore.recordRecent(linkedIdsSnapshot, scope: accountScope)
            }
            if continuing {
                toastTask?.cancel()
                withAnimation(AppMotion.resolve(.easeOut(duration: 0.2), reduceMotion: reduceMotion)) {
                    savedToastMessage = "已保存，继续记下一笔"
                }
                toastTask = Task {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    withAnimation(AppMotion.resolve(.easeOut(duration: 0.25), reduceMotion: reduceMotion)) {
                        savedToastMessage = nil
                    }
                }
            } else { finish() }
        }
    }

    private func finish() {
        onSaved()
        dismiss()
    }
}

/// Preserve manually entered tags while allowing a catalog label to be toggled.
enum LedgerBillTagSelection {
    static func names(in text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func toggling(_ name: String, in text: String) -> String {
        var values = names(in: text)
        if values.contains(name) { values.removeAll { $0 == name } }
        else { values.append(name) }
        return values.joined(separator: "，")
    }
}


/// SwiftUI's interactiveDismissDisabled has no attempted-dismiss callback. Observe the native
/// presentation so swipe-to-dismiss follows the same confirmation path as the close button.
@MainActor
private struct LedgerEditorDismissalObserver: UIViewControllerRepresentable {
    let disabled: Bool
    let onAttempt: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(disabled: disabled, onAttempt: onAttempt) }

    func makeUIViewController(context: Context) -> ObserverController {
        let controller = ObserverController()
        controller.install = { [weak controller, weak coordinator = context.coordinator] in
            guard let controller, let coordinator else { return }
            coordinator.attach(from: controller)
        }
        return controller
    }

    func updateUIViewController(_ controller: ObserverController, context: Context) {
        context.coordinator.disabled = disabled
        context.coordinator.onAttempt = onAttempt
        // Updating SwiftUI's hierarchy and presentation delegate happens after this update.
        DispatchQueue.main.async { controller.install?() }
    }

    static func dismantleUIViewController(_ controller: ObserverController, coordinator: Coordinator) {
        controller.install = nil
        coordinator.detach()
    }

    final class ObserverController: UIViewController {
        var install: (() -> Void)?
        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            install?()
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            install?()
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            install?()
        }
    }

    final class Coordinator: NSObject, UIAdaptivePresentationControllerDelegate {
        var disabled: Bool
        var onAttempt: () -> Void
        private weak var presentation: UIPresentationController?
        private weak var previousDelegate: UIAdaptivePresentationControllerDelegate?

        init(disabled: Bool, onAttempt: @escaping () -> Void) {
            self.disabled = disabled
            self.onAttempt = onAttempt
        }

        func attach(from controller: UIViewController) {
            var ancestor: UIViewController? = controller.parent
            var candidate: UIPresentationController?
            while let current = ancestor {
                if current.presentingViewController != nil, let native = current.presentationController {
                    candidate = native
                }
                ancestor = current.parent
            }
            guard let candidate else { return }
            if presentation !== candidate { detach(); presentation = candidate }
            if candidate.delegate !== self {
                previousDelegate = candidate.delegate
                candidate.delegate = self
            }
        }

        func detach() {
            if presentation?.delegate === self { presentation?.delegate = previousDelegate }
            presentation = nil
            previousDelegate = nil
        }

        func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
            !disabled && (previousDelegate?.presentationControllerShouldDismiss?(presentationController) ?? true)
        }

        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
            onAttempt()
        }

        func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
            previousDelegate?.presentationControllerWillDismiss?(presentationController)
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            previousDelegate?.presentationControllerDidDismiss?(presentationController)
        }
    }
}
