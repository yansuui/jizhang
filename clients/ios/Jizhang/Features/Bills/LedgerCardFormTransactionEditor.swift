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
    let isPinned: (String) -> Bool
    let onToggleRefundSource: (LedgerTransaction) -> Void
    let onRemoveSelectedRefundId: (String) -> Void
    let onTogglePin: (String) -> Void
    let onOpenRefundPicker: () -> Void
    let onOpenTags: () -> Void
    let onToggleStyle: () -> Void
    let onSave: (_ continueRecording: Bool) -> Void
    let onDismiss: () -> Void
    let onFinishReconciliation: () -> Void

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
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

    private var purposeHint: String {
        if store.draft.purpose != nil { return "用途只决定这笔钱计入哪一类，不改变金额与账户。" }
        if store.draft.type == .income {
            return "这是其他收入，只计入你选择的这一类。工资请用「计划 → 新增收入分配」，那里才按比例拆分。"
        }
        return "不指定时这笔账单不计入四用途拆分，可在「计划 → 未归类账单」里补选。"
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    LedgerEditorStatusBanners(store: store, api: api, onFinish: onFinishReconciliation)

                    Group {
                        SlidingFilterBar(
                            options: LedgerEditorMode.allCases.map { SlidingFilterOption(value: $0, title: $0.title) },
                            selection: modeBinding,
                            style: .blackPill,
                            scrollable: false
                        )

                        amountHeroCard(palette: palette)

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

                        Button {
                            focusedField = nil
                            onSave(false)
                        } label: {
                            HStack(spacing: 8) {
                                if store.saving { ProgressView() }
                                Text(editing ? "保存修改" : "保存账单")
                                    .font(.headline.weight(.bold))
                            }
                            .frame(maxWidth: .infinity, minHeight: 28)
                        }
                        .buttonStyle(.jizhangProminent)
                        .disabled(blocked)
                        .padding(.top, 4)
                    }
                    .disabled(blocked)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .background(palette.canvas)
            .jizhangSoftScrollEdge()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(editing ? "编辑账单" : (store.editorMode == .refund ? "记录退款" : "记一笔"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(store.awaitingReconciliation ? "暂时关闭" : "取消") { onDismiss() }
                        .disabled(store.saving)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(action: onToggleStyle) {
                        Image(systemName: "number.square")
                    }
                    .accessibilityLabel("切换为速记键盘模式")

                    Button("保存") {
                        focusedField = nil
                        onSave(false)
                    }
                    .fontWeight(.semibold)
                    .disabled(blocked)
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
                    Spacer()
                    Button("收起键盘") { focusedField = nil }
                }
            }
        }
    }

    private func amountHeroCard(palette: AppThemePalette) -> some View {
        let tint = store.editorMode == .expense ? palette.expenseTint : palette.incomeTint
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                StatusBadgePill(
                    title: store.editorMode == .refund ? "退款收入" : store.editorMode.title,
                    color: tint
                )
                Spacer()
                if !store.draft.amount.isEmpty {
                    Button("清空") { store.draft.amount = "" }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("¥")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(tint)
                TextField("0.00", text: $store.draft.amount)
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                    .keyboardType(.decimalPad)
                    .monospacedDigit()
                    .focused($focusedField, equals: .amount)
                    .accessibilityLabel("金额，单位元")
            }

            if let total = LedgerAmountExpression.totalText(store.draft.amount) {
                Text("= " + total)
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if store.editorMode == .refund && !quickAmountOptions.isEmpty {
                Divider().opacity(0.55)
                LedgerRefundQuickAmountBar(
                    options: quickAmountOptions,
                    currentAmountText: store.draft.amount
                ) { option in
                    store.draft.amount = LedgerTransactionDraft.amountText(option.cents)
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
                selectedId: $store.draft.categoryId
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
                            store.draft.accountId = account.id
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
                        Text(selectedAccount?.name ?? (store.draft.accountId.isEmpty ? "请选择账户" : (editing ? "保留原账户（已停用）" : "请选择有效账户")))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selectedAccount == nil ? palette.warningTint : palette.accent)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(palette.elevatedRow, in: Capsule())
                }
            }

            Divider().opacity(0.55)

            DatePicker("时间", selection: $store.draft.date, displayedComponents: [.date, .hourAndMinute])
                .font(.subheadline.weight(.medium))
                .environment(\.timeZone, LedgerBillDates.calendar.timeZone)

            if !store.draft.isRefund && (store.draft.type == .expense || store.draft.purpose != nil) {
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
                    Text(purposeHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if !store.draft.isRefund {
                Text("收入不选单一用途：保存后到「计划 → 未归类账单」点「按当前比例拆四份」。工资请用「计划 → 新增收入分配」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                    .fill(selected ? palette.pillActiveForeground : color)
                    .frame(width: 7, height: 7)
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(selected ? palette.pillActiveForeground : .primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                selected ? palette.pillActiveBackground : palette.elevatedRow,
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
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

                Button(action: onOpenTags) {
                    Label("选择", systemImage: "tag.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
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
