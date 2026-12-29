import SwiftUI

@MainActor struct PaymentCaptureSettingsView: View {
    let scope: String?

    var body: some View {
        List {
            if let scope {
                PaymentCaptureOptions(preferences: PaymentCapturePreferences(scope: scope))
            } else {
                Label("当前登录缺少账号编号，请更新服务端并重新登录。", systemImage: "person.crop.circle.badge.exclamationmark")
            }
            Section("首次设置") {
                Label("打开系统「快捷指令」，点右上角加号，添加「截屏」操作。", systemImage: "1.circle")
                Label("紧接着添加「识别付款截图」。检查「识别」后面是否显示第一步的「截屏」变量。", systemImage: "2.circle")
                Label("如果仍显示「付款截图」或运行时提示「选取」，在编辑页长按第二步的输入框，选择变量，再点第一步下方的「截屏」结果。", systemImage: "link")
                Label("保存为「付款记账」。在系统「设置 → 辅助功能 → 触控 → 轻点背面」中绑定轻点两下，也可绑定操作按钮。", systemImage: "3.circle")
            }.jizhangThemedRow()
            Section("付款后") {
                Label("停留在微信或支付宝的支付成功页，轻点手机背面两下。请核对金额、时间和实际扣款账户，确认后才入账。", systemImage: "hand.tap")
                Text("请勿截取聊天、密码或验证码。信息不全时可改用交易详情页，或从首页手动识图。")
                    .foregroundStyle(.secondary)
            }.jizhangThemedRow()
        }
        .jizhangThemedList()
        .navigationTitle("自动记账")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor private struct PaymentCaptureOptions: View {
    let preferences: PaymentCapturePreferences
    @State private var enabled: Bool
    @State private var remember: Bool

    init(preferences: PaymentCapturePreferences) {
        self.preferences = preferences
        _enabled = State(initialValue: preferences.enabled)
        _remember = State(initialValue: preferences.remember)
    }

    var body: some View {
        Section {
            Toggle("付款截图识账", isOn: $enabled)
                .onChange(of: enabled) { _, value in preferences.enabled = value }
        } footer: {
            Text("仅在你运行快捷指令时接收截图。原图在本机识别，识别文字会发送至记账服务和已配置的 AI。请先在设置中完成 AI 配置。")
        }.jizhangThemedRow()
        Section {
            Toggle("记住商户的分类和账户", isOn: $remember)
                .onChange(of: remember) { _, value in preferences.remember = value }
        } footer: {
            Text("仅在本机为当前账号保存最近 100 个已确认的商户偏好。相同来源和备注再次出现时，可手动采用上次选择。关闭此项会清除记录。")
        }.jizhangThemedRow()
    }
}
