import SwiftUI

/// Mode B: Youshu rounded card form editor using the native system decimal keyboard.
/// No awkward in-card +/- buttons; optional lightweight `+` / `−` / `=` helpers live in the
/// system keyboard accessory bar alongside「收起键盘」.
@MainActor
struct LedgerCardFormTransactionEditor: View {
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
    @FocusState private var focusedField: FormField?

    private enum FormField: Hashable {
        case amount, note, tags
    }

    private var modeBinding: Binding<LedgerEditorMode> {
        Binding(
            get: { store.editorMode },
            set: { store.selectMode($0) }
        )
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SlidingFilterBar(
                        options: store.availableModes.map { SlidingFilterOption(value: $0, title: $0.title) },
                        selection: modeBinding,
                        style: .blackPill,
                        scrollable: false
                    )
                    amountHeroCard(palette: palette)
                    LedgerDraftActions(api: api, store: store) {
                        focusedField = nil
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
                    }
                    categoryCard(palette: palette)
                    detailsCard(palette: palette)
                    noteAndTagsCard(palette: palette)
                }
                .disabled(blocked)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .background(palette.canvas)
            .jizhangSoftScrollEdge()
            .jizhangDecimalKeyboardToolbar()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    LedgerEditorStatusBanners(store: store, api: api, onFinish: onFinishReconciliation,
                                              onReviewConflict: onReviewConflict, savedToastMessage: savedToastMessage)
                    saveActions(palette: palette)
                }
            }
            .navigationTitle(editing ? "编辑账单" : (store.editorMode == .refund ? "记录退款" : "记一笔"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(store.awaitingReconciliation ? "暂时关闭" : "取消") { onDismiss() }
                        .disabled(store.saving)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        focusedField = nil
                        onToggleStyle()
                    } label: { Image(systemName: "number.square") }
                    .accessibilityLabel("切换为速记键盘模式")
                    .disabled(store.saving)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    if focusedField == .amount {
                        Button("+") { store.appendAmountOperator("+") }
                            .font(.headline.weight(.semibold))
                        Button("−") { store.appendAmountOperator("-") }
                            .font(.headline.weight(.semibold))
                        if LedgerAmountExpression.containsOperator(store.draft.amount) {
                            Button("=") { store.commitAmountExpression() }
                                .font(.headline.weight(.bold))
                        }
                    }
                }
            }
            .tint(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
            .animation(AppMotion.resolveMotion(AppMotion.snappy, reduceMotion: reduceMotion), value: focusedField)
        }
    }

    private var amountBinding: Binding<String> {
        Binding(get: { store.draft.amount }, set: { store.updateAmountFromTextInput($0) })
    }

    private func saveActions(palette: AppThemePalette) -> some View {
        HStack(spacing: 10) {
            if !editing {
                Button {
                    focusedField = nil
                    onSave(true)
                } label: {
                    Text("再记一笔")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.jizhangSecondary)
                .accessibilityIdentifier("ledger.editor.nextEntry")
            }
            Button {
                focusedField = nil
                onSave(false)
            } label: {
                HStack(spacing: 8) {
                    if store.saving { ProgressView().tint(palette.busyIndicatorTint) }
                    Text(store.localSaveTitle ?? (editing ? "保存修改" : "保存账单"))
                        .font(.headline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.jizhangProminent)
            .accessibilityIdentifier("ledger.editor.save")
        }
        .disabled(blocked)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(palette.cardSurface.ignoresSafeArea(.container, edges: .bottom))
    }

    private func amountHeroCard(palette: AppThemePalette) -> some View {
        let tint = palette.readableTint(store.editorMode == .expense ? palette.expenseTint : palette.incomeTint,
                                        on: palette.cardSurface, minimumContrast: 4.5)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                StatusBadgePill(
                    title: store.editorMode == .refund ? "退款收入" : store.editorMode.title,
                    color: tint
                )
                Spacer()
                if !store.draft.amount.isEmpty {
                    Button("清空") { store.applyKeypad(.clear) }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("清空金额")
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("¥")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(tint)
                TextField("0.00", text: amountBinding)
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                    .keyboardType(.decimalPad)
                    .monospacedDigit()
                    .focused($focusedField, equals: .amount)
                    .accessibilityLabel("金额，单位元")
                    .accessibilityIdentifier("ledger.editor.amount")
                    .disabled(store.isSalaryCorrection)
            }

            if let total = LedgerAmountExpression.totalText(store.draft.amount) {
                Text("= " + total)
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if !store.isSalaryCorrection && store.editorMode == .refund && !quickAmountOptions.isEmpty {
                Divider().opacity(0.55)
                LedgerRefundQuickAmountBar(
                    options: quickAmountOptions,
                    currentAmountText: store.draft.amount
                ) { option in
                    focusedField = nil
                    store.setAmount(cents: option.cents)
                }
            }
        }
        .padding(16)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
    }

    private func categoryCard(palette: AppThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("分类")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
            LedgerCategoryGrid(
                categories: categories,
                billKind: store.draft.type,
                isRefund: store.draft.isRefund,
                selectedId: $store.draft.categoryId,
                metadataReady: store.ready || store.conflictSource != nil
            )
        }
        .padding(16)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
    }

    private func detailsCard(palette: AppThemePalette) -> some View {
        let selectedAccount = store.metadata.accounts.first { $0.id == store.draft.accountId }
        let metadataReady = store.ready || store.conflictSource != nil
        let accountLabel = selectedAccount?.name ?? (!metadataReady ? "账户读取中…"
            : (store.draft.accountId.isEmpty ? "请选择账户" : (editing ? "保留原账户（已停用）" : "请选择有效账户")))
        return VStack(alignment: .leading, spacing: 14) {
            Text("账单信息")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)

            HStack {
                Label("账户", systemImage: "creditcard.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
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
                    HStack(spacing: 6) {
                        Text(accountLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(!metadataReady ? Color.secondary
                                             : palette.readableTint(selectedAccount == nil ? palette.warningTint : palette.accent,
                                                                    on: palette.elevatedRow, minimumContrast: 4.5))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .frame(minHeight: 44)
                    .background(palette.elevatedRow, in: Capsule())
                }
                .disabled(store.isSalaryCorrection)
            }

            Divider().opacity(0.55)

            Button {
                focusedField = nil
                onOpenDateTime()
            } label: {
                HStack(spacing: 10) {
                    Label("时间", systemImage: "calendar")
                    Spacer(minLength: 8)
                    Text(LedgerFormat.date(LedgerBillDates.milliseconds(store.draft.date), time: true))
                        .multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("打开北京时间日期和时间选择器")
            .disabled(store.isSalaryCorrection)

            if !store.draft.isRefund && !store.isSalaryCorrection {
                Divider().opacity(0.55)
                VStack(alignment: .leading, spacing: 10) {
                    Text("资金用途")
                        .font(.subheadline.weight(.medium))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            purposeChip(title: "不指定", selected: store.draft.purpose == nil, color: palette.accent, palette: palette) {
                                store.draft.purpose = nil
                            }
                            ForEach(LedgerPurpose.allCases) { purpose in
                                purposeChip(
                                    title: purpose.title,
                                    selected: store.draft.purpose == purpose,
                                    color: palette.purposeColor(purpose),
                                    palette: palette
                                ) {
                                    store.draft.purpose = purpose
                                }
                            }
                        }
                    }
                    .frame(height: 44)
                    Text(store.draft.purposeHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("退款单独计入收入，原支出金额不会被改写。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
    }

    private func purposeChip(
        title: String,
        selected: Bool,
        color: Color,
        palette: AppThemePalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle()
                    .fill(selected ? palette.pillActiveForeground : palette.readableTint(color, on: palette.elevatedRow, minimumContrast: 3.2))
                    .frame(width: 7, height: 7)
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(selected ? palette.pillActiveForeground : .primary)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(
                selected ? palette.pillActiveBackground : palette.elevatedRow,
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func noteAndTagsCard(palette: AppThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("备注与标签")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)

            TextField("备注（选填）", text: $store.draft.note, axis: .vertical)
                .lineLimit(2...4)
                .font(.subheadline)
                .focused($focusedField, equals: .note)
                .padding(12)
                .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            HStack(spacing: 8) {
                TextField("标签，用逗号分隔（选填）", text: $store.draft.tags)
                    .font(.subheadline)
                    .focused($focusedField, equals: .tags)
                    .padding(12)
                    .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                Button { focusedField = nil; onOpenTags() } label: {
                    Label("选择", systemImage: "tag.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.readableTint(palette.accent, on: palette.accentSoft, minimumContrast: 4.5))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
    }
}
