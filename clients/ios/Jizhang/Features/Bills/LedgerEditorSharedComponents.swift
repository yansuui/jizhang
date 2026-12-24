import SwiftUI

/// Shared status banners (loading, error, pending reconciliation, conflict source) rendered
/// identically at the top of both Mode A (Keypad) and Mode B (Card Form).
@MainActor
struct LedgerEditorStatusBanners: View {
    @ObservedObject var store: LedgerTransactionEditorStore
    let api: APIClient
    let onFinish: () -> Void

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(spacing: 10) {
            if store.loading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在读取分类和账户…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(14)
                .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 0.75))
            }

            if let error = store.error {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.destructiveText)
                        Text(error)
                            .font(.subheadline)
                            .foregroundStyle(palette.destructiveText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !store.ready && !store.loading && !store.awaitingReconciliation {
                        Button("重新读取") { Task { await store.load(api: api) } }
                            .buttonStyle(.jizhangProminentCompact)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(palette.destructiveText.opacity(palette.isDark ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(palette.destructiveText.opacity(0.28), lineWidth: 0.75))
            }

            if store.awaitingReconciliation {
                VStack(alignment: .leading, spacing: 10) {
                    Label("待核对的提交", systemImage: "clock.badge.exclamationmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.warningTint)
                    Text("这份草稿已锁定。关闭后重新打开记账入口，仍可核对原提交，避免重复记账。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button("核对是否已保存") {
                            Task { if await store.reconcile(api: api) { onFinish() } }
                        }
                        .buttonStyle(.jizhangProminentCompact)
                        .disabled(store.saving)

                        Button("重试原提交") {
                            Task { if await store.save(api: api, retryPending: true) { onFinish() } }
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.saving)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(palette.warningTint.opacity(0.45), lineWidth: 1))
            }

            if let latest = store.conflictSource {
                DisclosureGroup {
                    LedgerBillDetailContent(transaction: latest, metadata: store.metadata)
                        .padding(.top, 8)
                } label: {
                    Label("展开对照服务器最新原单", systemImage: "doc.text.magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.warningTint)
                }
                .padding(14)
                .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 0.75))
            }
        }
    }
}

/// 4-column Youshu-style colorful icon category grid shared by Mode A and Mode B.
struct LedgerCategoryGrid: View {
    let categories: [LedgerCategory]
    let billKind: LedgerBillKind
    let isRefund: Bool
    @Binding var selectedId: String

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let hasLegacySelection = !selectedId.isEmpty && !categories.contains(where: { $0.id == selectedId })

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
                let symbol = LedgerCategoryVisuals.symbol(icon: category.icon, type: billKind, isRefund: isRefund && category.name.contains("退款"))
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
                        .fill(selected ? tint : tint.opacity(palette.isDark ? 0.20 : 0.12))
                        .frame(width: 48, height: 48)
                    Image(systemName: symbol)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(selected ? AppThemePalette.contrastingInk(on: tint) : tint)
                }
                .overlay(
                    Circle()
                        .strokeBorder(selected ? palette.accent : .clear, lineWidth: 2)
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

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("关联原支出", systemImage: "arrow.uturn.backward.circle.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
                Button(action: onBrowseAll) {
                    Label("更多原支出", systemImage: "magnifyingglass")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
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
                Text("点选下方「置顶 / 常用原支出」一键关联，或点右上角搜索任意历史支出。")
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

            if !recentOriginals.isEmpty {
                quickOriginalStrip(
                    title: "最近常退",
                    symbol: "clock.arrow.circlepath",
                    items: recentOriginals,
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
                .foregroundStyle(palette.accent)
            VStack(alignment: .leading, spacing: 2) {
                if let transaction {
                    let title = transaction.note.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(title.isEmpty ? metadata.categoryName(transaction.categoryId) : title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(LedgerFormat.date(transaction.date))
                        Text("·")
                        Text("原额 \(LedgerFormat.money(transaction.amountCents))")
                        if let refund = transaction.refundSummary, refund.refundCount > 0 {
                            Text("· 已退 \(LedgerFormat.money(refund.totalRefundCents))")
                                .foregroundStyle(palette.accent)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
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
                    .frame(width: 30, height: 30)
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

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(displayTitle)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Button {
                                    onTogglePin(tx.id)
                                } label: {
                                    Image(systemName: pinned ? "pin.fill" : "pin")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(pinned ? palette.accent : .secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(pinned ? "取消置顶" : "置顶原支出")
                            }

                            Text(LedgerFormat.money(tx.amountCents))
                                .font(.subheadline.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(selected ? palette.accent : .primary)

                            Text(refunded > 0
                                 ? "已退 \(LedgerFormat.money(refunded)) · 剩 \(LedgerFormat.money(remaining))"
                                 : LedgerFormat.date(tx.date))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                        .frame(width: 154, alignment: .leading)
                        .padding(11)
                        .background(
                            selected ? palette.accentSoft : palette.elevatedRow,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(selected ? palette.accent : .clear, lineWidth: 1.5)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .onTapGesture { onToggleSource(tx) }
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
                        .foregroundStyle(active ? palette.onAccent : palette.accent)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(
                            active ? palette.accent : palette.accentSoft,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(SpringCardButtonStyle(scale: 0.94))
                }
            }
        }
        .sensoryFeedback(.selection, trigger: tapCount)
    }
}

@MainActor
struct LedgerEditorTagPickerSheet: View {
    let api: APIClient
    @Binding var tagsText: String
    @Environment(\.dismiss) private var dismiss
    @State private var availableTags: [LedgerTag] = []
    @State private var loadError: String?

    var body: some View {
        NavigationStack {
            List {
                Section("手动输入（逗号分隔）") {
                    TextField("例如：聚餐，出差", text: $tagsText)
                }
                Section("已有标签") {
                    if let loadError {
                        Text(loadError).foregroundStyle(.secondary)
                        Button("重试") { Task { await loadTags() } }
                    } else if availableTags.isEmpty {
                        Text("暂无标签，可以在上方直接填写。")
                            .foregroundStyle(.secondary)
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
                                        .foregroundStyle(AppTheme.accent)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("选择标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task { await loadTags() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func loadTags() async {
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

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                DatePicker("记账时间", selection: $date, displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.graphical)
                    .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
                    .padding(.horizontal)
                Spacer(minLength: 0)
            }
            .navigationTitle("选择时间（北京时间）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("现在") { date = Date() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
