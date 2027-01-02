import SwiftUI

@MainActor struct LedgerExchangeRatesView: View {
    @ObservedObject var api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if privacy.isBalanceHidden || phase != .active || !api.hasSession {
                ContentUnavailableView("金额已隐藏", systemImage: "eye.slash",
                                       description: Text("回到前台并在首页显示金额后，可使用汇率换算。"))
            } else {
                ExchangePanel(api: api).id(api.identity)
            }
        }
        .navigationTitle(LedgerExchangeBook.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor private struct ExchangePanel: View {
    @ObservedObject private var api: APIClient
    @StateObject private var store: LedgerOnlineStore<LedgerExchangeBook>
    @State private var input = LedgerExchangeInput()
    @State private var preview: LedgerExchangePreview?
    @State private var query: JSONValue?
    @State private var message: String?
    @State private var confirmation: LedgerExchangeWrite?
    @State private var refreshAfterSave = false
    @FocusState private var typing: Bool

    init(api: APIClient) {
        self.api = api
        _store = StateObject(wrappedValue: LedgerOnlineStore<LedgerExchangeBook>(api: api))
    }

    var body: some View {
        List {
            if store.busy { LedgerLoadingView(title: "正在核对汇率…") }
            if let notice = store.notice {
                Section {
                    Text(notice)
                    if let pending = store.pending { Text(summary(pending)) }
                    Button(store.pending == nil ? "重新读取" : "核对回执") { Task { await store.load() } }
                    if store.canRetry {
                        Button("用原编号和原内容重试") { Task { await store.load(retry: true) } }
                    }
                }.disabled(store.busy).jizhangThemedRow()
            } else if let book = store.book {
                fields(book).disabled(!store.writable)
                if let message { Text(message).font(.callout).jizhangThemedRow() }
                if query != nil { LedgerLoadingView(title: "正在试算…") }
                if let preview { result(preview, book: book).disabled(!store.writable) }
            }
        }
        .jizhangThemedList()
        .privacySensitive()
        .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
        .scrollDismissesKeyboard(.interactively)
        .task { await store.load() }
        .refreshable { reset(); await store.load() }
        .onChange(of: input) { _, _ in
            reset()
            if refreshAfterSave {
                refreshAfterSave = false
                calculate()
            }
        }
        .task(id: query) {
            guard let request = query else { return }
            do {
                let response: LedgerExchangePreview = try await api.request(
                    LedgerExchangeBook.path + "/preview", method: "POST", body: request, expectedStatus: 200)
                guard !Task.isCancelled, request == query else { return }
                guard response.matches(input, request: request) else { throw APIError.invalidResponse }
                preview = response
            } catch {
                guard !Task.isCancelled, request == query else { return }
                if let failure = error as? APIError, failure.status == 400 {
                    message = "请核对金额和汇率精度，折算结果可能超出范围。"
                } else {
                    message = error.localizedDescription
                }
            }
            query = nil
        }
        .alert("保存这一天的汇率？", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { write in
            Button("取消", role: .cancel) {}
            Button("确认保存") {
                Task {
                    reset()
                    await store.confirm(write)
                    if store.writable {
                        refreshAfterSave = true
                        input.rate = ""
                    }
                }
            }
        } message: { write in
            Text(summary(write) + "\n保留此前的版本，不修改账单、账户或余额。")
        }
    }

    private func fields(_ book: LedgerExchangeBook) -> some View {
        Section {
            Picker("原币", selection: $input.currency) {
                Text("美元 USD").tag("USD")
                Text("日元 JPY").tag("JPY")
                Text("科威特第纳尔 KWD").tag("KWD")
                Text("人民币 CNY").tag("CNY")
            }
            .onChange(of: input.currency) { _, _ in input.rate = "" }
            DatePicker("北京日期", selection: $input.date, in: ...Date(), displayedComponents: .date)
                .onChange(of: input.date) { _, _ in input.rate = "" }
            HStack {
                TextField("原币金额", text: $input.amount)
                    .keyboardType(.decimalPad).focused($typing).accessibilityLabel("原币金额")
                Button {
                    input.amount = input.amount.hasPrefix("-") ? String(input.amount.dropFirst()) : "-" + input.amount
                } label: {
                    Image(systemName: "plusminus")
                }.buttonStyle(.borderless).accessibilityLabel("切换正负号")
            }
            if input.currency != "CNY" {
                TextField("试填汇率，留空使用当日日价", text: $input.rate)
                    .keyboardType(.decimalPad).focused($typing).accessibilityLabel("1 单位原币折合人民币元")
                if !input.rate.isEmpty {
                    Picker("汇率来源", selection: $input.source) {
                        Text("手动输入").tag("manual")
                        Text("对账单").tag("statement")
                    }
                }
            }
            Button("折算为人民币") { calculate() }
                .disabled(query != nil).accessibilityIdentifier("exchange.preview")
        } header: {
            Text("原币金额与日期")
        } footer: {
            let places = book.currencies[input.currency] ?? 0
            Text((places == 0 ? "日元请输入整数。" : "原币最多 \(places) 位小数。") +
                 (input.currency == "CNY" ? "人民币原值显示。" :
                    "1 \(input.currency) 折合多少人民币元，汇率最多 12 位小数。只使用本账本已保存的日价，不联网取价。"))
        }.jizhangThemedRow()
    }

    private func result(_ item: LedgerExchangePreview, book: LedgerExchangeBook) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.original.display).font(.subheadline).foregroundStyle(.secondary)
                Text(item.converted?.display ?? "当日缺少汇率")
                    .font(.title2.bold()).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                if let used = item.selected {
                    Text("1 \(used.from) = \(used.value) CNY · 第 \(used.revision) 版")
                    Text((used.source == "manual" ? "手动输入" : "对账单") + " · " +
                         LedgerFormat.date(used.recordedAt, time: true) + " 保存")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if let rate = item.trialValue {
                    Text("试算汇率 \(rate) · 尚未保存")
                } else if item.converted == nil {
                    Text("可在上方填写汇率再试算。").foregroundStyle(.secondary)
                }
            }
            if let write = item.confirmation(input: input, book: book) {
                if let latest = item.latest { Text("当前日价 \(latest.value) · 第 \(latest.revision) 版") }
                Button(item.latest == nil ? "保存为当日汇率" : "更正当日汇率") { confirmation = write }
            } else if let selected = item.selected, let latest = item.latest {
                if selected.revision > 1 {
                    Button("用上一版复算") { calculate(revision: selected.revision - 1) }
                }
                if selected.revision < latest.revision {
                    Button("用下一版复算") { calculate(revision: selected.revision + 1) }
                    Button("回到最新日价") { calculate() }
                }
            }
        } header: {
            Text(item.day + " · 试算结果")
        } footer: {
            Text("仅供核对。试算不会产生收支或转账。")
        }.jizhangThemedRow()
    }

    private func summary(_ write: LedgerExchangeWrite) -> String {
        let day = write.body["day"].stringValue ?? ""
        let currency = write.body["from"].stringValue ?? ""
        let value = write.body["value"].stringValue ?? ""
        return "\(day) · 1 \(currency) = \(value) CNY"
    }

    private func calculate(revision: Int64? = nil) {
        typing = false
        guard let book = store.book else { return }
        let request = input.request(book: book, previous: preview?.latest, revision: revision)
        reset()
        if let request { query = request }
        else { message = "请检查北京日期、原币金额和汇率的小数位数。" }
    }

    private func reset() {
        message = nil
        preview = nil
        query = nil
        confirmation = nil
    }
}
