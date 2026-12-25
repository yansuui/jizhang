import SwiftUI

/// One fund-purpose write for one bill. The exact body is kept so an unknown outcome can be
/// retried as the same operation instead of writing a second purpose revision.
struct LedgerPurposeAssignment: Equatable {
    let transactionId: String
    let purpose: LedgerPurpose
    let operationId: String
    let body: JSONValue

    init(transactionId: String, purpose: LedgerPurpose, facts: LedgerBillPurposeSnapshot.Facts,
         operationId: String = UUID().uuidString.lowercased()) {
        self.transactionId = transactionId
        self.purpose = purpose
        self.operationId = operationId
        self.body = .object([
            "operationId": .string(operationId),
            "fundPurpose": .string(purpose.rawValue),
            "expectedFundPurposeRevision": .integer(facts.fundPurposeRevision),
            "expectedTransactionToken": .string(facts.transactionToken)
        ])
    }

    static func isAmbiguous(_ error: Error) -> Bool {
        guard let failure = error as? APIError else { return true }
        return !failure.isDefinitiveWriteRejection
    }
}

/// Bills the four-purpose summary cannot split because their 资金用途 is still empty.
/// The endpoint has no purpose filter, so matching rows are selected from authoritative pages.
@MainActor final class LedgerUnclassifiedBillsStore: ObservableObject {
    @Published private(set) var items: [LedgerTransaction] = []
    @Published private(set) var metadata = LedgerMetadata.empty
    @Published private(set) var loading = false
    @Published private(set) var loadingMore = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var error: String?
    @Published private(set) var assigning: String?
    @Published private(set) var rowErrors: [String: String] = [:]
    @Published private(set) var needsRetry: Set<String> = []
    /// Bills looked at, so an empty page cannot be mistaken for "everything is classified".
    @Published private(set) var scanned = 0
    private let pageSize = 100
    private var offset = 0
    private var total = 0
    private var pending: [String: LedgerPurposeAssignment] = [:]
    private var generation = 0
    private var owner: UUID?

    private func claim(_ api: APIClient) -> Bool {
        guard owner == nil || owner == api.identity else { return false }
        owner = api.identity
        return true
    }

    var hasMore: Bool { offset < total }

    func reload(api: APIClient) async {
        guard claim(api) else { return }
        generation += 1
        let ticket = generation
        loading = true
        loadingMore = false
        error = nil
        rowErrors = [:]
        offset = 0
        total = 0
        scanned = 0
        defer { if generation == ticket { loading = false } }
        do {
            let names = try await LedgerMetadata.load(api: api)
            guard generation == ticket, !Task.isCancelled else { return }
            metadata = names
            var found: [LedgerTransaction] = []
            // Keep paging while the sampled range holds nothing to classify, so the screen does
            // not claim completion after one unrepresentative page.
            while found.isEmpty {
                let expected = offset
                let page: LedgerTransactionPage = try await api.request(LedgerBillQuery().path(offset: expected, limit: pageSize))
                try page.validate(expectedOffset: expected, expectedLimit: pageSize)
                guard generation == ticket, !Task.isCancelled else { return }
                total = page.total
                offset += page.items.count
                scanned += page.items.count
                found = page.items.filter(\.isUnclassifiedForFunds)
                if page.items.isEmpty || offset >= total { break }
            }
            guard generation == ticket else { return }
            items = found
            hasLoaded = true
        } catch is CancellationError {
        } catch {
            guard generation == ticket else { return }
            self.error = error.localizedDescription
        }
    }

    func loadMore(api: APIClient) async {
        guard claim(api), hasMore, !loading, !loadingMore else { return }
        let ticket = generation
        loadingMore = true
        error = nil
        defer { if generation == ticket { loadingMore = false } }
        do {
            var found: [LedgerTransaction] = []
            while found.isEmpty && offset < total {
                let expected = offset
                let page: LedgerTransactionPage = try await api.request(LedgerBillQuery().path(offset: expected, limit: pageSize))
                try page.validate(expectedOffset: expected, expectedLimit: pageSize)
                guard generation == ticket, !Task.isCancelled else { return }
                guard page.total == total, !page.items.isEmpty else { throw LedgerDataError.changedPage }
                offset += page.items.count
                scanned += page.items.count
                let known = Set(items.map(\.id))
                found = page.items.filter { $0.isUnclassifiedForFunds && !known.contains($0.id) }
            }
            guard generation == ticket else { return }
            items.append(contentsOf: found)
        } catch is CancellationError {
        } catch {
            guard generation == ticket else { return }
            self.error = error.localizedDescription
        }
    }

    func assign(_ purpose: LedgerPurpose, to bill: LedgerTransaction, api: APIClient) async {
        guard claim(api), assigning == nil else { return }
        if let retained = pending[bill.id] { await submit(retained, for: bill, api: api); return }
        assigning = bill.id
        rowErrors[bill.id] = nil
        do {
            let snapshot: LedgerBillPurposeSnapshot = try await api.request(
                "/financial-planning/bill-purposes/" + LedgerURL.segment(bill.id))
            try Task.checkCancellation()
            guard snapshot.billPurpose.transactionId == bill.id else { throw LedgerDataError.invalidResponse }
            let assignment = LedgerPurposeAssignment(transactionId: bill.id, purpose: purpose, facts: snapshot.billPurpose)
            assigning = nil
            await submit(assignment, for: bill, api: api)
        } catch is CancellationError {
            assigning = nil
        } catch {
            assigning = nil
            rowErrors[bill.id] = error.localizedDescription
        }
    }

    /// Replays a frozen assignment after an unknown outcome; the operation id makes it idempotent.
    func retry(_ bill: LedgerTransaction, api: APIClient) async {
        guard claim(api), assigning == nil, let retained = pending[bill.id] else { return }
        await submit(retained, for: bill, api: api)
    }

    /// Drops a row once another surface finished converting or classifying it.
    func forget(_ id: String) { items.removeAll { $0.id == id } }

    private func submit(_ assignment: LedgerPurposeAssignment, for bill: LedgerTransaction, api: APIClient) async {
        assigning = bill.id
        rowErrors[bill.id] = nil
        pending[bill.id] = assignment
        defer { assigning = nil }
        do {
            let saved: LedgerTransaction = try await api.request("/transactions/" + LedgerURL.segment(bill.id),
                                                                 method: "PATCH", body: assignment.body)
            guard saved.id == bill.id, saved.fundPurpose == assignment.purpose else {
                throw LedgerDataError.invalidResponse
            }
            pending[bill.id] = nil
            needsRetry.remove(bill.id)
            items.removeAll { $0.id == bill.id }
            api.notifyLedgerChanged()
        } catch is CancellationError {
            needsRetry.insert(bill.id)
            rowErrors[bill.id] = "提交已中断，结果尚未确认。请重试同一请求，不会重复归类。"
        } catch {
            if LedgerPurposeAssignment.isAmbiguous(error) {
                pending[bill.id] = assignment
                needsRetry.insert(bill.id)
                rowErrors[bill.id] = "提交结果尚未确认。请点「重试」用同一请求核实，或下拉刷新列表再判断。"
            } else {
                pending[bill.id] = nil
                needsRetry.remove(bill.id)
                rowErrors[bill.id] = error.localizedDescription
            }
        }
    }
}

extension LedgerTransaction {
    /// Mirrors the summary's rule: live rows only. An expense awaits its single purpose; ordinary
    /// income awaits the ratio split only while the server has not confirmed it. A refund never
    /// belongs here, and an income whose confirmed flag is absent or false (for example after the
    /// server expires a stale allocation) becomes pending again.
    var isUnclassifiedForFunds: Bool {
        guard !isRefund, fundPurpose == nil else { return false }
        switch type {
        case .expense: return true
        case .income: return fundIncomeAllocated != true
        }
    }
}

@MainActor struct LedgerUnclassifiedBillsView: View {
    @ObservedObject var api: APIClient
    @StateObject private var store = LedgerUnclassifiedBillsStore()
    @StateObject private var allocation = LedgerIncomeAllocationStore()
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        List {
            Section {
                Text("这些账单还没有选择「资金用途」，四用途余额只能按已归类的部分统计。支出选一个用途后，它会立即计入对应用途。")
                    .font(.footnote).foregroundStyle(.secondary).jizhangThemedRow()
                Text("收入行点「按当前比例拆四份」：按当前比例拆进四用途，但不会记成工资，也不出现在工资记录里。退款在计划页「退款待核对」中处理。")
                    .font(.caption).foregroundStyle(.secondary).jizhangThemedRow()
                if store.scanned > 0 {
                    Text("已检查 \(store.scanned) 笔账单，找到 \(store.items.count) 笔未归类。")
                        .font(.caption).foregroundStyle(.secondary).jizhangThemedRow()
                }
            }
            if store.loading && !store.hasLoaded { LedgerLoadingView(title: "正在读取未归类账单…").jizhangThemedRow() }
            if let error = store.error {
                LedgerErrorView(message: error, showingPrevious: !store.items.isEmpty) {
                    Task { await store.reload(api: api) }
                }.jizhangThemedRow()
            }
            if store.hasLoaded && store.items.isEmpty && store.error == nil && !store.hasMore {
                LedgerEmptyView(title: "没有未归类账单",
                                message: "所有账单都已选好资金用途，四用途余额可以按已归类部分统计。",
                                symbol: "checkmark.seal").jizhangThemedRow()
            }
            ForEach(store.items) { bill in
                VStack(alignment: .leading, spacing: 10) {
                    LedgerTransactionRow(transaction: bill, metadata: store.metadata)
                    if bill.type == .income {
                        LedgerAllocationAction(api: api, bill: bill, store: allocation) {
                            store.forget(bill.id)
                        }
                    } else if store.needsRetry.contains(bill.id) {
                        Button { Task { await store.retry(bill, api: api) } } label: {
                            Label("重试上次提交", systemImage: "arrow.clockwise").font(.footnote)
                        }.buttonStyle(.jizhangSecondaryCompact).disabled(store.assigning != nil)
                    } else {
                        LedgerPurposeChoices(busy: store.assigning != nil) { purpose in
                            Task { await store.assign(purpose, to: bill, api: api) }
                        }
                    }
                    if store.assigning == bill.id {
                        HStack(spacing: 6) {
                            ProgressView()
                            Text("正在保存…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let message = store.rowErrors[bill.id] {
                        Text(message).font(.caption).foregroundStyle(palette.warningTint)
                    }
                }.padding(.vertical, 4).jizhangThemedRow()
            }
            if store.hasMore {
                Button { Task { await store.loadMore(api: api) } } label: {
                    HStack {
                        Spacer()
                        if store.loadingMore { ProgressView() } else { Text("继续查找未归类账单") }
                        Spacer()
                    }
                }.buttonStyle(.jizhangSecondary).disabled(store.loading || store.loadingMore).jizhangThemedRow()
            }
        }
        .jizhangThemedList().navigationTitle("未归类账单")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.reload(api: api) }
        .task { if !store.hasLoaded { await store.reload(api: api) } }
        .onChange(of: api.ledgerRevision) { _, _ in Task { await store.reload(api: api) } }
    }
}

@MainActor private struct LedgerPurposeChoices: View {
    let busy: Bool
    let choose: (LedgerPurpose) -> Void
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var columns: [GridItem] {
        [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(LedgerPurpose.allCases) { purpose in
                Button { choose(purpose) } label: {
                    Label(purpose.title, systemImage: purpose.symbol)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.readableTint(palette.purposeColor(purpose), on: palette.elevatedRow, minimumContrast: 4.5))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.horizontal, 8)
                        .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.98))
                .disabled(busy)
                .accessibilityLabel("归入" + purpose.title)
                .accessibilityHint("将这笔支出归入" + purpose.title)
            }
        }
    }
}
