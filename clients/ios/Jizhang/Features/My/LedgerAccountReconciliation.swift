import SwiftUI
import Combine

struct LedgerAccountReconciliationAdjustment: Decodable, Identifiable {
    let id: String
    let accountId: String
    let bookBalanceCents: Int64
    let actualBalanceCents: Int64
    let adjustmentCents: Int64
    let reason: String
    let recordedAt: Int64
    let reversedAt: Int64?
    let reversalReason: String?
    let updatedAt: Int64
}

struct LedgerAccountReconciliation: Decodable {
    let accountId: String
    let currentBalanceCents: Int64
    let accountUpdatedAt: Int64
    let items: [LedgerAccountReconciliationAdjustment]
}

@MainActor final class LedgerAccountReconciliationStore: ObservableObject {
    @Published private(set) var result: LedgerAccountReconciliation?
    @Published private(set) var busy = false
    @Published private(set) var error: String?

    func load(api: APIClient, accountId: String) async {
        guard !busy else { return }
        do {
            result = try await api.request("/accounts/" + LedgerURL.segment(accountId) + "/reconciliation")
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func create(api: APIClient, accountId: String, actualBalanceCents: Int64, reason: String) async -> Bool {
        guard !busy, let result else { return false }
        busy = true
        defer { busy = false }
        do {
            let body: JSONValue = .object([
                "actualBalanceCents": .integer(actualBalanceCents),
                "expectedBalanceCents": .integer(result.currentBalanceCents),
                "expectedUpdatedAt": .integer(result.accountUpdatedAt),
                "reason": .string(reason),
            ])
            let _: LedgerAccountReconciliationAdjustment = try await api.request(
                "/accounts/" + LedgerURL.segment(accountId) + "/reconciliation",
                method: "POST", body: body,
            )
            api.notifyLedgerChanged()
            self.result = try await api.request("/accounts/" + LedgerURL.segment(accountId) + "/reconciliation")
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func reverse(api: APIClient, accountId: String, adjustment: LedgerAccountReconciliationAdjustment) async {
        guard !busy, let result else { return }
        busy = true
        defer { busy = false }
        do {
            let body: JSONValue = .object([
                "expectedBalanceCents": .integer(result.currentBalanceCents),
                "expectedUpdatedAt": .integer(result.accountUpdatedAt),
                "reason": .string("用户撤销对账调整"),
            ])
            let _: LedgerAccountReconciliationAdjustment = try await api.request(
                "/accounts/" + LedgerURL.segment(accountId) + "/reconciliation/"
                    + LedgerURL.segment(adjustment.id) + "/reverse",
                method: "POST", body: body,
            )
            api.notifyLedgerChanged()
            self.result = try await api.request("/accounts/" + LedgerURL.segment(accountId) + "/reconciliation")
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

@MainActor struct LedgerAccountReconciliationView: View {
    let api: APIClient
    let account: LedgerAccountBalance
    @StateObject private var store = LedgerAccountReconciliationStore()
    @State private var actualText: String
    @State private var reason = ""
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    init(api: APIClient, account: LedgerAccountBalance) {
        self.api = api
        self.account = account
        _actualText = State(initialValue: LedgerFormat.money(account.balanceCents).replacingOccurrences(of: "¥", with: ""))
    }

    private var actualCents: Int64? {
        let normalized = LedgerAmountExpression.normalized(actualText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        let negative = normalized.hasPrefix("-")
        let digits = negative ? String(normalized.dropFirst()) : normalized
        guard let cents = try? LedgerTransactionDraft.cents(digits, allowingZero: true) else { return nil }
        return negative ? -cents : cents
    }

    private var deltaText: String {
        guard let actual = actualCents, let current = store.result?.currentBalanceCents else { return "输入实有余额后显示差额。" }
        let delta = actual - current
        return delta == 0 ? "差额为 0，不会改变余额。" : "将记录对账调整 " + LedgerFormat.money(delta) + "。"
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        LedgerCard {
            LedgerSectionHeading(title: "账户对账")
            if let result = store.result {
                LedgerFieldRow(title: "账面余额", value: LedgerFormat.money(result.currentBalanceCents))
                HStack {
                    Text("实有余额")
                    Spacer()
                    TextField("0.00", text: $actualText)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.decimalPad)
                        .monospacedDigit()
                        .frame(minWidth: 120)
                }
                Text(deltaText).font(.footnote).foregroundStyle(.secondary)
                TextField("原因，例如月底盘点", text: $reason)
                    .textFieldStyle(.roundedBorder)
                Button {
                    guard let actual = actualCents else { return }
                    Task { _ = await store.create(api: api, accountId: account.accountId, actualBalanceCents: actual, reason: reason) }
                } label: {
                    if store.busy { ProgressView() } else { Text("记录对账调整") }
                }
                .buttonStyle(.jizhangProminentCompact)
                .disabled(store.busy || actualCents == nil || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                ForEach(result.items) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(item.reason).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(LedgerFormat.money(item.adjustmentCents)).monospacedDigit()
                        }
                        Text(LedgerFormat.date(item.recordedAt, time: true) + " · 实有 " + LedgerFormat.money(item.actualBalanceCents))
                            .font(.caption).foregroundStyle(.secondary)
                        if let reversedAt = item.reversedAt {
                            Text("已撤销 · " + LedgerFormat.date(reversedAt, time: true))
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button("撤销这次调整") {
                                Task { await store.reverse(api: api, accountId: account.accountId, adjustment: item) }
                            }
                            .font(.footnote)
                            .disabled(store.busy)
                        }
                    }
                    .padding(.vertical, 5)
                }
            } else if store.busy {
                ProgressView("读取对账记录…")
            }
            if let error = store.error {
                Text(error).font(.footnote).foregroundStyle(palette.warningTint)
            }
        }
        .task { await store.load(api: api, accountId: account.accountId) }
        .onReceive(api.$ledgerRevision.dropFirst()) { _ in
            Task { await store.load(api: api, accountId: account.accountId) }
        }
    }
}
