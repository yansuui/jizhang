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
    let onOpenTags: () -> Void
    let onOpenDateTime: () -> Void
    let onToggleStyle: () -> Void
    let onSave: (_ continueRecording: Bool) -> Void
    let onDismiss: () -> Void
    let onFinishReconciliation: () -> Void

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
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
        switch store.editorMode {
        case .expense: return palette.expenseTint
        case .income, .refund: return palette.incomeTint
        }
    }

    private var selectedAccountTitle: String {
        if let account = store.metadata.accounts.first(where: { $0.id == store.draft.accountId }) {
            return account.name
        }
        if store.draft.accountId.isEmpty { return "选择账户" }
        return editing ? "原账户(停用)" : "重选账户"
    }

    private var selectedCategoryTitle: String {
        if let category = categories.first(where: { $0.id == store.draft.categoryId }) {
            return category.name
        }
        return store.draft.categoryId.isEmpty ? "选择分类" : "原分类(停用)"
    }

    private var shortDateLabel: String {
        let calendar = LedgerBillDates.calendar
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        let clock = formatter.string(from: store.draft.date)
        if calendar.isDateInToday(store.draft.date) { return "今天 " + clock }
        if calendar.isDateInYesterday(store.draft.date) { return "昨天 " + clock }
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: store.draft.date)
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
                    LedgerEditorStatusBanners(store: store, api: api, onFinish: onFinishReconciliation)

                    if let toast = savedToastMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(palette.incomeTint)
                            Text(toast)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(palette.incomeTint.opacity(palette.isDark ? 0.16 : 0.10), in: Capsule())
                        .transition(.move(edge: .top).combined(with: .opacity))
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
                                selectedId: $store.draft.categoryId
                            )
                        }
                        .padding(14)
                        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
                        )

                        Text(store.draft.type == .income
                             ? "收入不选单一用途：保存后可在「计划 → 未归类账单」按当前比例拆四份；工资请用「计划 → 新增收入分配」。"
                             : "不指定资金用途时，可在「计划 → 未归类账单」中补选；工资请用「计划 → 新增收入分配」。")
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

            dockedKeypadDeck(palette: palette)
        }
        .background(palette.canvas.ignoresSafeArea())
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { noteFocused = false }
                    .font(.subheadline.weight(.semibold))
            }
        }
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
            .frame(minWidth: 48, minHeight: 40, alignment: .leading)

            Spacer(minLength: 4)

            SlidingFilterBar(
                options: LedgerEditorMode.allCases.map { SlidingFilterOption(value: $0, title: $0.title) },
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
                    .foregroundStyle(palette.accent)
                    .frame(width: 36, height: 36)
                    .background(palette.accentSoft, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换为卡片表单模式")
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
        return VStack(spacing: 10) {
            // Compact note field + large monospaced amount display
            HStack(alignment: .center, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "pencil.line")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextField("写点备注…", text: $store.draft.note)
                        .font(.subheadline)
                        .focused($noteFocused)
                        .submitLabel(.done)
                        .onSubmit { noteFocused = false }
                    if noteFocused {
                        Button("完成") { noteFocused = false }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.onAccent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(palette.accent, in: Capsule())
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .frame(maxWidth: .infinity)

                VStack(alignment: .trailing, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("¥")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(amountAccentColor)
                        Text(store.draft.amount.isEmpty ? "0.00" : store.draft.amount)
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(store.draft.amount.isEmpty ? Color.secondary.opacity(0.45) : amountAccentColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.45)
                    }
                    if let total = LedgerAmountExpression.totalText(store.draft.amount) {
                        Text("= " + total)
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minWidth: 112, alignment: .trailing)
                .contentShape(Rectangle())
                .onTapGesture { noteFocused = false }
                .accessibilityLabel("当前金额 \(store.draft.amount.isEmpty ? "0" : store.draft.amount) 元")
            }

            // Refund quick amount pills (上次 / 剩余 / 全额 / 1/2 / 1/3 / 1/4)
            if store.editorMode == .refund && !quickAmountOptions.isEmpty {
                LedgerRefundQuickAmountBar(
                    options: quickAmountOptions,
                    currentAmountText: store.draft.amount
                ) { option in
                    noteFocused = false
                    store.draft.amount = LedgerTransactionDraft.amountText(option.cents)
                }
            }

            // Horizontal metadata pills
            metadataPillStrip(palette: palette)

            // 4×4 built-in calculator keypad (steps aside cleanly when typing a note)
            if !noteFocused {
                calculatorGrid(palette: palette)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(palette.cardSurface, in: deckShape)
        .overlay(
            deckShape.strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(palette.isDark ? 0.34 : 0.08), radius: 18, y: -4)
        .disabled(blocked)
    }

    private func metadataPillStrip(palette: AppThemePalette) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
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
                    metadataPill(
                        title: selectedAccountTitle,
                        symbol: "creditcard.fill",
                        highlighted: !store.draft.accountId.isEmpty,
                        palette: palette
                    )
                }

                Button(action: onOpenDateTime) {
                    metadataPill(title: shortDateLabel, symbol: "calendar", highlighted: false, palette: palette)
                }
                .buttonStyle(.plain)

                if !store.draft.isRefund && (store.draft.type == .expense || store.draft.purpose != nil) {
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
        .foregroundStyle(highlighted ? palette.accent : .primary)
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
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
                    keypadTapCount &+= 1
                    store.applyKeypad(.decimal)
                }
                digitKey(0, palette: palette)
                if editing {
                    secondaryActionKey("清空", palette: palette) {
                        keypadTapCount &+= 1
                        store.applyKeypad(.clear)
                    }
                } else {
                    secondaryActionKey("再记一笔", palette: palette) {
                        keypadTapCount &+= 1
                        if needsEval {
                            store.commitAmountExpression()
                        } else {
                            onSave(true)
                        }
                    }
                }
                primaryCommitKey(needsEval: needsEval, palette: palette)
            }
        }
    }

    private func digitKey(_ number: Int, palette: AppThemePalette) -> some View {
        textKey(String(number), label: String(number), palette: palette) {
            keypadTapCount &+= 1
            store.applyKeypad(.digit(number))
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
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.95))
        .accessibilityLabel(label)
    }

    private func operatorKey(
        _ title: String,
        key: LedgerKeypadKey,
        label: String,
        palette: AppThemePalette
    ) -> some View {
        Button {
            keypadTapCount &+= 1
            store.applyKeypad(key)
        } label: {
            Text(title)
                .font(.system(.title3, design: .rounded).weight(.bold))
                .foregroundStyle(palette.accent)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.95))
        .accessibilityLabel(label)
    }

    private func backspaceKey(palette: AppThemePalette) -> some View {
        Button {
            keypadTapCount &+= 1
            store.applyKeypad(.backspace)
        } label: {
            Image(systemName: "delete.left.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.95))
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                keypadTapCount &+= 1
                store.applyKeypad(.clear)
            }
        )
        .accessibilityLabel("退格")
        .accessibilityHint("长按清空金额")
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
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.95))
    }

    private func primaryCommitKey(needsEval: Bool, palette: AppThemePalette) -> some View {
        Button {
            keypadTapCount &+= 1
            if needsEval {
                store.commitAmountExpression()
            } else {
                onSave(false)
            }
        } label: {
            Group {
                if store.saving {
                    ProgressView().tint(palette.pillActiveForeground)
                } else {
                    Text(needsEval ? "=" : (editing ? "保存修改" : "保存"))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.pillActiveForeground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(palette.pillActiveBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.95))
        .disabled(blocked)
    }
}
