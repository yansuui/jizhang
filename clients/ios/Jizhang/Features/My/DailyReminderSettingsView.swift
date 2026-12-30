import SwiftUI
import UIKit

@MainActor struct DailyReminderSettingsView: View {
    @EnvironmentObject private var store: DailyReminderStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @State private var refreshGate = MyAsyncActionGate()
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        Form {
            Group {
                Section {
                    Label(store.statusText, systemImage: store.authorization.allowsDelivery ? "bell.badge" : "bell.slash")
                        .font(.subheadline)
                    if store.authorization == .notDetermined {
                        Button("允许每日通知") { Task { await store.allowNotifications() } }
                            .frame(minHeight: 44).contentShape(Rectangle()).buttonStyle(.borderless)
                            .disabled(store.requestingPermission)
                    } else if store.authorization == .denied {
                        Button("打开系统通知设置") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                        }.frame(minHeight: 44).contentShape(Rectangle()).buttonStyle(.borderless)
                    }
                    if store.requestingPermission { ProgressView("正在请求通知权限…") }
                    if let notice = store.notice {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(notice).font(.footnote)
                                .foregroundStyle(palette.readableTint(palette.warningTint, minimumContrast: 4.5))
                            Button("收起提示") { store.clearNotice() }
                                .frame(minHeight: 44).contentShape(Rectangle()).buttonStyle(.borderless)
                        }
                    }
                } footer: {
                    Text("通知展示受系统权限、专注模式和通知摘要设置影响。通知中不展示你的金额、账户或账单内容。")
                }
                Section("提醒记账") {
                    Toggle("每天提醒记账", isOn: Binding(get: { @MainActor in store.preferences.recordingEnabled }, set: { @MainActor in store.setRecordingEnabled($0) }))
                    DatePicker("提醒时间", selection: Binding(get: { @MainActor in store.preferences.recordingTime.date }, set: { @MainActor in store.setRecordingTime($0) }), displayedComponents: .hourAndMinute)
                        .frame(minHeight: 44).disabled(!store.preferences.recordingEnabled)
                    Text("点击通知打开记账，保存前不会记录任何账单。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("每日复盘") {
                    Toggle("每天提醒复盘", isOn: Binding(get: { @MainActor in store.preferences.reviewEnabled }, set: { @MainActor in store.setReviewEnabled($0) }))
                        .disabled(!store.canReview)
                    DatePicker("提醒时间", selection: Binding(get: { @MainActor in store.preferences.reviewTime.date }, set: { @MainActor in store.setReviewTime($0) }), displayedComponents: .hourAndMinute)
                        .frame(minHeight: 44).disabled(!store.preferences.reviewEnabled || !store.canReview)
                    Text(store.canReview
                         ? "点击通知后，AI 才会生成该次提醒日期的复盘；通知到点不会自动调用模型。复盘日期按账本的北京时间显示。"
                         : "当前记账服务暂不支持通知复盘；仍可在 AI 助手中手动复盘，记账提醒也可继续使用。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Button("刷新提醒状态") { requestRefresh() }
                        .frame(minHeight: 44).contentShape(Rectangle()).buttonStyle(.borderless)
                        .disabled(refreshGate.pending || store.scheduling || store.requestingPermission)
                } footer: {
                    Text("提醒时间跟随设备本地时钟。设置仅属于当前服务器和账号；退出登录后会取消该账号的待发提醒。")
                }
            }.jizhangThemedRow()
                .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        }
        .jizhangThemedList()
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .navigationTitle("每日提醒")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refreshStatus() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { requestRefresh() } }
    }

    private func requestRefresh() {
        guard let ticket = refreshGate.begin() else { return }
        Task { await store.refresh(); refreshGate.finish(ticket) }
    }

    private func refreshStatus() async {
        guard let ticket = refreshGate.begin() else { return }
        defer { refreshGate.finish(ticket) }
        await store.refresh()
    }
}
