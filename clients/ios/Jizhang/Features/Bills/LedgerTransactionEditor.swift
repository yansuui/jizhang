import SwiftUI

/// Coordinator shell for recording and editing transactions. Owns the single source of truth
/// (`LedgerTransactionEditorStore`, `RefundSourcePinStore`, active modal sheet) so switching
/// between Mode A (Keypad) and Mode B (Card Form) never drops draft edits or pending operations.
@MainActor struct LedgerTransactionEditor: View {
    let api: APIClient
    let onSaved: () -> Void
    private let editing: Bool
    private let initialRefundSource: LedgerTransaction?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangAccountScope) private var accountScope
    @StateObject private var store: LedgerTransactionEditorStore
    @ObservedObject private var styleStore = BookkeepingStyleStore.shared
    @ObservedObject private var pinStore = RefundSourcePinStore.shared

    @State private var activeSheet: EditorSheet?
    @State private var resolvedOriginals: [String: LedgerTransaction]
    @State private var pinnedOriginals: [LedgerTransaction] = []
    @State private var recentOriginals: [LedgerTransaction] = []
    @State private var loadingRefundSources = false
    @State private var savedToastMessage: String?
    @State private var toastTask: Task<Void, Never>?

    /// One sheet binding for the whole editor: stacking a second `.sheet` on the same presenter
    /// is what silently drops a presentation on iOS.
    private enum EditorSheet: String, Identifiable {
        case tags, refundSources, dateTime
        var id: String { rawValue }
    }

    init(api: APIClient, transaction: LedgerTransaction? = nil, refundOf: LedgerTransaction? = nil, onSaved: @escaping () -> Void) {
        self.api = api
        self.onSaved = onSaved
        self.editing = transaction != nil
        self.initialRefundSource = refundOf
        _store = StateObject(wrappedValue: LedgerTransactionEditorStore(transaction: transaction, refundOf: refundOf))
        _resolvedOriginals = State(initialValue: refundOf.map { [$0.id: $0] } ?? [:])
    }

    private var categories: [LedgerCategory] {
        store.metadata.categories.filter { $0.type == store.draft.type.rawValue }
    }

    private var blocked: Bool {
        store.loading || store.saving || store.awaitingReconciliation || !store.ready
    }

    private var selectedOriginals: [LedgerTransaction] {
        store.draft.refundLinkedTxIds.compactMap { resolvedOriginals[$0] }
    }

    private var quickAmountOptions: [RefundQuickAmountOption] {
        guard store.editorMode == .refund else { return [] }
        return RefundQuickAmountCalculator.options(for: selectedOriginals)
    }

    private var pinHydrationKey: String {
        "\(store.editorMode.rawValue)|\(pinStore.version)"
    }

    private var selectedHydrationKey: String {
        "\(store.editorMode.rawValue)|\(store.draft.refundLinkedTxIds.joined(separator: ","))"
    }

    var body: some View {
        Group {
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
                    onToggleRefundSource: { tx in
                        resolvedOriginals[tx.id] = tx
                        store.toggleRefundSource(tx)
                    },
                    onRemoveSelectedRefundId: { id in
                        store.draft.refundLinkedTxIds.removeAll { $0 == id }
                    },
                    onTogglePin: { id in
                        pinStore.togglePin(id, scope: accountScope)
                    },
                    onOpenRefundPicker: { activeSheet = .refundSources },
                    onOpenTags: { activeSheet = .tags },
                    onOpenDateTime: { activeSheet = .dateTime },
                    onToggleStyle: { styleStore.style = .cardForm },
                    onSave: { continueRecording in save(continueRecording: continueRecording) },
                    onDismiss: { dismiss() },
                    onFinishReconciliation: { finish() }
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
                    isPinned: { pinStore.isPinned($0, scope: accountScope) },
                    onToggleRefundSource: { tx in
                        resolvedOriginals[tx.id] = tx
                        store.toggleRefundSource(tx)
                    },
                    onRemoveSelectedRefundId: { id in
                        store.draft.refundLinkedTxIds.removeAll { $0 == id }
                    },
                    onTogglePin: { id in
                        pinStore.togglePin(id, scope: accountScope)
                    },
                    onOpenRefundPicker: { activeSheet = .refundSources },
                    onOpenTags: { activeSheet = .tags },
                    onToggleStyle: { styleStore.style = .keypad },
                    onSave: { continueRecording in save(continueRecording: continueRecording) },
                    onDismiss: { dismiss() },
                    onFinishReconciliation: { finish() }
                )
            }
        }
        .interactiveDismissDisabled(store.saving || store.awaitingReconciliation)
        .onDisappear { toastTask?.cancel() }
        .task {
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
            case .refundSources:
                LedgerRefundSourcePicker(
                    api: api,
                    metadata: store.metadata,
                    selectedIds: $store.draft.refundLinkedTxIds,
                    suggestedAmountCents: try? LedgerAmountExpression.cents(store.draft.amount),
                    onResolvedTransactions: { items in
                        for item in items {
                            // Never let a list-endpoint DTO (refundDetails == nil) clobber an
                            // already-hydrated single-transaction detail containing refundDetails.
                            if resolvedOriginals[item.id]?.refundDetails == nil || item.refundDetails != nil {
                                resolvedOriginals[item.id] = item
                            }
                        }
                    }
                )
            }
        }
    }

    private func hydratePinnedAndRecentSources() async {
        let pinnedIds = pinStore.pinnedIds(scope: accountScope)
        let recentIds = pinStore.recentIds(scope: accountScope)
        let ids = pinnedIds + recentIds
        guard !ids.isEmpty else {
            pinnedOriginals = []
            recentOriginals = []
            return
        }

        loadingRefundSources = true
        defer { loadingRefundSources = false }

        let loaded = await RefundSourceDetailLoader.load(
            ids: ids,
            api: api,
            pinStore: pinStore,
            scope: accountScope
        )
        guard !Task.isCancelled else { return }

        var byId = resolvedOriginals
        for item in loaded {
            byId[item.id] = item
        }
        resolvedOriginals = byId

        let livePinned = pinStore.pinnedIds(scope: accountScope)
        let liveRecent = pinStore.recentIds(scope: accountScope)
        pinnedOriginals = livePinned.compactMap { byId[$0] }
        recentOriginals = liveRecent.compactMap { byId[$0] }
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
        for item in loaded {
            resolvedOriginals[item.id] = item
        }
    }

    private func save(continueRecording: Bool) {
        let linkedIdsSnapshot = store.draft.isRefund ? store.draft.refundLinkedTxIds : []
        Task {
            if await store.save(api: api) {
                if !linkedIdsSnapshot.isEmpty {
                    pinStore.recordRecent(linkedIdsSnapshot, scope: accountScope)
                }
                if continueRecording && !editing {
                    store.resetForNextEntry()
                    toastTask?.cancel()
                    withAnimation(.easeOut(duration: 0.2)) {
                        savedToastMessage = "已保存，继续记下一笔"
                    }
                    toastTask = Task {
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeOut(duration: 0.25)) {
                            savedToastMessage = nil
                        }
                    }
                } else {
                    finish()
                }
            }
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
