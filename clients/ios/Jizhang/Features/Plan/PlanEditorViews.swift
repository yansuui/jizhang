import SwiftUI

@MainActor struct PlanSalaryEditor: View {
    let api: APIClient
    @ObservedObject var state: PlanEditorState
    @ObservedObject private var mutation: PlanMutation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    init(api: APIClient, state: PlanEditorState) {
        self.api = api; self.state = state; self.mutation = state.mutation
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("工资金额（元）") {
                        TextField("0.00", text: $state.amount).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .accessibilityLabel("工资金额，元").accessibilityIdentifier("plan.income.amount")
                    }.jizhangThemedRow()
                    Picker("到账账户", selection: $state.accountId) {
                        if state.accountId.isEmpty { Text("请选择账户").tag("") }
                        ForEach(state.accounts) { Text($0.name).tag($0.id) }
                    }.jizhangThemedRow()
                    DatePicker("工资日期（北京时间）", selection: $state.date,
                        in: Date(timeIntervalSince1970: 0)...Date.distantFuture, displayedComponents: .date)
                        .environment(\.calendar, LedgerBillDates.calendar).environment(\.timeZone, LedgerBillDates.calendar.timeZone)
                        .jizhangThemedRow()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("备注（可选）").font(.caption).foregroundStyle(.secondary)
                        TextField("工资说明", text: $state.note, axis: .vertical).lineLimit(2...4).accessibilityLabel("工资备注")
                    }.jizhangThemedRow()
                } header: { Text("新增工资") } footer: {
                    Text("确认后将写入工资记录，并按下方比例分配。普通收入请选择「新增收入 → 记普通收入」，已记账的收入可直接在原账单中分配。")
                }.disabled(mutation.locked)
                if let config = state.config {
                    Section("本次使用的比例") {
                        PlanRatioRows(ratios: config.ratiosBps)
                        Text("分配金额由服务器精确计算。确认后的记录保留本次比例。")
                            .font(.footnote).foregroundStyle(.secondary).jizhangThemedRow()
                    }
                }
                if state.accounts.isEmpty && !state.loading && state.error == nil {
                    Text("请先添加可用的到账账户。").foregroundStyle(palette.warningTint).jizhangThemedRow()
                }
                if !state.amount.isEmpty && (PlanInput.hundredths(state.amount) ?? 0) <= 0 {
                    Text("请输入大于 0 的金额，最多两位小数。").foregroundStyle(palette.warningTint).jizhangThemedRow()
                }
                editorStatus
                Section {
                    Button {
                        Task {
                            guard let request = mutation.pending ?? state.salaryRequest else { return }
                            if await mutation.submit(request, api: api) { state.didCreateSalary(); dismiss() }
                        }
                    } label: {
                        HStack {
                            if mutation.busy { ProgressView().tint(palette.readableTint(palette.accent, on: palette.elevatedRow, minimumContrast: 4.5)) }
                            Text(mutation.pending == nil ? "确认工资并分配" : "核对结果并重试")
                        }
                    }.buttonStyle(.jizhangProminent)
                        .disabled(mutation.busy || state.loading || mutation.conflict ||
                            (mutation.pending == nil && (state.salaryRequest == nil || state.error != nil)))
                        .accessibilityIdentifier("plan.income.confirm").jizhangThemedRow()
                }
            }
            .jizhangThemedList().jizhangDecimalKeyboardToolbar()
            .navigationTitle("记工资").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(mutation.busy) } }
            .interactiveDismissDisabled(mutation.busy)
            .task { await state.load(api: api) }
        }
    }

    @ViewBuilder private var editorStatus: some View {
        if state.loading || mutation.busy {
            ProgressView(state.loading ? "读取当前设置…" : "正在核对保存结果…").jizhangThemedRow()
        }
        if let error = state.error ?? mutation.error {
            Section {
                Text(error).foregroundStyle(palette.warningTint).jizhangThemedRow()
                if !mutation.locked {
                    Button("重新读取比例和账户（保留草稿）") { Task { await state.load(api: api) } }
                        .buttonStyle(.jizhangSecondary).jizhangThemedRow()
                }
            }
        }
        if mutation.pending != nil && !mutation.busy {
            Text("原请求已保留，重试使用同一操作编号，不会重复记入。请勿重复登记这笔工资。")
                .font(.footnote).foregroundStyle(.secondary).jizhangThemedRow()
        }
    }
}

@MainActor struct PlanRatioEditor: View {
    let api: APIClient
    @ObservedObject var state: PlanEditorState
    @ObservedObject private var mutation: PlanMutation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    init(api: APIClient, state: PlanEditorState) {
        self.api = api; self.state = state; self.mutation = state.mutation
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(LedgerPurpose.allCases) { purpose in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(purpose.title, systemImage: purpose.symbol)
                                    .foregroundStyle(palette.readableTint(palette.purposeColor(purpose), minimumContrast: 4.5))
                                Spacer(minLength: 8)
                                TextField("0", text: Binding(get: { state.ratios[purpose] ?? "" }, set: { state.ratios[purpose] = $0 }))
                                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                                    .frame(minWidth: 64, idealWidth: 84, maxWidth: 110)
                                    .accessibilityLabel(purpose.title + "百分比")
                                Text("%").foregroundStyle(.secondary)
                            }
                            if let current = state.config?.ratiosBps[purpose] {
                                Text(changeDescription(purpose, current: current)).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }.jizhangThemedRow()
                    }
                } header: { Text("四用途比例") } footer: {
                    Text("合计必须为 100%，每项最多两位小数。只影响今后的分配，不重算已确认的金额。")
                }.disabled(mutation.locked || state.loading)
                Section("比例校验") { PlanRatioFeedback(values: state.ratios).jizhangThemedRow() }
                if state.loading || mutation.busy { ProgressView("正在读取或保存…").jizhangThemedRow() }
                if let error = state.error ?? mutation.error {
                    Section {
                        Text(error).foregroundStyle(palette.warningTint).jizhangThemedRow()
                        if !mutation.locked {
                            Button("读取最新设置（保留填写的比例）") { Task { await state.load(api: api, needsAccounts: false) } }
                                .buttonStyle(.jizhangSecondary).jizhangThemedRow()
                        }
                    }
                }
                if let config = state.config { Section("服务器当前比例") { PlanRatioRows(ratios: config.ratiosBps) } }
                Section {
                    Button {
                        Task {
                            let request: PlanWriteRequest
                            if let pending = mutation.pending { request = pending }
                            else if let config = state.config, let ratios = PlanInput.ratios(state.ratios) {
                                request = .configuration(config, ratios: ratios)
                            } else { return }
                            if await mutation.submit(request, api: api) { state.didSaveRatios(); dismiss() }
                        }
                    } label: {
                        HStack {
                            if mutation.busy { ProgressView().tint(palette.readableTint(palette.accent, on: palette.elevatedRow, minimumContrast: 4.5)) }
                            Text(mutation.pending == nil ? "保存以后使用的比例" : "核对结果并重试")
                        }
                    }.buttonStyle(.jizhangProminent)
                        .disabled(state.loading || mutation.busy || mutation.conflict ||
                            (mutation.pending == nil && (state.config == nil || PlanInput.ratios(state.ratios) == nil || state.error != nil)))
                        .accessibilityIdentifier("plan.ratios.confirm").jizhangThemedRow()
                }
            }
            .jizhangThemedList().jizhangDecimalKeyboardToolbar()
            .navigationTitle("修改分配比例").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(mutation.busy) } }
            .interactiveDismissDisabled(mutation.busy)
            .task { await state.load(api: api, needsAccounts: false) }
        }
    }
    private func changeDescription(_ purpose: LedgerPurpose, current: Int64) -> String {
        guard let proposed = PlanInput.hundredths(state.ratios[purpose] ?? "") else { return "当前 " + LedgerFormat.ratio(bps: current) }
        let difference = proposed - current
        return "当前 " + LedgerFormat.ratio(bps: current) + " → " + LedgerFormat.ratio(bps: proposed) +
            (difference == 0 ? "（不变）" : "（" + (difference > 0 ? "+" : "−") + PlanInput.decimal(abs(difference)) + " 个百分点）")
    }
}

struct PlanRatioFeedback: View {
    let values: [LedgerPurpose: String]
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let validation = PlanRatioValidation(values)
        VStack(alignment: .leading, spacing: 5) {
            if let total = validation.totalBps, let difference = validation.differenceBps {
                Label("合计 " + LedgerFormat.ratio(bps: total), systemImage: validation.isValid ? "checkmark.circle" : "exclamationmark.triangle")
                if !validation.allInRange { Text("每项必须在 0–100% 之间。") }
                else if difference > 0 { Text("还差 " + PlanInput.decimal(difference) + "%") }
                else if difference < 0 { Text("超出 " + PlanInput.decimal(abs(difference)) + "%") }
                else { Text("合计为 100%，可以保存。") }
            } else { Label("请填写四项比例，每项最多两位小数。", systemImage: "exclamationmark.triangle") }
        }
        .font(.subheadline).foregroundStyle(validation.isValid ? palette.incomeTint : palette.warningTint)
        .accessibilityElement(children: .combine)
    }
}

struct PlanRatioRows: View {
    let ratios: LedgerPurposeAmounts
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ForEach(LedgerPurpose.allCases) { purpose in
            HStack {
                Label(purpose.title, systemImage: purpose.symbol)
                    .foregroundStyle(palette.readableTint(palette.purposeColor(purpose), minimumContrast: 4.5))
                Spacer(minLength: 8)
                Text(LedgerFormat.ratio(bps: ratios[purpose])).monospacedDigit()
            }.font(.subheadline).jizhangThemedRow().accessibilityElement(children: .combine)
        }
    }
}
