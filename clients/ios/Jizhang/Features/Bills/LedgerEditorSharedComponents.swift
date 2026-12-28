import SwiftUI

/// Compact feedback pinned outside each layout's main scroll view. Conflict detail is a
/// separate sheet so expanding an original bill cannot push save/reconciliation off screen.
@MainActor
struct LedgerEditorStatusBanners: View {
    @ObservedObject var store: LedgerTransactionEditorStore
    let api: APIClient
    let onFinish: () -> Void
    let onReviewConflict: () -> Void
    var savedToastMessage: String? = nil

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasFeedback: Bool {
        store.loading || store.saving || store.error != nil || store.awaitingReconciliation
            || store.conflictSource != nil || savedToastMessage != nil
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        if hasFeedback {
            VStack(alignment: .leading, spacing: 8) {
                if store.loading || store.saving {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(store.loading ? "正在读取分类和账户…" : (store.awaitingReconciliation ? "正在确认原提交…" : "正在保存…"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                }

                if let toast = savedToastMessage {
                    Label(toast, systemImage: "checkmark.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.readableTint(palette.incomeTint, on: palette.cardSurface, minimumContrast: 4.5))
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }

                if store.awaitingReconciliation {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("待核对的提交 · 草稿已锁定", systemImage: "clock.badge.exclamationmark")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(palette.readableTint(palette.warningTint, on: palette.cardSurface, minimumContrast: 4.5))
                        Text(store.error ?? "关闭后原提交仍会保留。请先核对，重试也会沿用同一提交编号。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { reconcileButton; retryButton }
                            VStack(alignment: .leading, spacing: 8) { reconcileButton; retryButton }
                        }
                    }
                } else if let error = store.error {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(error)
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(palette.readableTint(palette.destructiveText, on: palette.cardSurface, minimumContrast: 4.5))
                    if !store.ready && !store.loading {
                        Button("重新读取") { Task { await store.load(api: api) } }
                            .buttonStyle(.jizhangSecondaryCompact)
                            .disabled(store.saving)
                    }
                }

                if store.conflictSource != nil {
                    Button(action: onReviewConflict) {
                        Label("对照服务器最新原单", systemImage: "doc.text.magnifyingglass")
                            .font(.footnote.weight(.semibold))
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.jizhangSecondaryCompact)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 0.75))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("ledger.editor.feedback")
        }
    }

    private var reconcileButton: some View {
        Button("核对是否已保存") {
            Task { if await store.reconcile(api: api) { onFinish() } }
        }
        .buttonStyle(.jizhangProminentCompact)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(store.saving || store.loading)
    }

    private var retryButton: some View {
        Button("重试原提交") {
            Task { if await store.save(api: api, retryPending: true) { onFinish() } }
        }
        .buttonStyle(.jizhangSecondaryCompact)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(store.saving || store.loading)
    }
}

@MainActor
struct LedgerEditorConflictSheet: View {
    let transaction: LedgerTransaction
    let metadata: LedgerMetadata
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        NavigationStack {
            ScrollView {
                LedgerBillDetailContent(transaction: transaction, metadata: metadata)
                    .padding(16)
            }
            .background(palette.canvas)
            .navigationTitle("服务器最新原单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .tint(palette.readableTint(palette.accent, on: palette.canvas, minimumContrast: 4.5))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// 4-column Youshu-style colorful icon category grid shared by Mode A and Mode B.
struct LedgerCategoryGrid: View {
    let categories: [LedgerCategory]
    let billKind: LedgerBillKind
    let isRefund: Bool
    @Binding var selectedId: String
    var metadataReady: Bool = true

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let hasLegacySelection = metadataReady && !selectedId.isEmpty && !categories.contains(where: { $0.id == selectedId })

        if !metadataReady && categories.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("分类读取后可选择")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 74)
        }
        LazyVGrid(columns: columns, spacing: 14) {
            if hasLegacySelection {
                categoryTile(
                    id: selectedId,
                    name: "原分类(停用)",
                    symbol: LedgerCategoryVisuals.symbol(icon: nil, type: billKind, isRefund: isRefund),
                    tint: palette.warningTint,
                    selected: true,
                    palette: palette
                )
            }
            ForEach(Array(categories.enumerated()), id: \.element.id) { index, category in
                let tint = LedgerCategoryVisuals.color(for: category, index: index, palette: palette)
                let symbol = LedgerCategoryVisuals.symbol(icon: category.icon, type: billKind,
                                                         categoryName: category.name,
                                                         isRefund: isRefund && category.name.contains("退款"))
                categoryTile(
                    id: category.id,
                    name: category.name,
                    symbol: symbol,
                    tint: tint,
                    selected: selectedId == category.id,
                    palette: palette
                )
            }
        }
        .sensoryFeedback(.selection, trigger: selectedId)
    }

    private func categoryTile(
        id: String,
        name: String,
        symbol: String,
        tint: Color,
        selected: Bool,
        palette: AppThemePalette
    ) -> some View {
        Button {
            withAnimation(AppMotion.resolve(AppMotion.snappy, reduceMotion: reduceMotion)) {
                selectedId = id
            }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(selected ? palette.readableTint(tint, on: palette.cardSurface, minimumContrast: 3.2) : palette.elevatedRow)
                        .frame(width: 48, height: 48)
                    Image(systemName: symbol)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(selected
                                         ? AppThemePalette.contrastingInk(on: palette.readableTint(tint, on: palette.cardSurface, minimumContrast: 3.2))
                                         : palette.readableTint(tint, on: palette.elevatedRow, minimumContrast: 4.5))
                }
                .overlay(
                    Circle()
                        .strokeBorder(selected ? palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 3.2) : .clear, lineWidth: 2)
                        .padding(-3)
                )
                .scaleEffect(selected ? 1.04 : 1)

                Text(name)
                    .font(.caption.weight(selected ? .bold : .medium))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Keep the date and both amounts intact beside the unlink button.
struct LedgerRefundSourceSummary: View {
    let transaction: LedgerTransaction
    let refundTint: Color

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { fields }
                .fixedSize(horizontal: true, vertical: true)
            VStack(alignment: .leading, spacing: 3) { fields }
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .lineLimit(nil)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var fields: some View {
        Text(LedgerFormat.date(transaction.date))
        Text("原额 \(LedgerFormat.wrappingMoney(transaction.amountCents))")
            .accessibilityLabel("原额 " + LedgerFormat.money(transaction.amountCents))
        if let refund = transaction.refundSummary, refund.refundCount > 0 {
            Text("已退 \(LedgerFormat.wrappingMoney(refund.totalRefundCents))")
                .foregroundStyle(refundTint)
                .accessibilityLabel("已退 " + LedgerFormat.money(refund.totalRefundCents))
        }
    }
}

/// Inline refund source section rendered immediately in Refund mode: selected summaries,
/// one-tap pinned & recent original expenses, and a trigger to browse all expenses.
@MainActor
struct LedgerRefundInlineSection: View {
    let metadata: LedgerMetadata
    let selectedIds: [String]
    let resolvedById: [String: LedgerTransaction]
    let pinnedOriginals: [LedgerTransaction]
    let recentOriginals: [LedgerTransaction]
    let loadingSources: Bool
    let isPinned: (String) -> Bool
    let onToggleSource: (LedgerTransaction) -> Void
    let onRemoveSelectedId: (String) -> Void
    let onTogglePin: (String) -> Void
    let onBrowseAll: () -> Void

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let stacked = dynamicTypeSize >= .xxxLarge
        let header = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout())
        VStack(alignment: .leading, spacing: 12) {
            header {
                Label("关联原支出", systemImage: "arrow.uturn.backward.circle.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                if !stacked { Spacer() }
                Button(action: onBrowseAll) {
                    Label("更多原支出", systemImage: "magnifyingglass")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.readableTint(palette.accent, on: palette.accentSoft, minimumContrast: 4.5))
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .background(palette.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if !selectedIds.isEmpty {
                VStack(spacing: 8) {
                    ForEach(selectedIds, id: \.self) { id in
                        selectedOriginalCard(id: id, transaction: resolvedById[id], palette: palette)
                    }
                }
            } else {
                Text(pinnedOriginals.isEmpty && recentOriginals.isEmpty
                     ? "点「更多原支出」搜索并关联历史账单，也可以将常退的原单置顶。"
                     : "点选下方原单一键关联，或点「更多原支出」搜索历史账单。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if loadingSources && pinnedOriginals.isEmpty && recentOriginals.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取置顶与常用原支出…").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            if !pinnedOriginals.isEmpty {
                quickOriginalStrip(
                    title: "置顶原支出",
                    symbol: "pin.fill",
                    items: pinnedOriginals,
                    palette: palette
                )
            }

            let recent = LedgerRefundSourceRows.unique(recentOriginals, excluding: Set(pinnedOriginals.map(\.id)))
            if !recent.isEmpty {
                quickOriginalStrip(
                    title: "最近常退",
                    symbol: "clock.arrow.circlepath",
                    items: recent,
                    palette: palette
                )
            }
        }
        .padding(14)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
    }

    private func selectedOriginalCard(
        id: String,
        transaction: LedgerTransaction?,
        palette: AppThemePalette
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(palette.readableTint(palette.accent, on: palette.accentSoft, minimumContrast: 4.5))
            VStack(alignment: .leading, spacing: 2) {
                if let transaction {
                    let title = transaction.note.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(title.isEmpty ? metadata.categoryName(transaction.categoryId) : title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    LedgerRefundSourceSummary(transaction: transaction,
                        refundTint: palette.readableTint(palette.accent, on: palette.accentSoft, minimumContrast: 4.5))
                } else {
                    Text("已关联原支出")
                        .font(.subheadline.weight(.semibold))
                    Text("正在读取原单明细…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Button {
                onRemoveSelectedId(id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消关联这笔原支出")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func quickOriginalStrip(
        title: String,
        symbol: String,
        items: [LedgerTransaction],
        palette: AppThemePalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(items) { tx in
                        let selected = selectedIds.contains(tx.id)
                        let pinned = isPinned(tx.id)
                        let displayTitle = tx.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? metadata.categoryName(tx.categoryId)
                            : tx.note
                        let refunded = tx.refundSummary?.totalRefundCents ?? 0
                        let remaining = max(0, tx.amountCents - refunded)
                        let background = selected ? palette.accentSoft : palette.elevatedRow
                        let tint = palette.readableTint(palette.accent, on: background, minimumContrast: 4.5)

                        HStack(alignment: .top, spacing: 0) {
                            Button { onToggleSource(tx) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(displayTitle)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                    Text(LedgerFormat.wrappingMoney(tx.amountCents))
                                        .accessibilityLabel(LedgerFormat.money(tx.amountCents))
                                        .font(.subheadline.weight(.bold))
                                        .monospacedDigit()
                                        .foregroundStyle(selected ? tint : .primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(refunded > 0
                                         ? "已退 \(LedgerFormat.wrappingMoney(refunded)) · 剩 \(LedgerFormat.wrappingMoney(remaining))"
                                         : LedgerFormat.date(tx.date))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
                                .padding(.leading, 12)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(selected ? "已关联" : "未关联")
                            .accessibilityAddTraits(selected ? [.isSelected] : [])

                            // A sibling Button, never nested inside a selectable parent's gesture.
                            Button { onTogglePin(tx.id) } label: {
                                Image(systemName: pinned ? "pin.fill" : "pin")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(pinned ? tint : Color.secondary)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(pinned ? "取消置顶" : "置顶原支出")
                        }
                        .frame(width: 214, alignment: .leading)
                        .background(background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(selected ? palette.readableTint(palette.accent, on: background, minimumContrast: 3.2) : .clear, lineWidth: 1.5)
                        )
                    }
                }
            }
        }
    }

}

/// Horizontal quick-fill amount chips for refund workflows (`上次`, `剩余`, `全额`, `1/2`, `1/3`, `1/4`).
struct LedgerRefundQuickAmountBar: View {
    let options: [RefundQuickAmountOption]
    let currentAmountText: String
    let onSelect: (RefundQuickAmountOption) -> Void

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @State private var tapCount = 0

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let currentCents = try? LedgerAmountExpression.cents(currentAmountText)

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options) { option in
                    let active = currentCents == option.cents
                    Button {
                        tapCount &+= 1
                        onSelect(option)
                    } label: {
                        HStack(spacing: 4) {
                            Text(option.title)
                                .font(.caption.weight(.bold))
                            Text(option.amountLabel)
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                                .opacity(active ? 0.92 : 0.8)
                        }
                        .foregroundStyle(active ? palette.onAccent : palette.readableTint(palette.accent, on: palette.accentSoft, minimumContrast: 4.5))
                        .padding(.horizontal, 11)
                        .frame(minHeight: 44)
                        .background(
                            active ? palette.accent : palette.accentSoft,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(SpringCardButtonStyle(scale: 0.94, haptic: false))
                    .accessibilityAddTraits(active ? [.isSelected] : [])
                }
            }
        }
        .frame(height: 44)
        .sensoryFeedback(.selection, trigger: tapCount)
    }
}

@MainActor
struct LedgerEditorTagPickerSheet: View {
    let api: APIClient
    @Binding var tagsText: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @State private var availableTags: [LedgerTag] = []
    @State private var loadError: String?
    @State private var loading = true

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        NavigationStack {
            List {
                Section("手动输入（逗号分隔）") {
                    TextField("例如：聚餐，出差", text: $tagsText)
                        .jizhangThemedRow()
                }
                Section("已有标签") {
                    if loading {
                        HStack(spacing: 8) { ProgressView(); Text("正在读取标签…").foregroundStyle(.secondary) }
                            .jizhangThemedRow()
                    } else if let loadError {
                        Text(loadError)
                            .foregroundStyle(palette.readableTint(palette.destructiveText, on: palette.cardSurface, minimumContrast: 4.5))
                            .jizhangThemedRow()
                        Button("重试") { Task { await loadTags() } }
                            .buttonStyle(.jizhangSecondaryCompact)
                            .jizhangThemedRow()
                    } else if availableTags.isEmpty {
                        Text("暂无标签，可以在上方直接填写。")
                            .foregroundStyle(.secondary)
                            .jizhangThemedRow()
                    }
                    ForEach(availableTags) { tag in
                        Button {
                            tagsText = LedgerBillTagSelection.toggling(tag.name, in: tagsText)
                        } label: {
                            HStack {
                                Text(tag.name).foregroundStyle(.primary)
                                Spacer()
                                if LedgerBillTagSelection.names(in: tagsText).contains(tag.name) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .jizhangThemedRow()
                    }
                }
            }
            .jizhangThemedList()
            .jizhangDecimalKeyboardToolbar()
            .navigationTitle("选择标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .task { await loadTags() }
        }
        .tint(palette.readableTint(palette.accent, on: palette.canvas, minimumContrast: 4.5))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func loadTags() async {
        loading = true
        defer { loading = false }
        do {
            let page: LedgerPage<LedgerTag> = try await api.request("/tags/hierarchy")
            guard !Task.isCancelled else { return }
            availableTags = page.items
            loadError = nil
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }
}

@MainActor
struct LedgerEditorDateTimeSheet: View {
    @Binding var date: Date
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedDetent: PresentationDetent = .large

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    DatePicker("记账日期", selection: $date, displayedComponents: [.date])
                        .datePickerStyle(.graphical)
                        .padding(8)
                        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 18))
                    DatePicker("北京时间", selection: $date, displayedComponents: [.hourAndMinute])
                        .datePickerStyle(.wheel)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityLabel("记账时间，北京时间")
                }
                .padding(16)
            }
            .background(palette.canvas)
            .environment(\.calendar, LedgerBillDates.calendar)
            .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .navigationTitle("选择时间（北京时间）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("现在") { date = Date() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .tint(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
    }
}
