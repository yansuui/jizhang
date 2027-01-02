import PhotosUI
import SwiftUI
import UIKit

/// Financial direction is semantic, not the currently selected decorative theme accent.
enum BillImportPresentation {
    static func amountTint(for candidate: BillImportCandidate, palette: AppThemePalette) -> Color {
        guard let cents = candidate.amountCents, cents > 0, let type = candidate.type else { return palette.warningTint }
        return type == .income ? palette.incomeTint : palette.expenseTint
    }
}

@MainActor struct BillImageImportView: View {
    let api: APIClient
    var isModal = false
    private var payment: PaymentCapture?
    @State private var receivedPayment = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @StateObject private var store: BillImageImportStore
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var loadingPhotos = false
    @State private var photoLoadMessage: String?
    @State private var photoLoadGeneration = 0
    @State private var photoLoadTask: Task<Void, Never>?
    @State private var loadedPhotos: [LoadedPhoto] = []
    @State private var editingCandidate: BillImportCandidate?
    @State private var expandedDuplicateIds: Set<String> = []

    private struct LoadedPhoto {
        let item: PhotosPickerItem
        let source: BillImportSourceImage
    }

    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    init(api: APIClient, isModal: Bool = false, payment: PaymentCapture? = nil) {
        self.payment = payment
        self.api = api
        self.isModal = isModal
        _store = StateObject(wrappedValue: BillImageImportStore(api: api))
    }

    #if DEBUG
    init(api: APIClient, previewStore: BillImageImportStore) {
        self.api = api
        self.isModal = true
        _store = StateObject(wrappedValue: previewStore)
    }
    #endif

    var body: some View {
        Group {
            switch store.stage {
            case .idle:
                selectionView
            case .extractingOCR(let done, let total):
                progressView(
                    title: "正在本地识别文字",
                    subtitle: "第 \(min(done + 1, max(total, 1))) / \(max(total, 1)) 张（原图仅在本机处理）"
                )
            case .parsing(let count):
                progressView(
                    title: "正在整理账单",
                    subtitle: "正在提取 \(count) 张截图中的消费记录并核对重复…"
                )
            case .review, .submitting:
                reviewView
            case .committed(let count):
                committedView(count: count)
            }
        }
        .navigationTitle(store.isPaymentCapture ? "付款识账" : "图片识账")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isModal {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        guard store.canDismiss, !loadingPhotos else { return }
                        cancelPhotoLoad()
                        store.clearMemory()
                        dismiss()
                    }
                    .disabled(!store.canDismiss || loadingPhotos)
                }
            }
        }
        .sheet(item: $editingCandidate) { candidate in
            BillCandidateEditSheet(
                candidate: candidate,
                metadata: store.metadata,
                canSave: { store.canEditCandidates },
                onSave: { updated in store.updateCandidate(updated) }
            )
        }
        .tint(palette.accent)
        .navigationBarBackButtonHidden(!store.canDismiss || loadingPhotos)
        .interactiveDismissDisabled(!store.canDismiss || loadingPhotos)
        .onAppear {
            // Native pickers/full-screen children may temporarily make this view disappear.
            // Resume an interrupted load rather than retaining selected-but-unloaded identities.
            if let payment, !receivedPayment {
                receivedPayment = true
                guard payment.apiIdentity == api.identity else { return }
                if store.setPaymentImage(payment.image, preferences: PaymentCapturePreferences(scope: payment.scope)) {
                    store.launchRecognition()
                }
            } else if store.stage == .idle, !store.isPaymentCapture {
                beginPhotoLoad(pickerItems)
            }
        }
        .onChange(of: pickerItems) { _, items in beginPhotoLoad(items) }
        .onChange(of: store.stage) { _, stage in
            if stage == .idle {
                editingCandidate = nil
                expandedDuplicateIds = []
            }
            if case .committed = stage {
                cancelPhotoLoad()
                loadedPhotos = []
                pickerItems = []
                editingCandidate = nil
                expandedDuplicateIds = []
            }
        }
        .onDisappear {
            cancelPhotoLoad()
            if store.isPaymentCapture && store.stage != .review { store.cancelActive() }
        }
    }

    // MARK: - Stage 1: Photo Selection

    private var selectionView: some View {
        let imageCount = store.sourceImages.count
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("选择账单截图")
                        .font(.title3.weight(.semibold))
                    Text("微信支付凭证、付款结果和账单列表都可以识别，一张图可含多笔。也支持支付宝和银行卡截图，一次最多选 10 张。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if let error = store.errorMessage { errorBanner(message: error) }
                if let photoLoadMessage { errorBanner(message: photoLoadMessage) }

                if imageCount > 0 {
                    thumbnailGrid
                }

                PhotosPicker(
                    selection: $pickerItems,
                    maxSelectionCount: BillImageImportStore.maxImages,
                    matching: .images
                ) {
                    HStack(spacing: 10) {
                        Image(systemName: imageCount == 0 ? "photo.on.rectangle.angled" : "plus.rectangle.on.rectangle")
                        Text(imageCount == 0 ? "选择账单截图（最多 10 张）" : "重新选择截图（已选 \(imageCount) 张）")
                            .fontWeight(.medium)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.jizhangSecondary)
                .disabled(loadingPhotos || !store.canReplaceImages)

                if loadingPhotos {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取所选照片…").font(.footnote).foregroundStyle(.secondary)
                    }
                }

                if !store.cachedPayloads.isEmpty {
                    Button {
                        store.launchRetryParse()
                    } label: {
                        Text("重试解析（无需重新识字）")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.jizhangProminent)
                    .disabled(loadingPhotos || !store.canReplaceImages)
                } else if imageCount > 0 {
                    Button {
                        store.launchRecognition()
                    } label: {
                        Text("开始识别（\(imageCount) 张）")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.jizhangProminent)
                    .disabled(loadingPhotos || !store.canReplaceImages)
                }
            }
            .padding(20)
        }
        .background(preset.palette(for: colorScheme).canvas)
        .jizhangSoftScrollEdge()
    }

    private var thumbnailGrid: some View {
        let columns = [GridItem(.adaptive(minimum: 84, maximum: 110), spacing: 10)]
        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(Array(store.sourceImages.enumerated()), id: \.element.id) { idx, source in
                ZStack(alignment: .topTrailing) {
                    if let uiImage = UIImage(data: source.data) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                            .frame(height: 108)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(palette.elevatedRow)
                            .frame(height: 108)
                    }
                    Button {
                        removePhoto(at: idx)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.black.opacity(0.65))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(loadingPhotos || !store.canReplaceImages)
                    .accessibilityLabel("移除第 \(idx + 1) 张图片")
                }
            }
        }
    }

    private func errorBanner(message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(palette.warningTint)
            if store.needsAIConfiguration {
                NavigationLink {
                    ProviderSettingsView(api: api)
                } label: {
                    Label("前往助手配置", systemImage: "sparkles")
                        .font(.subheadline.weight(.medium))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(palette.warningTint.opacity(palette.isDark ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Stage 2: Progress

    private func progressView(title: String, subtitle: String) -> some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView()
                .controlSize(.small)
                .tint(palette.accent)
            Text(title)
                .font(.headline)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Button("取消") {
                store.cancelActive()
            }
            .buttonStyle(.jizhangSecondary)
            .padding(.top, 8)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(preset.palette(for: colorScheme).canvas)
        .jizhangSoftScrollEdge()
    }

    // MARK: - Stage 3: Clean Native Review List

    private var groupedCandidates: [(key: String, title: String, items: [BillImportCandidate])] {
        let missingDate = store.candidates.filter { $0.date == nil }
        let dated = store.candidates.filter { $0.date != nil }
        let byDay = Dictionary(grouping: dated) { LedgerFormat.dayKey($0.date!) }
        var sections: [(key: String, title: String, items: [BillImportCandidate])] = []
        if !missingDate.isEmpty {
            sections.append((key: "missing-date", title: "待补全日期", items: missingDate))
        }
        for day in byDay.keys.sorted(by: >) {
            if let rows = byDay[day], let sampleDate = rows.first?.date {
                let ordered = rows.sorted { ($0.date ?? 0) > ($1.date ?? 0) }
                sections.append((key: day, title: LedgerFormat.date(sampleDate), items: ordered))
            }
        }
        return sections
    }

    private var reviewView: some View {
        // At accessibility sizes or in landscape the two fixed bars can consume the entire
        // viewport. Keep the rows and the confirmation controls in the same scrollable list.
        let scrollControls = dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
        return VStack(spacing: 0) {
            if !scrollControls { reviewHeaderBar }

            List {
                if scrollControls {
                    Section { reviewHeaderBar.listRowInsets(EdgeInsets()).jizhangThemedRow() }
                }
                if !store.skippedImageIndices.isEmpty || !store.failedImageResults.isEmpty || store.skippedSpecialPayments {
                    Section {
                        partialNoticeView.jizhangThemedRow()
                    }
                }

                if store.candidates.isEmpty {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text("未识别到可入账的收支记录")
                                .font(.subheadline.weight(.medium))
                            Text("请保留商户、金额和交易时间。列表请截全每条记录，付款凭证请保留标题和实付金额。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .jizhangThemedRow()
                    }
                } else {
                    ForEach(groupedCandidates, id: \.key) { section in
                        Section(section.title) {
                            ForEach(section.items) { candidate in
                                candidateRow(candidate)
                            }
                        }
                    }
                }
                if scrollControls {
                    Section { reviewBottomBar.listRowInsets(EdgeInsets()).jizhangThemedRow() }
                }
            }
            .listStyle(.insetGrouped)
            .jizhangThemedList()

            if !scrollControls { reviewBottomBar }
        }
        .background(preset.palette(for: colorScheme).canvas)
        .jizhangSoftScrollEdge()
    }

    private var reviewHeaderBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                reviewSelectionSummary.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                selectAllButton.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 8) {
                reviewSelectionSummary
                selectAllButton
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.cardSurface)
    }

    private var reviewSelectionSummary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("已选 \(store.selectedCandidates.count) / 共 \(store.candidates.count) 笔")
                .font(.subheadline.weight(.semibold))
            VStack(alignment: .leading, spacing: 3) {
                if store.selectedExpenseCents > 0 {
                    Text("支出 \(LedgerFormat.wrappingMoney(store.selectedExpenseCents))")
                        .accessibilityLabel("支出 " + LedgerFormat.money(store.selectedExpenseCents))
                        .foregroundStyle(palette.expenseTint)
                }
                if store.selectedIncomeCents > 0 {
                    Text("收入 \(LedgerFormat.wrappingMoney(store.selectedIncomeCents))")
                        .accessibilityLabel("收入 " + LedgerFormat.money(store.selectedIncomeCents))
                        .foregroundStyle(palette.incomeTint)
                }
            }
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .lineLimit(nil)
            .minimumScaleFactor(0.75)
            .layoutPriority(1)
            .fixedSize(horizontal: false, vertical: true)
            .privacySensitive()
        }
    }

    @ViewBuilder private var selectAllButton: some View {
        if store.canEditCandidates && store.candidates.contains(where: \.isBulkSelectable) {
            let hasWarnings = store.candidates.contains { !$0.isBulkSelectable }
            let selectTitle = hasWarnings ? "全选普通记录" : "全选"
            let clearTitle = hasWarnings ? "取消选择普通记录" : "取消全选"
            Button(store.isBulkSelectionActive ? clearTitle : selectTitle) { store.toggleBulkSelection() }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.jizhangSecondaryCompact)
                .accessibilityHint(hasWarnings ? "建议分类、疑似重复和退款记录需逐笔核对" : "")
        }
    }

    private var partialNoticeView: some View {
        VStack(alignment: .leading, spacing: 4) {
            if store.skippedSpecialPayments {
                Text("截图中可能有退款或转账。请在原支出详情关联退款，在「我的 → 转账」核对转账。")
                    .font(.footnote)
                    .foregroundStyle(palette.warningTint)
            }
            if !store.skippedImageIndices.isEmpty {
                let nums = store.skippedImageIndices.map { "第 \($0 + 1) 张" }.joined(separator: "、")
                Text("\(nums)未识别到文字，已跳过。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(store.failedImageResults, id: \.imageIndex) { item in
                Text("第 \(item.imageIndex + 1) 张解析失败：\(item.errorMessage ?? "请重试")")
                    .font(.footnote)
                    .foregroundStyle(palette.warningTint)
            }
        }
    }

    /// Minimalist native bill card without system clutter.
    private func candidateRow(_ candidate: BillImportCandidate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                // Separate borderless controls keep List from making both actions whole-row taps.
                Button { store.toggleSelection(id: candidate.id) } label: {
                    Image(systemName: selectionIcon(for: candidate))
                        .font(.system(size: 21))
                        .foregroundStyle(selectionColor(for: candidate))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!candidate.isComplete || !store.canEditCandidates)
                .accessibilityLabel((candidate.selected ? "取消勾选，" : "勾选，") + displayTitle(for: candidate) + "，" + displayAmount(for: candidate))
                .accessibilityAddTraits(candidate.selected ? .isSelected : [])
                .accessibilityIdentifier("bill-import-select-" + candidate.id)

                Button {
                    guard store.canEditCandidates else { return }
                    editingCandidate = candidate
                } label: {
                    Group {
                        if dynamicTypeSize.isAccessibilitySize {
                            stackedCandidateContent(candidate)
                        } else {
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .center, spacing: 10) {
                                    candidateTitle(candidate).frame(minWidth: 100, alignment: .leading)
                                    Spacer(minLength: 0)
                                    candidateAmount(candidate, intrinsicWidth: true)
                                }
                                stackedCandidateContent(candidate)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!store.canEditCandidates)
                .accessibilityLabel("编辑账单，" + displayTitle(for: candidate) + "，" + displayAmount(for: candidate))
                .accessibilityIdentifier("bill-import-edit-" + candidate.id)
            }

            categoryControl(candidate)
                .padding(.leading, 56)

            if store.isPaymentCapture || candidate.accountId == nil {
                paymentControls(candidate)
                    .padding(.leading, 56)
            }

            ForEach(candidate.warnings) { notice in
                statusNoticeRow(candidate: candidate, notice: notice)
            }
        }
        .padding(.vertical, 4)
        .jizhangThemedRow()
    }

    @ViewBuilder private func paymentControls(_ candidate: BillImportCandidate) -> some View {
        Menu {
            ForEach(store.metadata.accounts.filter { $0.disabled != true }) { account in
                Button(account.name) {
                    var updated = candidate
                    updated.accountId = account.id
                    store.updateCandidate(updated)
                }
            }
        } label: {
            Label(candidate.accountId.map { store.metadata.accountName($0) } ?? "选择实际收付款账户",
                  systemImage: "creditcard")
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .buttonStyle(.borderless)
        .disabled(!store.canEditCandidates)

        if let choice = store.previousChoice(for: candidate) {
            Button {
                store.applyPreviousChoice(id: candidate.id)
            } label: {
                let category = store.metadata.categoryName(choice.category)
                let account = store.metadata.accountName(choice.account)
                Label("采用上次选择 · " + category + " · " + account, systemImage: "clock.arrow.circlepath")
                    .font(.footnote).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .disabled(!store.canEditCandidates)
        }
    }

    @ViewBuilder private func categoryControl(_ candidate: BillImportCandidate) -> some View {
        if let type = candidate.type {
            let choices = store.metadata.categories.filter { $0.type == type.rawValue }
            if choices.isEmpty {
                Text("暂无可用的" + type.title + "分类，请先在「我的 → 分类」添加。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Menu {
                    ForEach(choices) { category in
                        Button {
                            store.chooseCategory(category.id, for: candidate.id)
                        } label: {
                            if candidate.categoryId == category.id {
                                Label(category.name, systemImage: "checkmark")
                            } else {
                                Text(category.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.grid.2x2")
                        Text(candidate.categorySuggested ? "建议分类" : "分类")
                        Text(candidate.categoryId.map { store.metadata.categoryName($0) } ?? "请选择" + type.title + "分类")
                            .multilineTextAlignment(.leading)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!store.canEditCandidates)
                .accessibilityIdentifier("bill-import-category-" + candidate.id)
                if candidate.categorySuggested && !candidate.selected {
                    Text("请核对建议分类后单独勾选，或点上方分类更改。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            Button("先选择收支类型和分类") { editingCandidate = candidate }
                .buttonStyle(.borderless).disabled(!store.canEditCandidates)
        }
    }

    private func stackedCandidateContent(_ candidate: BillImportCandidate) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            candidateTitle(candidate)
            candidateAmount(candidate)
        }
    }

    private func candidateTitle(_ candidate: BillImportCandidate) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(displayTitle(for: candidate))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(displaySubtitle(for: candidate))
                .font(.caption)
                .foregroundStyle(candidate.isComplete ? Color.secondary : palette.warningTint)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .multilineTextAlignment(.leading)
        }
    }

    private func candidateAmount(_ candidate: BillImportCandidate, intrinsicWidth: Bool = false) -> some View {
        Text(displayAmount(for: candidate, wrapping: !intrinsicWidth))
            .accessibilityLabel(displayAmount(for: candidate))
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(BillImportPresentation.amountTint(for: candidate, palette: palette))
            .lineLimit(intrinsicWidth ? 1 : nil)
            .minimumScaleFactor(0.75)
            .layoutPriority(1)
            .fixedSize(horizontal: intrinsicWidth, vertical: true)
            .privacySensitive()
    }

    private func selectionIcon(for candidate: BillImportCandidate) -> String {
        if !candidate.isComplete { return "circle" }
        return candidate.selected ? "checkmark.circle.fill" : "circle"
    }

    private func selectionColor(for candidate: BillImportCandidate) -> Color {
        if !candidate.isComplete { return Color.secondary.opacity(0.35) }
        return candidate.selected ? palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5) : Color.secondary
    }

    private func displayTitle(for candidate: BillImportCandidate) -> String {
        let trimmed = candidate.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return candidate.type.map { "未命名" + $0.title } ?? "未命名账单"
    }

    private func displaySubtitle(for candidate: BillImportCandidate) -> String {
        let acc = candidate.accountId.map { store.metadata.accountName($0) } ?? "未选账户"
        var parts = [candidate.type?.title ?? "未选类型"]
        if !store.isPaymentCapture && candidate.accountId != nil { parts.append(acc) }
        if let date = candidate.date {
            parts.append(LedgerFormat.timeOnly(date))
        } else {
            parts.append("未选时间")
        }
        if candidate.type == .expense, let purpose = candidate.fundPurpose {
            parts.append(purpose.title)
        }
        return parts.joined(separator: " · ")
    }

    private func displayAmount(for candidate: BillImportCandidate, wrapping: Bool = false) -> String {
        guard let cents = candidate.amountCents, cents > 0 else { return "待补全" }
        let sign = candidate.type.map { $0 == .income ? "+" : "−" } ?? ""
        return sign + (wrapping ? LedgerFormat.wrappingMoney(cents) : LedgerFormat.money(cents))
    }

    @ViewBuilder
    private func statusNoticeRow(candidate: BillImportCandidate, notice: BillImportWarning) -> some View {
        switch notice {
        case .missing(let labels):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill").font(.caption)
                Text("请补充" + labels.joined(separator: "、")).font(.caption)
            }
            .foregroundStyle(palette.warningTint)
            .padding(.leading, 56)

        case .ledgerDuplicate:
            let expanded = expandedDuplicateIds.contains(candidate.id)
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    if expanded { expandedDuplicateIds.remove(candidate.id) }
                    else { expandedDuplicateIds.insert(candidate.id) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.on.doc.fill").font(.caption)
                        Text("账本当日已有同金额记录").font(.caption)
                        Spacer()
                        Text(expanded ? "收起" : "查看")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(palette.warningTint)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)

                if expanded {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(candidate.ledgerDuplicates) { dup in
                            let label = dup.note.isEmpty ? dup.categoryName : dup.note
                            Text("已有：\(label) · \(dup.categoryName) · \(dup.accountName) · \(LedgerFormat.money(dup.amountCents)) · \(LedgerFormat.date(dup.date, time: true))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.warningTint.opacity(palette.isDark ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.leading, 56)

        case .batchDuplicate(let imageIndex):
            HStack(spacing: 6) {
                Image(systemName: "square.on.square").font(.caption)
                Text("与第 \(imageIndex + 1) 张截图记录重叠").font(.caption)
            }
            .foregroundStyle(palette.warningTint)
            .padding(.leading, 56)

        case .refund:
            HStack(spacing: 6) {
                Image(systemName: "arrow.uturn.backward.circle").font(.caption)
                Text("疑似退款。勾选后将按普通账单入账。如需关联退款，请到原支出详情页操作。").font(.caption)
            }
            .foregroundStyle(palette.warningTint)
            .padding(.leading, 56)
        }
    }

    private var reviewBottomBar: some View {
        VStack(spacing: 8) {
            Divider()
            if let error = store.errorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(palette.warningTint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("bill-import-confirm-error")
            }
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 8) { reselectButton; commitButton(intrinsicWidth: false) }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        reselectButton.fixedSize(horizontal: true, vertical: false)
                        commitButton(intrinsicWidth: true)
                    }
                    VStack(spacing: 8) { reselectButton; commitButton(intrinsicWidth: false) }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .background(palette.cardSurface)
    }

    @ViewBuilder private var reselectButton: some View {
        if store.canReplaceImages {
            Button {
                guard store.canReplaceImages else { return }
                editingCandidate = nil
                expandedDuplicateIds = []
                photoLoadMessage = nil
                store.returnToSelection()
            } label: {
                Text("重选").frame(maxWidth: .infinity)
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.jizhangSecondary)
        }
    }

    private func commitButton(intrinsicWidth: Bool) -> some View {
        Button { store.launchCommit() } label: {
            HStack(spacing: 8) {
                if store.stage == .submitting {
                    ProgressView().controlSize(.small).tint(palette.busyIndicatorTint)
                }
                Text(commitButtonTitle)
            }
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: intrinsicWidth, vertical: true)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.jizhangProminent)
        .disabled(store.stage == .submitting || (!store.isCommitFrozen && store.selectedCandidates.isEmpty))
        .accessibilityIdentifier("bill-import-confirm")
    }

    private var commitButtonTitle: String {
        if store.stage == .submitting { return "正在记账…" }
        if store.isCommitFrozen { return "重试确认（不重复记账）" }
        return "确认记账（\(store.selectedCandidates.count) 笔）"
    }

    // MARK: - Stage 4: Committed Receipt

    private func committedView(count: Int) -> some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(palette.incomeTint)
            Text("已成功记入 \(count) 笔账单")
                .font(.title3.weight(.semibold))
            Text("账单列表与账户余额已同步更新。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                dismiss()
            } label: {
                Text("完成")
                    .fontWeight(.semibold)
                    .frame(maxWidth: 220)
            }
            .buttonStyle(.jizhangProminent)
            .padding(.top, 6)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(preset.palette(for: colorScheme).canvas)
        .jizhangSoftScrollEdge()
    }

    // MARK: - Helpers

    private func beginPhotoLoad(_ items: [PhotosPickerItem]) {
        guard store.stage == .idle, store.canReplaceImages else {
            // A delayed picker update must not mutate a pending financial confirmation.
            if pickerItems != loadedPhotos.map(\.item) { pickerItems = loadedPhotos.map(\.item) }
            return
        }
        if items == loadedPhotos.map(\.item) {
            // Returning to the previous set while an extra photo is loading must invalidate that
            // task too, or its late result would re-add the photo that was just deselected.
            if loadingPhotos { cancelPhotoLoad() }
            return
        }
        cancelPhotoLoad()
        photoLoadMessage = nil
        if items.isEmpty {
            loadedPhotos = []
            store.setSourceImages([])
            return
        }
        let ticket = photoLoadGeneration
        let previous = loadedPhotos
        loadingPhotos = true
        photoLoadTask = Task {
            var loaded: [LoadedPhoto] = []
            var failed = 0
            for item in items.prefix(BillImageImportStore.maxImages) {
                guard ticket == photoLoadGeneration, !Task.isCancelled, store.canReplaceImages else { return }
                if let existing = previous.first(where: { $0.item == item }) {
                    loaded.append(existing)
                    continue
                }
                if let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty {
                    let id = item.itemIdentifier.map { "photo:" + $0 } ?? UUID().uuidString.lowercased()
                    loaded.append(LoadedPhoto(item: item, source: BillImportSourceImage(id: id, data: data)))
                } else { failed += 1 }
            }
            guard ticket == photoLoadGeneration, !Task.isCancelled, store.stage == .idle, store.canReplaceImages else { return }
            store.setSourceImages(loaded.map(\.source))
            loadedPhotos = store.sourceImages.compactMap { source in
                loaded.first { $0.source.id == source.id }
            }
            // Only successfully loaded photos stay selected. A removed picker identity cannot
            // later attach OCR index 1 to the old second photograph.
            pickerItems = loadedPhotos.map(\.item)
            loadingPhotos = false
            photoLoadTask = nil
            if failed > 0 { photoLoadMessage = "有 \(failed) 张照片读取失败，已取消选择，请重新选择或换一张截图。" }
        }
    }

    private func removePhoto(at index: Int) {
        guard !loadingPhotos, store.stage == .idle, store.canReplaceImages,
              store.sourceImages.indices.contains(index) else { return }
        let id = store.sourceImages[index].id
        store.removeImage(at: index)
        loadedPhotos.removeAll { $0.source.id == id }
        pickerItems = loadedPhotos.map(\.item)
        photoLoadMessage = nil
    }

    private func cancelPhotoLoad() {
        photoLoadGeneration &+= 1
        photoLoadTask?.cancel()
        photoLoadTask = nil
        loadingPhotos = false
    }
}

// MARK: - Focused Single-Candidate Edit Sheet

@MainActor private struct BillCandidateEditSheet: View {
    let original: BillImportCandidate
    let metadata: LedgerMetadata
    let canSave: () -> Bool
    let onSave: (BillImportCandidate) -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @State private var billType: LedgerBillKind
    @State private var amountText: String
    @State private var date: Date
    @State private var categoryId: String
    @State private var accountId: String
    @State private var note: String
    @State private var fundPurpose: LedgerPurpose?
    @State private var validationError: String?
    @State private var saving = false

    init(candidate: BillImportCandidate, metadata: LedgerMetadata, canSave: @escaping () -> Bool,
         onSave: @escaping (BillImportCandidate) -> Bool) {
        self.original = candidate
        self.metadata = metadata
        self.canSave = canSave
        self.onSave = onSave
        let initialType = candidate.type ?? .expense
        _billType = State(initialValue: initialType)
        _amountText = State(initialValue: candidate.amountCents.map { LedgerTransactionDraft.amountText($0) } ?? "")
        let initialDate = candidate.date.map { Date(timeIntervalSince1970: Double($0) / 1_000) } ?? Date()
        _date = State(initialValue: initialDate)
        _categoryId = State(initialValue: candidate.categoryId ?? "")
        _accountId = State(initialValue: candidate.accountId ?? "")
        _note = State(initialValue: candidate.note)
        _fundPurpose = State(initialValue: candidate.fundPurpose)
    }

    private var availableCategories: [LedgerCategory] {
        metadata.categories.filter { $0.type == billType.rawValue }
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        NavigationStack {
            Form {
                if let validationError {
                    Section {
                        Text(validationError).font(.subheadline).foregroundStyle(palette.warningTint)
                            .jizhangThemedRow()
                    }
                }

                Section {
                    Picker("收支类型", selection: $billType) {
                        Text("支出").tag(LedgerBillKind.expense)
                        Text("收入").tag(LedgerBillKind.income)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: billType) { _, nextType in
                        categoryId = ""
                        if nextType == .income {
                            fundPurpose = nil
                        }
                    }
                    .jizhangThemedRow()

                    HStack(alignment: .firstTextBaseline) {
                        Text("¥").font(.title3)
                        TextField("0.00", text: $amountText)
                            .keyboardType(.decimalPad)
                            .monospacedDigit()
                            .font(.title3.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .layoutPriority(1)
                    }
                    .foregroundStyle(billType == .income ? palette.incomeTint : palette.expenseTint)
                    .jizhangThemedRow()
                }

                Section {
                    Picker("分类", selection: $categoryId) {
                        Text("请选择分类").tag("")
                        ForEach(availableCategories) { category in
                            Text(category.name).tag(category.id)
                        }
                    }
                    .jizhangThemedRow()

                    Picker("账户", selection: $accountId) {
                        if accountId.isEmpty || !metadata.accounts.contains(where: { $0.id == accountId }) {
                            Text("请选择账户").tag("")
                        }
                        ForEach(metadata.accounts) { account in
                            Text(account.name).tag(account.id)
                        }
                    }
                    .jizhangThemedRow()

                    if original.date == nil {
                        Text("截图中未确定交易时间，请核对下方默认显示的当前时间。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .jizhangThemedRow()
                    }
                    DatePicker("时间", selection: $date, displayedComponents: [.date, .hourAndMinute])
                        .environment(\.calendar, LedgerBillDates.calendar)
                        .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
                        .jizhangThemedRow()
                }

                if billType == .expense {
                    Section("四用途资金（可选）") {
                        Picker("资金用途", selection: $fundPurpose) {
                            Text("暂不指定").tag(Optional<LedgerPurpose>.none)
                            ForEach(LedgerPurpose.allCases) { purpose in
                                Text(purpose.title).tag(Optional(purpose))
                            }
                        }
                        .jizhangThemedRow()
                    }
                }

                Section {
                    TextField("商户名或备注", text: $note)
                        .jizhangThemedRow()
                } footer: {
                    Text("来自第 \(original.imageIndex + 1) 张截图")
                }
            }
            .disabled(saving || !canSave())
            .jizhangThemedList()
            .jizhangDecimalKeyboardToolbar()
            .environment(\.calendar, LedgerBillDates.calendar)
            .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
            .navigationTitle("编辑账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(saving || !canSave())
                }
            }
        }
        .tint(palette.accent)
        .presentationBackground(palette.canvas)
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        guard !saving, canSave() else { return }
        saving = true
        defer { saving = false }
        guard let cents = try? LedgerAmountExpression.cents(amountText), cents > 0 else {
            validationError = "请输入大于 0 的有效金额。"
            return
        }
        guard !categoryId.isEmpty, availableCategories.contains(where: { $0.id == categoryId }) else {
            validationError = "请选择一个有效分类。"
            return
        }
        guard !accountId.isEmpty, metadata.accounts.contains(where: { $0.id == accountId }) else {
            validationError = "请选择一个有效账户。"
            return
        }
        var updated = original
        updated.type = billType
        updated.amountCents = cents
        updated.date = LedgerBillDates.editedMilliseconds(date, original: original.date)
        updated.categoryId = categoryId
        updated.accountId = accountId
        updated.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.fundPurpose = billType == .expense ? fundPurpose : nil
        guard onSave(updated) else {
            validationError = "当前审核状态已变化，请返回后重新编辑。"
            return
        }
        dismiss()
    }
}
