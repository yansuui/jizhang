import SwiftUI
import Charts

@MainActor struct LedgerNetAssetHistoryView: View {
    @ObservedObject var api: APIClient
    var initialAccountID: String?
    var initialFilter: LedgerNetAssetHistoryFilter?
    var body: some View {
        NetAssetHistoryContent(api: api, initialFilter: initialFilter ?? .init(accountID: initialAccountID)).id(api.identity)
    }
}

private struct NetAssetHistoryRead {
    let filter: LedgerNetAssetHistoryFilter
    let value: LedgerNetAssetHistory
}
private struct NetAssetHistoryReadKey: Equatable {
    let filter: LedgerNetAssetHistoryFilter
    let revision: Int
}

@MainActor private struct NetAssetHistoryContent: View {
    @ObservedObject var api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @StateObject private var resource = LedgerResource<NetAssetHistoryRead>()
    @State private var filter: LedgerNetAssetHistoryFilter
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    init(api: APIClient, initialFilter: LedgerNetAssetHistoryFilter) {
        self.api = api
        _filter = State(initialValue: initialFilter)
    }
    private var displayed: LedgerNetAssetHistory? { resource.value.flatMap { $0.filter == filter ? $0.value : nil } }
    private var serverMonth: String {
        LedgerNetAssetHistoryFilter.month(at: resource.value?.value.calculatedAt ?? Int64(Date().timeIntervalSince1970 * 1000))
    }
    private var endMonth: String { filter.endMonth ?? serverMonth }

    var body: some View {
        List {
            Section {
                Picker("查看范围", selection: $filter.months) {
                    ForEach(Set([3, 6, 12, 24, 60, filter.months]).sorted(), id: \.self) { Text("近 \($0) 个月").tag($0) }
                }
                HStack {
                    Button { shift(-1) } label: { Label("前移", systemImage: "chevron.left") }
                        .disabled(LedgerNetAssetHistoryFilter.shifted(endMonth, by: -filter.months) == nil)
                    Spacer()
                    Text("截至 " + endMonth).font(.subheadline).monospacedDigit()
                    Spacer()
                    Button { shift(1) } label: { Label("后移", systemImage: "chevron.right") }.disabled(endMonth >= serverMonth)
                }.buttonStyle(.borderless)
                if filter.endMonth != nil { Button("回到当前月份") { filter.endMonth = nil } }
                Picker("账户", selection: $filter.accountID) {
                    Text("当前计入资产的账户").tag(String?.none)
                    ForEach(resource.value?.value.availableAccounts ?? []) { account in
                        Text(account.name + (account.disabled ? "（已停用）" : "") + (account.includeInAssets ? "" : "（未计入总览）")).tag(Optional(account.id))
                    }
                    if let id = filter.accountID, !(resource.value?.value.availableAccounts.contains { $0.id == id } ?? false) {
                        Text("所选账户").tag(Optional(id))
                    }
                }
                Text("按北京时间月末回溯，当前月份截至本次读取时刻。沿用当前账户范围，停用账户仍计入；单独选择账户时可查看未计入总览的账户。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.jizhangThemedRow()

            if let error = resource.error {
                Section {
                    LedgerErrorView(message: error, showingPrevious: displayed != nil) { Task { await load() } }
                }.jizhangThemedRow()
            }
            if resource.loading { LedgerLoadingView(title: "正在读取净资产历史…") }
            if let value = displayed {
                if !value.complete {
                    Section("历史数据不完整") {
                        ForEach(value.warnings, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                    }.jizhangThemedRow()
                }
                Section("所选区间") {
                    metric("期初净资产", value.opening.netCents)
                    metric("期末净资产", value.closing.netCents)
                    metric("区间变动", value.changeCents)
                    metric("期末总资产", value.closing.assetsCents)
                    metric("期初负债", value.opening.liabilitiesCents)
                    metric("期末负债", value.closing.liabilitiesCents)
                    Text("净资产 = 各账户正余额合计 − 负余额绝对值合计。区间变动包含转入转出及对账调整，不等于收支结余。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.jizhangThemedRow()
                Section("净资产趋势") {
                    if privacy.isBalanceHidden {
                        Label("金额与曲线已隐藏", systemImage: "eye.slash").foregroundStyle(.secondary)
                    } else {
                        historyChart(value)
                    }
                    if value.contributions.isEmpty { Text("当前范围没有计入资产的账户，可在账户管理中设置。").font(.footnote).foregroundStyle(.secondary) }
                }.jizhangThemedRow()
                Section("月末明细 · 历史回溯参考") {
                    ForEach(value.points.reversed()) { point in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(point.month + (point.at == value.calculatedAt ? " · 截至当前" : " · 月末")).font(.headline)
                            metric("净资产", point.netCents)
                            metric("总资产", point.assetsCents)
                            metric("负债", point.liabilitiesCents)
                            if !privacy.isBalanceHidden, let count = point.missingPriceCount, count > 0 {
                                Text("有 \(count) 项持仓缺价，按剩余成本暂计。").font(.caption).foregroundStyle(.secondary)
                            }
                            if !point.complete { Text("数据不完整").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }.jizhangThemedRow()
                Section("账户贡献") {
                    ForEach(value.contributions) { account in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(account.name + (account.disabled ? " · 已停用" : "")).font(.headline)
                            metric("期初余额", account.openingBalanceCents)
                            metric("期末余额", account.closingBalanceCents)
                            metric("区间变动", account.changeCents)
                            Text("期初生效日期未留存").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.jizhangThemedRow()
                Section("当前账面 · 与账户页核对") {
                    metric("当前净资产", value.current.netCents)
                    metric("当前总资产", value.current.assetsCents)
                    metric("当前负债", value.current.liabilitiesCents)
                    Text("当前账面包含全部已记账记录。选择全部计入资产的账户时，与账户总览口径一致。").font(.footnote).foregroundStyle(.secondary)
                    if value.futureEntryCount > 0 {
                        Text("包含 \(value.futureEntryCount) 条未来日期记录，净影响 " + money(value.futureNetCents) + "。历史曲线仅计入对应时点前的记录。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }.jizhangThemedRow()
            }
        }
        .jizhangThemedList()
        .navigationTitle("净资产历史趋势")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: NetAssetHistoryReadKey(filter: filter, revision: api.ledgerRevision)) { await load() }
        .refreshable { await load() }
    }

    private func historyChart(_ value: LedgerNetAssetHistory) -> some View {
        let palette = preset.palette(for: colorScheme)
        return Chart(value.points) { point in
            LineMark(x: .value("月份", point.month), y: .value("净资产（元）", Double(point.netCents) / 100))
                .foregroundStyle(palette.readableTint(palette.accent, minimumContrast: 4.5))
            PointMark(x: .value("月份", point.month), y: .value("净资产（元）", Double(point.netCents) / 100))
                .foregroundStyle(palette.readableTint(palette.accent, minimumContrast: 4.5))
        }
        .frame(height: 220)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("净资产趋势图，准确金额见月末明细")
    }
    private func metric(_ title: String, _ cents: Int64) -> some View {
        LabeledContent(title, value: money(cents)).monospacedDigit().privacySensitive()
    }
    private func money(_ cents: Int64) -> String { privacy.isBalanceHidden ? "••••" : LedgerFormat.wrappingMoney(cents) }
    private func shift(_ amount: Int) {
        guard let next = LedgerNetAssetHistoryFilter.shifted(endMonth, by: amount), next <= serverMonth else { return }
        filter.endMonth = next
    }
    private func load() async {
        let requested = filter
        await resource.load {
            do {
                let value: LedgerNetAssetHistory = try await api.request(LedgerURL.path("/accounts/net-asset-history", requested.fields))
                do { return NetAssetHistoryRead(filter: requested, value: try value.validated(for: requested)) }
                catch { throw APIError.invalidResponse }
            } catch let error as APIError where error.status == 404 {
                throw APIError(status: 404, code: "NET_ASSET_HISTORY_UNAVAILABLE", message: "净资产历史暂不可用，请升级服务端；若所选账户已删除，请切回全部账户。")
            }
        }
    }
}
