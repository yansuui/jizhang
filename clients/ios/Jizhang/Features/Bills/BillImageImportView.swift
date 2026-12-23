import PhotosUI
import SwiftUI
import UIKit

@MainActor struct BillImageImportView: View {
    let api: APIClient
    var isModal = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var store: BillImageImportStore
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var loadingPhotos = false
    @State private var editingCandidate: BillImportCandidate?
    @State private var expandedDuplicateIds: Set<String> = []

    init(api: APIClient, isModal: Bool = false) {
        self.api = api
        self.isModal = isModal
        _store = StateObject(wrappedValue: BillImageImportStore(api: api))
    }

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
        .navigationTitle("图片识账")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isModal {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        store.clearMemory()
                        dismiss()
                    }
                    .disabled(store.stage == .submitting)
                }
            }
        }
        .sheet(item: $editingCandidate) { candidate in
            BillCandidateEditSheet(
                candidate: candidate,
                metadata: store.metadata,
                onSave: { updated in
                    store.updateCandidate(updated)
                }
            )
        }
        .interactiveDismissDisabled(store.stage == .submitting || store.isCommitFrozen)
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await loadPickedPhotos(items) }
        }
    }

    // MARK: - Stage 1: Photo Selection

    private var selectionView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("上传消费截图")
                        .font(.title3.weight(.semibold))
                    Text("支持微信、支付宝、银行卡单笔详情或消费列表截图，一次最多选 10 张。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if let error = store.errorMessage {
                    errorBanner(message: error)
                }

                if !store.imageDataList.isEmpty {
                    thumbnailGrid
                }

                PhotosPicker(
                    selection: $pickerItems,
                    maxSelectionCount: BillImageImportStore.maxImages,
                    matching: .images
                ) {
                    HStack(spacing: 10) {
                        Image(systemName: store.imageDataList.isEmpty ? "photo.on.rectangle.angled" : "plus.rectangle.on.rectangle")
                        Text(store.imageDataList.isEmpty ? "选择账单截图（最多 10 张）" : "重新选择截图（已选 \(store.imageDataList.count) 张）")
                            .fontWeight(.medium)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                }
                .disabled(loadingPhotos)

                if loadingPhotos {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取所选照片…").font(.footnote).foregroundStyle(.secondary)
                    }
                }

                if !store.cachedPayloads.isEmpty && store.errorMessage != nil {
                    Button {
                        store.launchRetryParse()
                    } label: {
                        Text("重试解析（无需重新识字）")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.accent)
                } else if !store.imageDataList.isEmpty {
                    Button {
                        store.launchRecognition()
                    } label: {
                        Text("开始识别（\(store.imageDataList.count) 张）")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.accent)
                    .disabled(loadingPhotos)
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
            ForEach(Array(store.imageDataList.enumerated()), id: \.offset) { idx, data in
                ZStack(alignment: .topTrailing) {
                    if let uiImage = UIImage(data: data) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                            .frame(height: 108)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color(uiColor: .tertiarySystemFill))
                            .frame(height: 108)
                    }
                    Button {
                        store.removeImage(at: idx)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.black.opacity(0.65))
                            .padding(6)
                    }
                    .accessibilityLabel("移除第 \(idx + 1) 张图片")
                }
            }
        }
    }

    private func errorBanner(message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.red)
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
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Stage 2: Progress

    private func progressView(title: String, subtitle: String) -> some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView()
                .controlSize(.large)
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
        VStack(spacing: 0) {
            reviewHeaderBar

            List {
                if let error = store.errorMessage {
                    Section {
                        Text(error)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }
                }

                if !store.skippedImageIndices.isEmpty || !store.failedImageResults.isEmpty {
                    Section {
                        partialNoticeView
                    }
                }

                if store.candidates.isEmpty {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text("未识别到可入账的消费记录")
                                .font(.subheadline.weight(.medium))
                            Text("可以返回重新选择更清晰的消费账单截图。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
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
            }
            .listStyle(.insetGrouped)

            reviewBottomBar
        }
        .background(preset.palette(for: colorScheme).canvas)
        .jizhangSoftScrollEdge()
    }

    private var reviewHeaderBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("已选 \(store.selectedCandidates.count) / 共 \(store.candidates.count) 笔")
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 10) {
                    if store.selectedExpenseCents > 0 {
                        Text("支出 \(LedgerFormat.money(store.selectedExpenseCents))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    if store.selectedIncomeCents > 0 {
                        Text("收入 \(LedgerFormat.money(store.selectedIncomeCents))")
                            .font(.caption)
                            .foregroundStyle(AppTheme.accent)
                            .monospacedDigit()
                    }
                }
            }
            Spacer()
            if !store.candidates.isEmpty && !store.isCommitFrozen {
                Button(store.allCompleteSelected ? "取消全选" : "全选") {
                    store.toggleSelectAllComplete()
                }
                .font(.subheadline.weight(.medium))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var partialNoticeView: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !store.skippedImageIndices.isEmpty {
                let nums = store.skippedImageIndices.map { "第 \($0 + 1) 张" }.joined(separator: "、")
                Text("\(nums)未识别到文字，已跳过。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(store.failedImageResults, id: \.imageIndex) { item in
                Text("第 \(item.imageIndex + 1) 张解析失败：\(item.errorMessage ?? "请重试")")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    /// Minimalist native bill card without system clutter.
    private func candidateRow(_ candidate: BillImportCandidate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Button {
                    store.toggleSelection(id: candidate.id)
                } label: {
                    Image(systemName: selectionIcon(for: candidate))
                        .font(.system(size: 21))
                        .foregroundStyle(selectionColor(for: candidate))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .disabled(!candidate.isComplete || store.isCommitFrozen || store.stage == .submitting)
                .accessibilityLabel(candidate.selected ? "取消勾选" : "勾选此记录")

                Button {
                    if !store.isCommitFrozen && store.stage != .submitting {
                        editingCandidate = candidate
                    }
                } label: {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(displayTitle(for: candidate))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)

                            Text(displaySubtitle(for: candidate))
                                .font(.caption)
                                .foregroundStyle(candidate.isComplete ? Color.secondary : Color.orange)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Text(displayAmount(for: candidate))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(amountColor(for: candidate))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if let notice = statusNotice(for: candidate) {
                statusNoticeRow(candidate: candidate, notice: notice)
            }
        }
        .padding(.vertical, 4)
    }

    private func selectionIcon(for candidate: BillImportCandidate) -> String {
        if !candidate.isComplete { return "circle" }
        return candidate.selected ? "checkmark.circle.fill" : "circle"
    }

    private func selectionColor(for candidate: BillImportCandidate) -> Color {
        if !candidate.isComplete { return Color.secondary.opacity(0.35) }
        return candidate.selected ? AppTheme.accent : Color.secondary
    }

    private func displayTitle(for candidate: BillImportCandidate) -> String {
        let trimmed = candidate.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let catId = candidate.categoryId { return store.metadata.categoryName(catId) }
        return "未命名消费"
    }

    private func displaySubtitle(for candidate: BillImportCandidate) -> String {
        let cat = candidate.categoryId.map { store.metadata.categoryName($0) } ?? "未选分类"
        let acc = candidate.accountId.map { store.metadata.accountName($0) } ?? "未选账户"
        var parts = [cat, acc]
        if let date = candidate.date {
            parts.append(shortClockTime(date))
        } else {
            parts.append("未选时间")
        }
        if candidate.type == .expense, let purpose = candidate.fundPurpose {
            parts.append(purpose.title)
        }
        return parts.joined(separator: " · ")
    }

    private func displayAmount(for candidate: BillImportCandidate) -> String {
        guard let cents = candidate.amountCents, cents > 0 else { return "待补全" }
        let sign = candidate.type == .income ? "+" : "-"
        return sign + LedgerFormat.money(cents)
    }

    private func amountColor(for candidate: BillImportCandidate) -> Color {
        guard let cents = candidate.amountCents, cents > 0 else { return .red }
        return candidate.type == .income ? AppTheme.accent : .primary
    }

    private enum StatusNotice {
        case missing(String)
        case ledgerDuplicate
        case batchDuplicate(Int)
        case refund
    }

    private func statusNotice(for candidate: BillImportCandidate) -> StatusNotice? {
        if !candidate.isComplete {
            return .missing("请补充" + candidate.missingLabels.joined(separator: "、"))
        }
        if !candidate.ledgerDuplicates.isEmpty {
            return .ledgerDuplicate
        }
        if let dup = candidate.duplicateInBatch {
            return .batchDuplicate(dup.matchedImageIndex + 1)
        }
        if candidate.isRefundCandidate {
            return .refund
        }
        return nil
    }

    @ViewBuilder
    private func statusNoticeRow(candidate: BillImportCandidate, notice: StatusNotice) -> some View {
        switch notice {
        case .missing(let text):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill").font(.caption)
                Text(text).font(.caption)
            }
            .foregroundStyle(.red)
            .padding(.leading, 40)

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
                    .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)

                if expanded {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(candidate.ledgerDuplicates) { dup in
                            let label = dup.note.isEmpty ? dup.categoryName : dup.note
                            Text("已有：\(label) · \(dup.categoryName) · \(dup.accountName) · \(LedgerFormat.money(dup.amountCents))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.leading, 40)

        case .batchDuplicate(let matchedImageNumber):
            HStack(spacing: 6) {
                Image(systemName: "square.on.square").font(.caption)
                Text("与第 \(matchedImageNumber) 张截图记录重叠").font(.caption)
            }
            .foregroundStyle(.orange)
            .padding(.leading, 40)

        case .refund:
            HStack(spacing: 6) {
                Image(systemName: "arrow.uturn.backward.circle").font(.caption)
                Text("疑似退款，建议到原支出详情页记录退款").font(.caption)
            }
            .foregroundStyle(.orange)
            .padding(.leading, 40)
        }
    }

    private var reviewBottomBar: some View {
        VStack(spacing: 8) {
            Divider()
            HStack(spacing: 12) {
                if !store.isCommitFrozen && store.stage != .submitting {
                    Button("重选") {
                        store.setImages(store.imageDataList)
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    store.launchCommit()
                } label: {
                    HStack(spacing: 8) {
                        if store.stage == .submitting {
                            ProgressView().tint(.white)
                        }
                        Text(commitButtonTitle)
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.accent)
                .disabled(store.stage == .submitting || (!store.isCommitFrozen && store.selectedCandidates.isEmpty))
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .background(.bar)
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
                .foregroundStyle(AppTheme.accent)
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
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(AppTheme.accent)
            .padding(.top, 6)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(preset.palette(for: colorScheme).canvas)
        .jizhangSoftScrollEdge()
    }

    // MARK: - Helpers

    private func loadPickedPhotos(_ items: [PhotosPickerItem]) async {
        loadingPhotos = true
        defer { loadingPhotos = false }
        var loaded: [Data] = []
        for item in items.prefix(BillImageImportStore.maxImages) {
            if let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty {
                loaded.append(data)
            }
        }
        store.setImages(loaded)
    }

    private func shortClockTime(_ milliseconds: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = LedgerBillDates.calendar
        formatter.timeZone = LedgerBillDates.calendar.timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1_000))
    }
}

// MARK: - Focused Single-Candidate Edit Sheet

@MainActor private struct BillCandidateEditSheet: View {
    let original: BillImportCandidate
    let metadata: LedgerMetadata
    let onSave: (BillImportCandidate) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var billType: LedgerBillKind
    @State private var amountText: String
    @State private var date: Date
    @State private var categoryId: String
    @State private var accountId: String
    @State private var note: String
    @State private var fundPurpose: LedgerPurpose?
    @State private var validationError: String?

    init(candidate: BillImportCandidate, metadata: LedgerMetadata, onSave: @escaping (BillImportCandidate) -> Void) {
        self.original = candidate
        self.metadata = metadata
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
        NavigationStack {
            Form {
                if let validationError {
                    Section {
                        Text(validationError).font(.subheadline).foregroundStyle(.red)
                    }
                }

                Section {
                    Picker("收支类型", selection: $billType) {
                        Text("支出").tag(LedgerBillKind.expense)
                        Text("收入").tag(LedgerBillKind.income)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: billType) { _, nextType in
                        if !metadata.categories.contains(where: { $0.id == categoryId && $0.type == nextType.rawValue }) {
                            categoryId = metadata.categories.first(where: { $0.type == nextType.rawValue })?.id ?? ""
                        }
                        if nextType == .income {
                            fundPurpose = nil
                        }
                    }

                    HStack(alignment: .firstTextBaseline) {
                        Text("¥").font(.title3)
                        TextField("0.00", text: $amountText)
                            .keyboardType(.decimalPad)
                            .monospacedDigit()
                            .font(.title3.weight(.semibold))
                    }
                }

                Section {
                    Picker("分类", selection: $categoryId) {
                        if categoryId.isEmpty || !availableCategories.contains(where: { $0.id == categoryId }) {
                            Text("请选择分类").tag("")
                        }
                        ForEach(availableCategories) { category in
                            Text(category.name).tag(category.id)
                        }
                    }

                    Picker("账户", selection: $accountId) {
                        if accountId.isEmpty || !metadata.accounts.contains(where: { $0.id == accountId }) {
                            Text("请选择账户").tag("")
                        }
                        ForEach(metadata.accounts) { account in
                            Text(account.name).tag(account.id)
                        }
                    }

                    DatePicker("时间", selection: $date, displayedComponents: [.date, .hourAndMinute])
                        .environment(\.calendar, LedgerBillDates.calendar)
                        .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
                }

                if billType == .expense {
                    Section("四用途资金（可选）") {
                        Picker("资金用途", selection: $fundPurpose) {
                            Text("暂不指定").tag(Optional<LedgerPurpose>.none)
                            ForEach(LedgerPurpose.allCases) { purpose in
                                Text(purpose.title).tag(Optional(purpose))
                            }
                        }
                    }
                }

                Section {
                    TextField("商户名或备注", text: $note)
                } footer: {
                    Text("来自第 \(original.imageIndex + 1) 张截图")
                }
            }
            .navigationTitle("编辑账单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private func save() {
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
        updated.date = LedgerBillDates.milliseconds(date)
        updated.categoryId = categoryId
        updated.accountId = accountId
        updated.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.fundPurpose = billType == .expense ? fundPurpose : nil
        if !original.isComplete && updated.isComplete && !original.isRefundCandidate && original.duplicateInBatch == nil && original.ledgerDuplicates.isEmpty {
            updated.selected = true
        }
        onSave(updated)
        dismiss()
    }
}
