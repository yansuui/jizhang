import SwiftUI

/// Shared detail content for the full-screen centred modal and existing item-detail sheets.
/// Header and actions stay visible in portrait; long bill details scroll within the card.
@MainActor struct LedgerBillDetailCard: View {
    @ObservedObject var api: APIClient
    let transactionID: String
    let metadata: LedgerMetadata
    /// 关闭回调。为 `nil` 时不显示 ✕；原生宿主容器独占关闭/下滑手势。
    var onClose: (() -> Void)? = nil
    /// AI 复核等只读场景复用同一张卡片，但不暴露任何账本写操作。
    var readOnly = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.jizhangAccountScope) private var accountScope
    @ObservedObject private var pinStore = RefundSourcePinStore.shared

    @StateObject private var resource = LedgerResource<LedgerTransaction>()
    @StateObject private var allocation = LedgerIncomeAllocationStore()
    @State private var trail: [String] = []
    @State private var editSelection: LedgerBillCardEdit?
    @State private var confirmingDelete = false
    @State private var confirmingAllocation = false
    @State private var allocating = false
    @State private var deleting = false
    @State private var deleteError: String?

    private var currentID: String { trail.last ?? transactionID }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let value = resource.value {
                        hero(value, palette: palette)
                        attributes(value)
                            .padding(14)
                            .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        if !readOnly, verticalSizeClass == .compact { actionArea(value, palette: palette) }
                    } else if resource.loading {
                        loadingState
                    }
                    if let error = resource.error {
                        errorState(error)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
            }
            .scrollBounceBehavior(.basedOnSize)
            if let value = resource.value, !readOnly, verticalSizeClass != .compact {
                Divider().opacity(0.6)
                actionArea(value, palette: palette)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 16)
            }
        }
        .background(palette.cardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
            .strokeBorder(palette.cardBorder, lineWidth: 0.75))
        .shadow(color: .black.opacity(palette.isDark ? 0.38 : 0.16), radius: 26, y: 12)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("bill-detail-card")
        .sheet(item: $editSelection) { selection in
            LedgerTransactionEditor(api: api,
                                    transaction: selection.refund ? nil : selection.transaction,
                                    refundOf: selection.refund ? selection.transaction : nil) {
                editSelection = nil
            }
        }
        .confirmationDialog("删除这笔账单？", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("确认删除", role: .destructive) { delete() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后账单移入回收站，账本合计会立即更新。")
        }
        .confirmationDialog("按当前比例拆四份？", isPresented: $confirmingAllocation, titleVisibility: .visible) {
            Button("确认分配") { allocate() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这笔收入会按当前四用途比例拆成四份，并冻结本次比例与金额。它不会记成工资，也不会出现在工资记录里；原账单保留。")
        }
        .task(id: "\(currentID):\(api.ledgerRevision)") { await load() }
    }

    // MARK: - 顶部标题与关闭

    private var header: some View {
        HStack(spacing: 8) {
            if !trail.isEmpty {
                Button {
                    resource.clear()
                    _ = trail.popLast()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回上一笔关联账单")
            }
            Text("账单详情")
                .font(.headline.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if !readOnly, let value = resource.value, value.type == .expense, !value.isRefund {
                let pinned = pinStore.isPinned(value.id, scope: accountScope)
                let palette = preset.palette(for: colorScheme)
                Button {
                    pinStore.togglePin(value.id, scope: accountScope)
                } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(pinned ? palette.accent : Color.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(pinned ? "取消置顶为常退原单" : "置顶为常退原单")
                .accessibilityHint("置顶后在记录退款时会优先显示在顶部")
            }
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭账单详情")
                .accessibilityIdentifier("bill-detail-close")
            }
        }
        .padding(.leading, trail.isEmpty ? 20 : 2)
        .padding(.trailing, onClose == nil ? 20 : 2)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .contentShape(Rectangle())
    }

    // MARK: - Hero

    private func hero(_ value: LedgerTransaction, palette: AppThemePalette) -> some View {
        let income = value.type == .income
        let tint = income ? palette.incomeTint : palette.expenseTint
        let categoryTint = LedgerCategoryVisuals.color(for: value, metadata: metadata, palette: palette)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: LedgerCategoryVisuals.symbol(for: value, metadata: metadata))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(categoryTint)
                    .frame(width: 48, height: 48)
                    .background(categoryTint.opacity(palette.isDark ? 0.20 : 0.12), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(metadata.categoryName(value.categoryId))
                        .font(.headline.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(value.kindTitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            RollingMoneyText(
                text: value.sign + LedgerFormat.money(value.amountCents),
                font: .system(.largeTitle, design: .rounded).weight(.bold),
                color: tint,
                minimumScaleFactor: 0.75
            )
            .lineLimit(1)
            .layoutPriority(1)
            .privacySensitive()
            .accessibilityLabel((income ? "收入 " : "支出 ") + LedgerFormat.money(value.amountCents))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            LinearGradient(
                colors: [tint.opacity(palette.isDark ? 0.14 : 0.08), palette.cardSurface],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
    }

    // MARK: - 属性列表

    private func attributes(_ value: LedgerTransaction) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerBillDetailRow(label: "时间", value: LedgerBillDates.detailDate(value.date))
            LedgerBillDetailRow(label: "账户", value: metadata.accountName(value.accountId))
            if !value.note.isEmpty {
                LedgerBillDetailRow(label: "备注", value: value.note)
            }
            if let purpose = value.fundPurpose {
                LedgerBillDetailRow(label: "资金用途", value: purpose.title)
            } else if value.fundIncomeAllocated == true {
                LedgerBillDetailRow(label: "资金用途", value: "按比例分配（已确认）")
                Text("这笔收入按确认当时的比例拆进四用途，修改默认比例不会重算。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.bottom, 4)
            } else if value.isRefund {
                LedgerBillDetailRow(label: "资金用途", value: "待按比例分配")
                Text("退款不占用单一用途：确认按比例拆四份后才计入余额。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.bottom, 4)
            } else if value.type == .expense {
                LedgerBillDetailRow(label: "资金用途", value: "跟随分类规则")
            }
            LedgerBillDetailRow(label: "状态", value: Self.statusTitle(value),
                                valueColor: value.type == .income ? preset.palette(for: colorScheme).incomeTint : preset.palette(for: colorScheme).expenseTint)
            if !value.tags.isEmpty {
                LedgerBillDetailRow(label: "标签", value: value.tags.map { "#" + $0 }.joined(separator: " · "))
            }
            if let refund = value.refundSummary, refund.refundCount > 0 {
                LedgerBillDetailRow(label: "关联退款", value: refund.receiptText)
                LedgerBillDetailRow(label: "本单退款", value: refund.originalText(wrapping: true))
                Text("普通收支中，退款单独计入收入，原支出金额保持不变。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.bottom, 4)
            }
            if let details = value.refundDetails, !details.isEmpty {
                linkedGroup(title: "退款明细", items: details.map {
                    LedgerBillLinkedItem(id: $0.id,
                                         label: LedgerFormat.date($0.date, time: true),
                                         detail: $0.receiptText)
                })
            }
            if let originalIDs = value.refundLinkedTxIds, !originalIDs.isEmpty {
                linkedGroup(title: "原支出", items: originalIDs.enumerated().map { index, id in
                    LedgerBillLinkedItem(id: id, label: "查看原始账单 \(index + 1)", detail: nil)
                })
            }
        }
    }

    private func linkedGroup(title: String, items: [LedgerBillLinkedItem]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(.secondary).padding(.top, 6)
            ForEach(items) { item in
                Button {
                    openLinked(item.id)
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.label).font(.subheadline).foregroundStyle(.primary)
                            if let detail = item.detail {
                                Text(detail).font(.subheadline.weight(.medium)).monospacedDigit()
                                    .foregroundStyle(preset.palette(for: colorScheme).incomeTint)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("打开这笔关联账单")
            }
        }
    }

    // MARK: - 底部胶囊按钮行

    private func actionArea(_ value: LedgerTransaction, palette: AppThemePalette) -> some View {
        VStack(spacing: 6) {
            if value.installmentId != nil {
                Text("已关联分期付款。请先在分期页取消计划，再修改或删除账单。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if value.loanId != nil {
                Text("利息已关联「借入借出」中的归还记录，不能单独修改或删除。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            JizhangGlassGroup(spacing: 8) {
                LedgerBillActionLayout(forceVertical: dynamicTypeSize.isAccessibilitySize) {
                    actionButtons(value, palette: palette)
                }
            }
            if let deleteError {
                Text(deleteError)
                    .font(.footnote).foregroundStyle(palette.warningTint)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
            }
            if let message = allocation.errors[value.id] {
                Text(message)
                    .font(.footnote).foregroundStyle(palette.warningTint)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
            }
        }
        .padding(.top, 12)
    }

    @ViewBuilder private func actionButtons(_ value: LedgerTransaction, palette: AppThemePalette) -> some View {
        if value.loanId == nil && value.installmentId == nil {
            JizhangGlassActionButton(title: "编辑", role: .neutral) {
                editSelection = LedgerBillCardEdit(transaction: value, refund: false)
            }
            .accessibilityHint("打开账单编辑表单")
            .accessibilityIdentifier("bill-detail-edit")
        }
        if value.type == .expense && !value.isRefund {
            JizhangGlassActionButton(title: "记录退款", role: .accent) {
                editSelection = LedgerBillCardEdit(transaction: value, refund: true)
            }
            .accessibilityHint("为这笔支出记录一笔关联退款收入")
        }
        if value.type == .income && value.fundIncomeAllocated != true {
            JizhangGlassActionButton(title: allocating ? "分配中…" : "按比例拆四份", role: .accent) {
                confirmingAllocation = true
            }
            .disabled(allocating)
            .accessibilityIdentifier("bill-detail-allocate")
            .accessibilityHint("按当前四用途比例把这一笔收入拆成四份，不会记成工资")
        }
        if value.loanId == nil && value.installmentId == nil {
            JizhangGlassActionButton(title: deleting ? "删除中…" : "删除", role: .destructive) {
                confirmingDelete = true
            }
            .disabled(deleting)
            .accessibilityHint("删除前会再次确认")
        }
    }

    // MARK: - 状态视图

    private var loadingState: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("正在读取账单详情…").font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 10) {
            Text(message)
                .font(.footnote).foregroundStyle(preset.palette(for: colorScheme).warningTint)
                .multilineTextAlignment(.center)
            Button("重试") { Task { await load() } }
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 88, minHeight: 44)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    // MARK: - 动作

    private func load() async {
        let id = currentID
        let bills = readOnly ? nil : api.offlineBills
        let path = "/transactions/" + LedgerURL.segment(id) + (bills == nil ? "" : "?offlineEdit=1")
        await resource.load {
            let detail: LedgerTransaction = try await api.request(path)
            guard detail.id == id else { throw LedgerDataError.invalidResponse }
            if !Task.isCancelled, currentID == id, let bills {
                try bills.cacheViewedBill(detail, api: api)
            }
            return detail
        }
    }

    private func openLinked(_ id: String) {
        guard !id.isEmpty, id != currentID else { return }
        resource.clear()
        trail.append(id)
    }

    /// 删除是新增的账本写能力：成功后广播 `ledgerRevision` 并关闭卡片。
    private func delete() {
        let id = currentID
        guard !deleting else { return }
        Task {
            deleting = true
            deleteError = nil
            do {
                let _: EmptyResponse = try await api.request("/transactions/" + LedgerURL.segment(id), method: "DELETE")
                deleting = false
                pinStore.remove(id, scope: accountScope)
                api.offlineBills?.forgetDetail(id, api: api)
                // 先关闭卡片，再广播账本变化：避免卡片在“已删除”的 id 上再读一次而闪现 404。
                if let onClose { onClose() } else { resource.clear() }
                api.notifyLedgerChanged()
            } catch {
                deleting = false
                deleteError = error.localizedDescription
            }
        }
    }

    /// 收入按当前比例拆四份：服务器为一笔交易保存分配决定，不写工资记录、不删除账单。
    private func allocate() {
        guard let value = resource.value, !allocating else { return }
        Task {
            allocating = true
            _ = await allocation.allocate(value, api: api)
            allocating = false
        }
    }

    // MARK: - 展示规则
    private static func statusTitle(_ value: LedgerTransaction) -> String {
        if value.isRefund { return "已退款" }
        return value.type == .income ? "已收入" : "已支出"
    }

}

/// Fits action labels at their natural font size before assigning button widths. Three equal
/// columns at 375pt are too narrow for "按比例拆四份"; wrap whole actions instead of shrinking text.
struct LedgerBillActionLayout: Layout {
    var forceVertical = false
    var spacing: CGFloat = 8

    typealias Cache = Void

    func makeCache(subviews: Subviews) {}

    static func rowIndices(idealWidths: [CGFloat], availableWidth: CGFloat, spacing: CGFloat = 8,
                           forceVertical: Bool = false) -> [[Int]] {
        guard !idealWidths.isEmpty else { return [] }
        if forceVertical { return idealWidths.indices.map { [$0] } }
        let width = availableWidth.isFinite ? max(0, availableWidth) : 0
        var rows: [[Int]] = []
        var row: [Int] = []
        var used: CGFloat = 0
        for index in idealWidths.indices {
            let ideal = Self.finiteIdealWidth(idealWidths[index])
            let next = used + (row.isEmpty ? 0 : spacing) + ideal
            if !row.isEmpty, next > width {
                rows.append(row)
                row = []
                used = 0
            }
            used += (row.isEmpty ? 0 : spacing) + ideal
            row.append(index)
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }

    private static func finiteIdealWidth(_ width: CGFloat) -> CGFloat {
        width.isFinite ? max(44, width) : 44
    }

    private func measuredRows(width: CGFloat, subviews: Subviews) -> [(indices: [Int], widths: [CGFloat], height: CGFloat)] {
        let idealWidths = subviews.map { Self.finiteIdealWidth($0.sizeThatFits(.unspecified).width) }
        return Self.rowIndices(idealWidths: idealWidths, availableWidth: width, spacing: spacing,
                               forceVertical: forceVertical).map { indices in
            let usable = max(0, width - spacing * CGFloat(max(0, indices.count - 1)))
            let idealTotal = indices.reduce(CGFloat.zero) { $0 + idealWidths[$1] }
            let extra = max(0, usable - idealTotal) / CGFloat(indices.count)
            let widths = indices.map { min(usable, idealWidths[$0] + extra) }
            let height = zip(indices, widths).map { index, proposedWidth in
                subviews[index].sizeThatFits(ProposedViewSize(width: proposedWidth, height: nil)).height
            }.max() ?? 44
            return (indices, widths, max(44, height))
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let ideal = subviews.reduce(CGFloat.zero) { $0 + Self.finiteIdealWidth($1.sizeThatFits(.unspecified).width) }
            + spacing * CGFloat(max(0, subviews.count - 1))
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal
        let rows = measuredRows(width: width, subviews: subviews)
        return CGSize(width: width, height: rows.reduce(0) { $0 + $1.height }
            + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        var y = bounds.minY
        for row in measuredRows(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for (index, width) in zip(row.indices, row.widths) {
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                      proposal: ProposedViewSize(width: width, height: row.height))
                x += width + spacing
            }
            y += row.height + spacing
        }
    }
}

/// 卡片内的紧凑属性行：左侧标签固定列宽，右侧值换行不截断。
struct LedgerBillDetailRow: View {
    let label: String
    let value: String
    var valueColor: Color = .primary
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(.caption).foregroundStyle(.secondary)
                    detail(alignment: .leading)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(label).font(.subheadline).foregroundStyle(.secondary)
                        .frame(width: 62, alignment: .leading)
                    detail(alignment: .trailing)
                }
            }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }

    private func detail(alignment: HorizontalAlignment) -> some View {
        Text(value)
            .font(.subheadline)
            .foregroundStyle(valueColor)
            .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .trailing)
            .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

private struct LedgerBillLinkedItem: Identifiable {
    let id: String
    let label: String
    let detail: String?
}

private struct LedgerBillCardEdit: Identifiable {
    let transaction: LedgerTransaction
    let refund: Bool
    var id: String { transaction.id + (refund ? ":refund" : ":edit") }
}

/// Centred content and transparent tap target. The native cover owns the stationary dimming layer.
@MainActor struct LedgerBillDetailOverlay: View {
    let api: APIClient
    let transactionID: String
    let metadata: LedgerMetadata
    let onDismiss: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.clear
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { onDismiss() }
                    .accessibilityLabel("关闭账单详情")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("bill-detail-backdrop")
                LedgerBillDetailCard(api: api, transactionID: transactionID, metadata: metadata,
                                     onClose: onDismiss)
                    .frame(width: min(390, max(0, proxy.size.width - 36)),
                           height: min(dynamicTypeSize.isAccessibilitySize ? 760 : 620,
                                       max(220, proxy.size.height - 40)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityIdentifier("bill-detail-modal")
    }
}

/// Reuse the actual bill and refund trail, without providing edit, delete or allocation actions.
@MainActor struct LedgerReadOnlyBill: View {
    let api: APIClient
    let id: String
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @StateObject private var metadata = LedgerResource<LedgerMetadata>()

    var body: some View {
        Group {
            if privacy.isBalanceHidden { Text("金额已隐藏") }
            else if let value = metadata.value {
                LedgerBillDetailCard(api: api, transactionID: id, metadata: value,
                                     onClose: { dismiss() }, readOnly: true).padding(16)
            } else if let error = metadata.error {
                LedgerErrorView(message: error, showingPrevious: false) { Task { await load() } }
            } else { LedgerLoadingView() }
        }.task { await load() }.presentationDragIndicator(.visible)
    }

    private func load() async {
        guard !privacy.isBalanceHidden else { return }
        await metadata.load { try await LedgerMetadata.load(api: api) }
    }
}
