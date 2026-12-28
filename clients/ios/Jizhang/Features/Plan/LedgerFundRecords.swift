import SwiftUI

/// Failed reads, unallocated sources and confirmed shares have different terminal states.
enum LedgerFundShareState: Equatable {
    case loading
    case allocated(amount: Int64, bps: Int64, grouped: Bool)
    case unallocated, unavailable(String), failed(String)
}

/// Record pages are evidence, not a substitute for the server's authoritative summary.
@MainActor final class LedgerFundRecordsStore: ObservableObject {
    let purpose: LedgerPurpose
    @Published private(set) var allocations: [PlanSalary] = []
    @Published private(set) var bills: [LedgerTransaction] = []
    @Published private(set) var metadata = LedgerMetadata.empty
    @Published private(set) var shares: [String: Int64] = [:]
    @Published private(set) var sharesBps: [String: Int64] = [:]
    @Published private(set) var shareStates: [String: LedgerFundShareState] = [:]
    @Published private(set) var readingShares: Set<String> = []
    @Published private(set) var shareRevision = 0
    @Published private(set) var allocationsError: String?
    @Published private(set) var billsError: String?
    @Published private(set) var metadataError: String?
    @Published private(set) var allocationsLoaded = false
    @Published private(set) var billsLoaded = false
    @Published private(set) var loading = false
    @Published private(set) var loadingMore = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var scanned = 0
    private let pageSize = 100
    private var offset = 0
    private var total = 0
    private var generation = 0
    private var owner: UUID?
    var hasMore: Bool { offset < total }
    var error: String? { allocationsError ?? billsError ?? metadataError }
    init(purpose: LedgerPurpose) { self.purpose = purpose }

    @discardableResult func claim(_ api: APIClient) -> Bool {
        guard owner == nil || owner == api.identity else { return false }
        owner = api.identity
        return true
    }

    func load(api: APIClient) async {
        guard claim(api) else { return }
        generation += 1
        let ticket = generation
        loading = true; loadingMore = false
        allocationsError = nil; billsError = nil; metadataError = nil
        offset = 0; total = 0; scanned = 0
        // Refresh invalidates cached shares; old in-flight reads may not reinsert them.
        shares = [:]; sharesBps = [:]; shareStates = [:]; readingShares = []
        shareRevision += 1
        defer { if generation == ticket { loading = false } }
        async let names: Void = loadMetadata(api: api, ticket: ticket)
        async let salaries: Void = loadAllocations(api: api, ticket: ticket)
        async let transactions: Void = loadBills(api: api, ticket: ticket)
        _ = await (names, salaries, transactions)
        guard generation == ticket, !Task.isCancelled else { return }
        hasLoaded = allocationsLoaded || billsLoaded
    }

    private func loadMetadata(api: APIClient, ticket: Int) async {
        do {
            let value = try await LedgerMetadata.load(api: api)
            guard generation == ticket, !Task.isCancelled else { return }
            metadata = value
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            metadataError = "账户和分类名称暂时无法读取。" + error.localizedDescription
        }
    }

    private func loadAllocations(api: APIClient, ticket: Int) async {
        do {
            let page: LedgerPage<PlanSalary> = try await api.request("/salaries")
            for salary in page.items { try salary.validate() }
            guard Set(page.items.map(\.id)).count == page.items.count else { throw LedgerDataError.invalidResponse }
            guard generation == ticket, !Task.isCancelled else { return }
            allocations = page.items; allocationsLoaded = true
            for salary in page.items where salary.fundGrant != nil { installShare(salary) }
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            allocationsError = error.localizedDescription
        }
    }

    private func loadBills(api: APIClient, ticket: Int) async {
        do {
            let first: LedgerTransactionPage = try await api.request(LedgerBillQuery().path(offset: 0, limit: pageSize))
            try first.validate(expectedOffset: 0, expectedLimit: pageSize)
            guard generation == ticket, !Task.isCancelled else { return }
            total = first.total; offset = first.items.count; scanned = first.items.count
            var found = first.items.filter { $0.fundPurpose == purpose }
            // Keep scanning until there is evidence or the authoritative page range ends.
            while found.isEmpty && offset < total {
                let expected = offset
                let next: LedgerTransactionPage = try await api.request(LedgerBillQuery().path(offset: expected, limit: pageSize))
                try next.validate(expectedOffset: expected, expectedLimit: pageSize)
                guard generation == ticket, !Task.isCancelled else { return }
                guard next.total == total, !next.items.isEmpty else { throw LedgerDataError.changedPage }
                offset += next.items.count; scanned += next.items.count
                found = next.items.filter { $0.fundPurpose == purpose }
            }
            bills = found; billsLoaded = true
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            billsError = error.localizedDescription
        }
    }

    func loadMore(api: APIClient) async {
        guard claim(api), hasMore, !loading, !loadingMore else { return }
        let ticket = generation
        loadingMore = true; billsError = nil
        defer { if generation == ticket { loadingMore = false } }
        do {
            var found: [LedgerTransaction] = []
            while found.isEmpty && offset < total {
                let expected = offset
                let page: LedgerTransactionPage = try await api.request(LedgerBillQuery().path(offset: expected, limit: pageSize))
                try page.validate(expectedOffset: expected, expectedLimit: pageSize)
                guard generation == ticket, !Task.isCancelled else { return }
                guard page.total == total, !page.items.isEmpty else { throw LedgerDataError.changedPage }
                offset += page.items.count; scanned += page.items.count
                let known = Set(bills.map(\.id))
                found = page.items.filter { $0.fundPurpose == purpose && !known.contains($0.id) }
            }
            guard generation == ticket, !Task.isCancelled else { return }
            bills.append(contentsOf: found)
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            billsError = error.localizedDescription
        }
    }

    func loadShare(for salary: PlanSalary, api: APIClient, retry: Bool = false) async {
        guard claim(api), !readingShares.contains(salary.id), retry || shareStates[salary.id] == nil else { return }
        let ticket = generation
        readingShares.insert(salary.id); shareStates[salary.id] = .loading
        defer {
            if generation == ticket {
                readingShares.remove(salary.id)
                if shareStates[salary.id] == .loading { shareStates[salary.id] = nil }
            }
        }
        do {
            let detail: PlanSalary = try await api.request("/salaries/" + LedgerURL.segment(salary.id))
            try detail.validate()
            guard detail.id == salary.id else { throw LedgerDataError.invalidResponse }
            guard generation == ticket, !Task.isCancelled else { return }
            installShare(detail)
        } catch {
            guard generation == ticket else { return }
            if Task.isCancelled { shareStates[salary.id] = nil }
            else {
                shares[salary.id] = nil; sharesBps[salary.id] = nil
                shareStates[salary.id] = .failed(error.localizedDescription)
            }
        }
    }

    private func installShare(_ salary: PlanSalary) {
        shares[salary.id] = nil; sharesBps[salary.id] = nil
        guard let grant = salary.fundGrant else { shareStates[salary.id] = .unallocated; return }
        guard grant.status == "active" else {
            shareStates[salary.id] = .unavailable(grant.status == "inactive" ? "分配已停用" : "分配状态待核对")
            return
        }
        shares[salary.id] = grant.targets[purpose]; sharesBps[salary.id] = grant.ratiosBps[purpose]
        shareStates[salary.id] = .allocated(amount: grant.targets[purpose], bps: grant.ratiosBps[purpose],
            grouped: grant.grantId.hasPrefix("legacy-group:"))
    }

    func shareText(_ salary: PlanSalary) -> String {
        switch shareStates[salary.id] {
        case .loading: return "读取中…"
        case .allocated(let amount, _, let grouped): return grouped ? "合并分配" : "+" + LedgerFormat.money(amount)
        case .unallocated: return "未分配"
        case .unavailable(let message): return message
        case .failed: return "读取失败"
        case nil: return "待核对"
        }
    }
    func shareCaption(_ salary: PlanSalary) -> String {
        switch shareStates[salary.id] {
        case .allocated(let amount, let bps, let grouped):
            return grouped ? " · 合并组本类 " + LedgerFormat.money(amount) + "（" + LedgerFormat.ratio(bps: bps) + "）"
                : " · 本类 " + LedgerFormat.ratio(bps: bps)
        case .unallocated: return " · 尚未计入本类"
        case .failed, .unavailable: return " · 请核对分配记录"
        case .loading: return " · 正在读取确认时的比例"
        case nil: return ""
        }
    }
}

/// Refresh the top balance and both lists independently, without a ledger mutation.
enum LedgerFundRefresh {
    @MainActor static func reload(summary: LedgerResource<LedgerFundSummary>, records: LedgerFundRecordsStore, api: APIClient) async {
        guard records.claim(api) else { return }
        async let balance: Void = summary.load {
            let value: LedgerFundSummary = try await api.request("/financial-funds/summary")
            try value.validate()
            return value
        }
        async let rows: Void = records.load(api: api)
        _ = await (balance, rows)
    }
}

@MainActor struct LedgerFundDetailView: View {
    @ObservedObject var api: APIClient
    let purpose: LedgerPurpose
    let summary: LedgerFundSummary
    @StateObject private var records: LedgerFundRecordsStore
    @StateObject private var liveSummary = LedgerResource<LedgerFundSummary>()
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var current: LedgerFundSummary { liveSummary.value ?? summary }

    init(api: APIClient, purpose: LedgerPurpose, summary: LedgerFundSummary) {
        self.api = api
        self.purpose = purpose
        self.summary = summary
        _records = StateObject(wrappedValue: LedgerFundRecordsStore(purpose: purpose))
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Label(purpose.title, systemImage: purpose.symbol).font(.headline)
                        .foregroundStyle(palette.readableTint(palette.purposeColor(purpose), minimumContrast: 4.5))
                    Text(purpose.examples).font(.subheadline).foregroundStyle(.secondary)
                    PlanMoneyText(cents: current.balances[purpose], font: .system(.largeTitle, design: .rounded).weight(.semibold),
                                  color: current.balances[purpose] < 0 ? palette.warningTint : .primary)
                    Text(current.coverage.complete ? "当前累计余额" : "已确认部分的暂计余额，仍有数据待核对")
                        .font(.footnote).foregroundStyle(.secondary)
                    if current.fundingCents(for: purpose) > 0 {
                        CursorProgressBar(progress: current.remainingFundingRatio(for: purpose),
                                          tint: palette.purposeColor(purpose))
                            .accessibilityLabel("余额占累计计入金额的比例")
                    }
                    Text("累计计入 " + LedgerFormat.wrappingMoney(current.fundingCents(for: purpose)))
                        .font(.subheadline).monospacedDigit().privacySensitive()
                    if liveSummary.loading { ProgressView("更新累计余额…").font(.caption) }
                }.padding(.vertical, 12).jizhangThemedRow()
            }
            if let error = liveSummary.error {
                LedgerErrorView(message: "累计余额：" + error, showingPrevious: true) { Task { await refresh() } }.jizhangThemedRow()
            }
            Section("累计构成") {
                LedgerFieldRow(title: "按比例分配（含普通收入）", value: LedgerFormat.money(current.totals.funded[purpose])).jizhangThemedRow()
                LedgerFieldRow(title: "单用途已归类收入", value: LedgerFormat.money(current.totals.income[purpose])).jizhangThemedRow()
                LedgerFieldRow(title: "原始支出", value: LedgerFormat.money(current.totals.grossSpent[purpose])).jizhangThemedRow()
                LedgerFieldRow(title: "已确认归属退款", value: LedgerFormat.money(current.totals.refunded[purpose])).jizhangThemedRow()
            }
            if records.loading && !records.hasLoaded { LedgerLoadingView(title: "正在读取这一类的记录…").jizhangThemedRow() }
            if let error = records.metadataError {
                LedgerErrorView(message: error, showingPrevious: records.hasLoaded) { Task { await refresh() } }.jizhangThemedRow()
            }
            Section {
                if let error = records.allocationsError {
                    LedgerErrorView(message: error, showingPrevious: !records.allocations.isEmpty) { Task { await refresh() } }.jizhangThemedRow()
                } else if records.allocations.isEmpty && records.allocationsLoaded {
                    Text("还没有工资分配记录。普通收入的比例分配计入上方累计构成，原单仍留在账单中。")
                        .font(.footnote).foregroundStyle(.secondary).jizhangThemedRow()
                }
                ForEach(records.allocations) { salary in
                    VStack(alignment: .leading, spacing: 6) {
                      VStack(alignment: .leading, spacing: 5) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(salary.note.isEmpty ? "收入分配" : salary.note).lineLimit(2)
                            Text(LedgerFormat.date(salary.date) + records.shareCaption(salary))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if case .allocated(let amount, _, false) = records.shareStates[salary.id] {
                            PlanMoneyText(cents: amount, font: .headline, color: palette.incomeTint)
                        } else {
                            Text(records.shareText(salary)).foregroundStyle(shareInk(salary, palette: palette))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                      }
                      if case .failed(let message) = records.shareStates[salary.id] {
                          Text(message).font(.caption).foregroundStyle(palette.warningTint)
                          Button("重试读取分配") { Task { await records.loadShare(for: salary, api: api, retry: true) } }
                              .buttonStyle(.jizhangSecondaryCompact)
                      }
                    }
                    .jizhangThemedRow()
                    .task(id: records.shareRevision) { await records.loadShare(for: salary, api: api) }
                }
            } header: {
                Text("工资分配记录 · \(records.allocations.count)")
            } footer: {
                Text("只显示最近的工资记录，普通收入不转成工资。历史合并分配显示整组金额，不是每笔工资各自的金额。")
            }
            Section {
                if let error = records.billsError {
                    LedgerErrorView(message: error, showingPrevious: !records.bills.isEmpty) { Task { await refresh() } }.jizhangThemedRow()
                } else if records.bills.isEmpty && records.billsLoaded && !records.hasMore {
                    Text("还没有归到这一类的账单。记账时选「\(purpose.title)」作为资金用途就会出现在这里。")
                        .font(.footnote).foregroundStyle(.secondary).jizhangThemedRow()
                }
                ForEach(records.bills) { bill in
                    LedgerTransactionRow(transaction: bill, metadata: records.metadata).jizhangThemedRow()
                }
                if records.hasMore {
                    Button { Task { await records.loadMore(api: api) } } label: {
                        HStack {
                            Spacer()
                            if records.loadingMore { ProgressView() } else { Text("继续查找这一类账单") }
                            Spacer()
                        }
                    }.buttonStyle(.jizhangSecondary).disabled(records.loading || records.loadingMore).jizhangThemedRow()
                }
            } header: {
                Text("本类已归类账单 · \(records.bills.count)")
            } footer: {
                Text("显示资金用途选了「\(purpose.title)」的账单，列表不是余额计算依据。已检查 \(records.scanned) 笔账单。")
            }
            Section {
                Text("资金余额按累计记录持续结转。账户转账不计收支，退款依据服务端确认的分配或归属计入。")
                    .font(.footnote).foregroundStyle(.secondary).jizhangThemedRow()
                Text("数据时间：" + LedgerFormat.date(current.asOf, time: true))
                    .font(.caption).foregroundStyle(.secondary).jizhangThemedRow()
            }
        }.jizhangThemedList().navigationTitle(purpose.title).navigationBarTitleDisplayMode(.inline)
            .refreshable { await refresh() }
            .task { await refresh() }
            .onChange(of: api.ledgerRevision) { _, _ in Task { await refresh() } }
    }
    private func refresh() async { await LedgerFundRefresh.reload(summary: liveSummary, records: records, api: api) }
    private func shareInk(_ salary: PlanSalary, palette: AppThemePalette) -> Color {
        switch records.shareStates[salary.id] {
        case .allocated: return palette.incomeTint
        case .failed, .unavailable: return palette.warningTint
        default: return .secondary
        }
    }
}
