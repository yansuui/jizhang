import SwiftUI

/// Mode A: Youshu-inspired fast bookkeeping editor with a 4-column colorful category grid
/// (or inline pinned/recent refund sources) and a docked 4×4 calculator keypad.
@MainActor
struct LedgerKeypadTransactionEditor: View {
    @ObservedObject var store: LedgerTransactionEditorStore
    let api: APIClient
    let editing: Bool
    let blocked: Bool
    let categories: [LedgerCategory]
    let resolvedOriginals: [String: LedgerTransaction]
    let pinnedOriginals: [LedgerTransaction]
    let recentOriginals: [LedgerTransaction]
    let loadingRefundSources: Bool
    let quickAmountOptions: [RefundQuickAmountOption]
    let savedToastMessage: String?
    let isPinned: (String) -> Bool
    let onToggleRefundSource: (LedgerTransaction) -> Void
    let onRemoveSelectedRefundId: (String) -> Void
    let onTogglePin: (String) -> Void
    let onOpenRefundPicker: () -> Void
    let onOpenTemplates: () -> Void
    let onOpenTags: () -> Void
    let onOpenDateTime: () -> Void
    let onToggleStyle: () -> Void
    let onSave: (_ continueRecording: Bool) -> Void
    let onDismiss: () -> Void
    let onFinishReconciliation: () -> Void
    let onReviewConflict: () -> Void

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var noteFocused: Bool
    @State private var keypadTapCount = 0

    private var modeBinding: Binding<LedgerEditorMode> {
        Binding(
            get: { store.editorMode },
            set: { store.selectMode($0) }
        )
    }

    private var amountAccentColor: Color {
        let palette = preset.palette(for: colorScheme)
        let tint = store.editorMode == .expense ? palette.expenseTint : palette.incomeTint
        return palette.readableTint(tint, on: palette.cardSurface, minimumContrast: 4.5)
    }

    private var selectedAccountTitle: String {
        if let account = store.metadata.accounts.first(where: { $0.id == store.draft.accountId }) {
            return account.name
        }
        if !store.ready && store.conflictSource == nil { return "账户读取中…" }
        if store.draft.accountId.isEmpty { return "选择账户" }
        return editing ? "原账户(停用)" : "重选账户"
    }

    private var selectedCategoryTitle: String {
        if let category = categories.first(where: { $0.id == store.draft.categoryId }) {
            return category.name
        }
        if !store.ready && store.conflictSource == nil { return "分类读取中…" }
        return store.draft.categoryId.isEmpty ? "选择分类" : "原分类(停用)"
    }

    private var shortDateLabel: String {
        LedgerBillDates.detailDate(LedgerBillDates.milliseconds(store.draft.date))
    }

    private var tagCount: Int {
        LedgerBillTagSelection.names(in: store.draft.tags).count
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(spacing: 0) {
            topHeader(palette: palette)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LedgerDraftActions(api: api, store: store) {
                        noteFocused = false
                        onOpenTemplates()
                    }
                    if store.editorMode == .refund {
                        LedgerRefundInlineSection(
                            metadata: store.metadata,
                            selectedIds: store.draft.refundLinkedTxIds,
                            resolvedById: resolvedOriginals,
                            pinnedOriginals: pinnedOriginals,
                            recentOriginals: recentOriginals,
                            loadingSources: loadingRefundSources,
                            isPinned: isPinned,
                            onToggleSource: onToggleRefundSource,
                            onRemoveSelectedId: onRemoveSelectedRefundId,
                            onTogglePin: onTogglePin,
                            onBrowseAll: onOpenRefundPicker
                        )
                        Text("退款单独计入收入，原支出金额不会被改写；保存后由服务端自动按当前比例做四用途分配。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            LedgerCategoryGrid(
                                categories: categories,
                                billKind: store.draft.type,
                                isRefund: false,
                                selectedId: $store.draft.categoryId,
                                metadataReady: store.ready || store.conflictSource != nil
                            )
                        }
                        .padding(14)
                        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
                        )

                        Text(store.draft.purposeHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(blocked)

        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                LedgerEditorStatusBanners(store: store, api: api, onFinish: onFinishReconciliation,
                                          onReviewConflict: onReviewConflict, savedToastMessage: savedToastMessage)
                dockedKeypadDeck(palette: palette)
            }
        }
        .background(palette.canvas.ignoresSafeArea())
        .tint(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
        .animation(AppMotion.resolveMotion(AppMotion.snappy, reduceMotion: reduceMotion), value: noteFocused)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.5), trigger: keypadTapCount)
    }

    private func topHeader(palette: AppThemePalette) -> some View {
        HStack(spacing: 10) {
            Button(store.awaitingReconciliation ? "暂时关闭" : "取消") {
                onDismiss()
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .disabled(store.saving)
            .frame(minWidth: 48, minHeight: 44, alignment: .leading)

            Spacer(minLength: 4)

            SlidingFilterBar(
                options: store.availableModes.map { SlidingFilterOption(value: $0, title: $0.title) },
                selection: modeBinding,
                style: .blackPill,
                scrollable: false
            )
            .frame(maxWidth: 230)
            .disabled(blocked)

            Spacer(minLength: 4)

            Button(action: onToggleStyle) {
                Image(systemName: "rectangle.grid.1x2")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.readableTint(palette.accent, on: palette.accentSoft, minimumContrast: 4.5))
                    .frame(width: 44, height: 44)
                    .background(palette.accentSoft, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换为卡片表单模式")
            .disabled(store.saving)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private func dockedKeypadDeck(palette: AppThemePalette) -> some View {
        let deckShape = UnevenRoundedRectangle(
            topLeadingRadius: 24,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 24,
            style: .continuous
        )
        return VStack(spacing: 8) {
            // An independent full-width expression row keeps the newest typed digits visible.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("¥")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(amountAccentColor)
                Text(store.draft.amount.isEmpty ? "0.00" : store.draft.amount)
                    .font(.system(size: noteFocused ? 24 : 28, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(store.draft.amount.isEmpty ? Color.secondary : amountAccentColor)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityLabel("当前金额 \(store.draft.amount.isEmpty ? "0" : store.draft.amount) 元")
                Button { applyKey(.clear) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.95, haptic: false))
                .disabled(store.isSalaryCorrection || store.draft.amount.isEmpty)
                .accessibilityLabel("清空金额")
                .accessibilityIdentifier("ledger.editor.clearAmount")
            }
            if !noteFocused, store.error == nil, let total = LedgerAmountExpression.totalText(store.draft.amount) {
                Text("= " + total)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            HStack(spacing: 6) {
                Image(systemName: "pencil.line")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("写点备注…", text: $store.draft.note)
                    .font(.subheadline)
                    .focused($noteFocused)
                    .submitLabel(.done)
                    .onSubmit { noteFocused = false }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if noteFocused {
                // Keep save/next-entry above the system keyboard, not hidden with the keypad.
                // This is the single visible Done affordance; no duplicate keyboard toolbar.
                HStack(spacing: 8) {
                    Button("完成") { noteFocused = false }
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 44, minHeight: 44)
                        .buttonStyle(.jizhangSecondaryCompact)
                        .accessibilityLabel("完成备注，收起键盘")
                    if !editing {
                        secondaryActionKey("再记一笔", palette: palette) {
                            noteFocused = false
                            onSave(true)
                        }
                    }
                    saveKey(palette: palette)
                }
                .transition(.opacity)
            } else {
                if !store.isSalaryCorrection && store.editorMode == .refund && !quickAmountOptions.isEmpty && store.error == nil {
                    LedgerRefundQuickAmountBar(options: quickAmountOptions, currentAmountText: store.draft.amount) { option in
                        store.setAmount(cents: option.cents)
                    }
                }
                if store.ready && !store.awaitingReconciliation {
                    metadataPillStrip(palette: palette)
                    if store.isSalaryCorrection { saveKey(palette: palette) }
                    else {
                        calculatorGrid(palette: palette)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background {
            // Extend only the background into the home-indicator region, not the controls.
            // No all-edge outline: a bottom stroke made the safe-area gap more conspicuous.
            palette.cardSurface
                .clipShape(deckShape)
                .ignoresSafeArea(.container, edges: .bottom)
        }
        .shadow(color: .black.opacity(palette.isDark ? 0.34 : 0.08), radius: 18, y: -4)
        .disabled(blocked)
        .accessibilityIdentifier("ledger.editor.keypadDock")
    }

    private func metadataPillStrip(palette: AppThemePalette) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(store.metadata.accounts) { account in
                        Button {
                            store.selectAccount(account.id)
                        } label: {
                            if store.draft.accountId == account.id {
                                Label(account.name, systemImage: "checkmark")
                            } else {
                                Text(account.name)
                            }
                        }
                    }
                } label: {
                    metadataPill(
                        title: selectedAccountTitle,
                        symbol: "creditcard.fill",
                        highlighted: !store.draft.accountId.isEmpty,
                        palette: palette
                    )
                }

                .disabled(store.isSalaryCorrection)

                Button(action: onOpenDateTime) {
                    metadataPill(title: shortDateLabel, symbol: "calendar", highlighted: false, palette: palette)
                }
                .buttonStyle(.plain)
                .disabled(store.isSalaryCorrection)

                if !store.draft.isRefund && !store.isSalaryCorrection {
                    Menu {
                        Button("不指定") { store.draft.purpose = nil }
                        ForEach(LedgerPurpose.allCases) { purpose in
                            Button {
                                store.draft.purpose = purpose
                            } label: {
                                if store.draft.purpose == purpose {
                                    Label(purpose.title, systemImage: "checkmark")
                                } else {
                                    Label(purpose.title, systemImage: purpose.symbol)
                                }
                            }
                        }
                    } label: {
                        metadataPill(
                            title: store.draft.purpose?.title ?? "资金用途",
                            symbol: store.draft.purpose?.symbol ?? "chart.pie",
                            highlighted: store.draft.purpose != nil,
                            palette: palette
                        )
                    }
                }

                Button(action: onOpenTags) {
                    metadataPill(
                        title: tagCount > 0 ? "标签 (\(tagCount))" : "标签",
                        symbol: "tag.fill",
                        highlighted: tagCount > 0,
                        palette: palette
                    )
                }
                .buttonStyle(.plain)

                if store.editorMode == .refund {
                    Menu {
                        ForEach(categories) { category in
                            Button {
                                store.draft.categoryId = category.id
                            } label: {
                                if store.draft.categoryId == category.id {
                                    Label(category.name, systemImage: "checkmark")
                                } else {
                                    Text(category.name)
                                }
                            }
                        }
                    } label: {
                        metadataPill(
                            title: selectedCategoryTitle,
                            symbol: "square.grid.2x2",
                            highlighted: false,
                            palette: palette
                        )
                    }
                }
            }
        }
        .frame(height: 44)
    }

    private func metadataPill(
        title: String,
        symbol: String,
        highlighted: Bool,
        palette: AppThemePalette
    ) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.caption2.weight(.semibold))
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(highlighted ? palette.readableTint(palette.accent, on: palette.accentSoft, minimumContrast: 4.5) : .primary)
        .padding(.horizontal, 11)
        .frame(minHeight: 44)
        .background(
            highlighted ? palette.accentSoft : palette.elevatedRow,
            in: Capsule()
        )
    }

    private func calculatorGrid(palette: AppThemePalette) -> some View {
        let needsEval = LedgerKeypadInput.needsEvaluation(store.draft.amount)
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                digitKey(7, palette: palette)
                digitKey(8, palette: palette)
                digitKey(9, palette: palette)
                backspaceKey(palette: palette)
            }
            HStack(spacing: 8) {
                digitKey(4, palette: palette)
                digitKey(5, palette: palette)
                digitKey(6, palette: palette)
                operatorKey("+", key: .plus, label: "加", palette: palette)
            }
            HStack(spacing: 8) {
                digitKey(1, palette: palette)
                digitKey(2, palette: palette)
                digitKey(3, palette: palette)
                operatorKey("−", key: .minus, label: "减", palette: palette)
            }
            HStack(spacing: 8) {
                textKey(".", label: "小数点", palette: palette) {
                    applyKey(.decimal)
                }
                digitKey(0, palette: palette)
                if editing {
                    secondaryActionKey("清空", palette: palette) {
                        applyKey(.clear)
                    }
                } else {
                    secondaryActionKey("再记一笔", palette: palette) {
                        onSave(true)
                    }
                }
                primaryCommitKey(needsEval: needsEval, palette: palette)
            }
        }
    }

    private func digitKey(_ number: Int, palette: AppThemePalette) -> some View {
        textKey(String(number), label: String(number), palette: palette) {
            applyKey(.digit(number))
        }
    }

    private func textKey(
        _ title: String,
        label: String,
        palette: AppThemePalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.95, haptic: false))
        .accessibilityLabel(label)
    }

    private func operatorKey(
        _ title: String,
        key: LedgerKeypadKey,
        label: String,
        palette: AppThemePalette
    ) -> some View {
        Button {
            applyKey(key)
        } label: {
            Text(title)
                .font(.system(.title3, design: .rounded).weight(.bold))
                .foregroundStyle(palette.readableTint(palette.accent, on: palette.accentSoft, minimumContrast: 4.5))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.95, haptic: false))
        .accessibilityLabel(label)
    }

    private func backspaceKey(palette: AppThemePalette) -> some View {
        Button {
            applyKey(.backspace)
        } label: {
            Image(systemName: "delete.left.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.95, haptic: false))
        .accessibilityLabel("退格")
    }

    private func secondaryActionKey(
        _ title: String,
        palette: AppThemePalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.95, haptic: false))
    }

    private func primaryCommitKey(needsEval: Bool, palette: AppThemePalette) -> some View {
        Button {
            if needsEval {
                if store.commitAmountExpression() { keypadTapCount &+= 1 }
            } else {
                onSave(false)
            }
        } label: {
            Group {
                if store.saving {
                    ProgressView().tint(palette.pillActiveForeground)
                } else {
                    Text(needsEval ? "=" : (store.localSaveTitle ?? (editing ? "保存修改" : "保存")))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.pillActiveForeground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(palette.pillActiveBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.95, haptic: false))
        .disabled(blocked)
    }

    private func saveKey(palette: AppThemePalette) -> some View {
        Button {
            noteFocused = false
            onSave(false)
        } label: {
            HStack(spacing: 6) {
                if store.saving { ProgressView().tint(palette.pillActiveForeground) }
                Text(store.localSaveTitle ?? (editing ? "保存修改" : "保存"))
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(palette.pillActiveForeground)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(palette.pillActiveBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.95, haptic: false))
        .disabled(blocked)
        .accessibilityIdentifier("ledger.editor.save")
    }

    private func applyKey(_ key: LedgerKeypadKey) {
        if store.applyKeypad(key) { keypadTapCount &+= 1 }
    }

}
