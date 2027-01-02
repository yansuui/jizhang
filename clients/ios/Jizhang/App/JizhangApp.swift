import SwiftUI
import UIKit

@main
@MainActor
struct JizhangApp: App {
    @UIApplicationDelegateAdaptor(JizhangNotificationDelegate.self) private var notificationDelegate
    @StateObject private var session = AppSession.shared
    @StateObject private var reminders = DailyReminderStore.shared
    @StateObject private var themeStore = ThemeStore.shared
    @State private var selectedTab: JizhangTab = .home
    /// A widget tap can arrive before session restoration finishes; hold it until the shell exists.
    @State private var pendingDeepLink: JizhangDeepLink?
    @State private var homePath: [HomeDestination] = []

    private func open(_ link: JizhangDeepLink) {
        session.api?.family?.close()
        if link.tab == .home { homePath = link.homePath }
        selectedTab = link.tab
    }
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if let api = session.api, let user = session.user {
                    MainTabView(api: api, user: user, selectedTab: $selectedTab, homePath: $homePath,
                                paymentCapture: $session.paymentCapture, onLogout: {
                        NativeWorkspaceSessions.clear(apiIdentity: api.identity)
                        ItemThumbnailCache.shared.clear()
                        reminders.deactivate()
                        Task { await session.signOut() }
                    })
                        .id(api.identity)
                        .disabled(session.isBusy)
                        .overlay {
                            if session.isBusy {
                                SessionEndingProgressView()
                            }
                        }
                } else if session.isShowingRestoreSplash {
                    SessionRestoreSplashView(session: session)
                } else {
                    LoginView(session: session)
                }
            }
            .environmentObject(reminders)
            .environmentObject(themeStore)
            .environment(\.jizhangThemePreset, themeStore.preset)
            .modifier(AppLedgerDisplayEnvironment())
            .preferredColorScheme(themeStore.appearance.colorScheme)
            .tint(themeStore.activeAccent)
            .background {
                // A window-level cover also protects presented sheets; a SwiftUI root overlay cannot.
                AppPrivacyCoverInstaller(preset: themeStore.preset, appearance: themeStore.appearance)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .task {
                await session.restore()
                reminders.updateSession(api: session.api, user: session.user)
            }
            .onOpenURL { url in
                guard let link = JizhangDeepLink.parse(url) else { return }
                if session.api == nil {
                    pendingDeepLink = link
                } else {
                    open(link)
                }
            }
            .onChange(of: session.endedSessionCount) { _, _ in
                // Signing out, a 401 or a cold start whose saved session was already gone all end
                // this account's local surface; the previous account's money must leave the Home
                // Screen too. A restore that failed on the network keeps its cookie and snapshot.
                LedgerWidgetSync.shared.clear()
            }
            .onChange(of: session.api?.identity) { old, new in
                if let old {
                    NativeWorkspaceSessions.clear(apiIdentity: old)
                    ItemThumbnailCache.shared.clear()
                }
                reminders.updateSession(api: session.api, user: session.user)
                if old != nil, new == nil {
                    // The shell is gone; a later login starts at Home instead of inheriting the tab
                    // that belonged to the ended session.
                    selectedTab = .home
                    homePath = []
                    pendingDeepLink = nil
                }
                if old == nil, new != nil {
                    // A widget tap may have arrived on the login/restore screen; otherwise keep the
                    // tab the shell already shows.
                    if let pendingDeepLink { open(pendingDeepLink) }
                    pendingDeepLink = nil
                }
                if let old, let new, old != new {
                    // The session was replaced by another account without an intermediate logout:
                    // that account's tab and widget amounts cannot stay visible under the new one.
                    selectedTab = .home
                    homePath = []
                    pendingDeepLink = nil
                    LedgerWidgetSync.shared.clear()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task { await reminders.refresh() }
                    if let api = session.api, let user = session.user, widgetSnapshotIsStale {
                        Task { await LedgerWidgetSync.shared.refresh(api: api, userID: user.id ?? "") }
                    }
                }
            }
        }
    }

    /// Foreground returns refresh a day-old snapshot, but a launch seconds after a sync does not
    /// repeat the same three reads that the shell's task already performs. Without an App Group
    /// container there is nothing a widget could display, so no reads are made for it.
    private var widgetSnapshotIsStale: Bool {
        guard LedgerWidgetSync.shared.isAvailable else { return false }
        guard let snapshot = LedgerWidgetSync.shared.snapshot else { return true }
        let age = Int64(Date().timeIntervalSince1970 * 1_000) - snapshot.updatedAt
        return age >= 60_000
    }
}

@MainActor
struct SessionRestoreSplashView: View {
    @ObservedObject var session: AppSession
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ZStack {
            palette.canvas.ignoresSafeArea()
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 220)
                Spacer()
            }
            .ignoresSafeArea(edges: .top)

            VStack(spacing: 22) {
                Image(systemName: "leaf.fill")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 76, height: 76)
                    .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 0.75))
                    .shadow(color: Color.black.opacity(palette.isDark ? 0.28 : 0.08), radius: 14, y: 6)
                    .accessibilityHidden(true)

                VStack(spacing: 6) {
                    Text("记账")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .foregroundStyle(.primary)
                    Text("让每一笔，都有答案。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if let error = session.errorMessage, !session.isRestoring && !session.hasPendingRestore {
                    VStack(spacing: 14) {
                        Label(error, systemImage: "wifi.exclamationmark")
                            .font(.subheadline)
                            .foregroundStyle(AuthenticationAppearance(palette: palette).errorTint)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)

                        Button {
                            Task { await session.restore(force: true) }
                        } label: {
                            Text("重试恢复登录")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.onAccent)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(palette.accent, in: Capsule())
                        }
                        .buttonStyle(SpringCardButtonStyle(scale: 0.97))

                        Button("改用账号密码登录") {
                            session.cancelRestore()
                        }
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 44)
                        .buttonStyle(.jizhangSecondary)
                    }
                    .padding(20)
                    .frame(maxWidth: 340)
                    .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 0.75))
                    .shadow(color: Color.black.opacity(palette.isDark ? 0.24 : 0.06), radius: 14, y: 6)
                    .padding(.top, 8)
                } else {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
                            .accessibilityHidden(true)
                        Text("正在恢复账本…")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(palette.cardSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.cardBorder))
                    .padding(.top, 6)
                }
            }
            .padding(.horizontal, 24)
        }
    }
}

/// Display-only policy: native date controls use Chinese labels and the Beijing time zone.
/// Raw API dates and integer cents never pass through this modifier.
struct AppLedgerDisplayEnvironment: ViewModifier {
    func body(content: Content) -> some View {
        content
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .environment(\.calendar, LedgerBillDates.calendar)
            .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
    }
}

/// Root sheets preserve navigation; only a daily review intentionally selects another tab.
enum AppPresentationSelection {
    static func selectedTab(for target: NativePresentationTarget, current: JizhangTab) -> JizhangTab {
        switch target {
        case .review: return .assistant
        case .recording, .payment, .workspace: return current
        }
    }
}

@MainActor
struct MainTabView: View {
    let api: APIClient
    let user: AuthenticatedUser
    @Binding var selectedTab: JizhangTab
    @Binding private var homePath: [HomeDestination]
    let onLogout: () -> Void
    @EnvironmentObject private var reminders: DailyReminderStore
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    // Each presented sheet carries the queue request it must acknowledge, so the acknowledgement
    // never depends on a second state read inside the sheet content.
    @State private var recording: NativeRecordingSheet?
    @Binding private var paymentCapture: PaymentCapture?
    @State private var presentedPaymentID: UUID?
    @State private var workspace: NativeWorkspaceSheet?
    // All routes into transfer details share one pending write, even for legacy
    // logins without an immutable user identifier and persistent checkpoint.
    @StateObject private var transfers: LedgerTransferMutation
    @StateObject private var presentation: NativePresentationQueue
    @StateObject private var workspaceCompletions: NativeWorkspaceCompletionRelay
    @State private var activeReviewID: String?
    @State private var assistantVisible = false
    @State private var presentedReview: UUID?
    @State private var presentationRetryCounts: [UUID: Int] = [:]

    init(api: APIClient, user: AuthenticatedUser, selectedTab: Binding<JizhangTab>,
         homePath: Binding<[HomeDestination]> = .constant([]),
         paymentCapture: Binding<PaymentCapture?> = .constant(nil), onLogout: @escaping () -> Void) {
        _paymentCapture = paymentCapture
        self.api = api; self.user = user; self._selectedTab = selectedTab; self.onLogout = onLogout
        _homePath = homePath
        _transfers = StateObject(wrappedValue: api.offlineBills?.transfers ?? LedgerTransferMutation(api: api, userID: user.id))
        _presentation = StateObject(wrappedValue: NativePresentationQueue(ownerIdentity: api.identity))
        _workspaceCompletions = StateObject(wrappedValue: NativeWorkspaceCompletionRelay(ownerIdentity: api.identity))
    }

    private var assistantLaunch: AssistantLaunchIntent? {
        guard selectedTab == .assistant, assistantVisible, recording == nil, workspace == nil,
              let activeReviewID, let current = reminders.authorizedReviewLaunches[activeReviewID],
              let presentedReview else { return nil }
        return AssistantLaunchIntent(id: current.id, apiIdentity: current.apiIdentity, date: current.date,
            timeZone: current.timeZone, clientRequestID: current.clientRequestID,
            conversationID: current.conversationID, mayStart: current.mayStart, presentationID: presentedReview)
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        tabShell
        .background(palette.canvas.ignoresSafeArea())
        // Keeps the home-screen widgets current without making any tab own the snapshot: one
        // coalesced read after startup and after every successful ledger write.
        .ledgerWidgetSnapshot(api: api, userID: user.id ?? "")
        .background {
            if let bills = api.offlineBills {
                LedgerOfflineSync(api: api, bills: bills)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if reminders.notice != nil || presentation.notice != nil {
                VStack(spacing: 6) {
                    if let notice = reminders.notice {
                        HStack(alignment: .top, spacing: 12) {
                            Label(notice, systemImage: "bell.badge")
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Button { reminders.clearNotice() } label: {
                                Image(systemName: "xmark")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
                            .accessibilityLabel("关闭提醒提示")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        // Controls own their button surfaces; the banner itself is not noninteractive glass.
                        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(palette.cardBorder))
                    }
                    if let notice = presentation.notice {
                        HStack(alignment: .top, spacing: 12) {
                            Label(notice, systemImage: "clock")
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Button("继续打开") { presentation.retry() }
                                .font(.footnote.weight(.semibold))
                                .buttonStyle(.jizhangSecondaryCompact)
                                .fixedSize(horizontal: true, vertical: false)
                                .layoutPriority(1)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        // Controls own their button surfaces; the banner itself is not noninteractive glass.
                        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(palette.cardBorder))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(palette.canvas.ignoresSafeArea(edges: .top))
            }
        }
        .environment(\.openJizhangWorkspace, { route in
            guard reminders.owner?.apiIdentity == api.identity else { return }
            presentation.enqueue(.workspace(route), owner: api.identity)
        })
        .environment(\.jizhangCanManageInvitations, user.canManageInvitations)
        .environment(\.jizhangAccountScope, "\(api.baseURL.absoluteString)|\(user.id ?? user.username)")
        .sheet(item: $recording, onDismiss: recordingDidDismiss) { sheet in
            recordingContent(sheet)
        }
        .sheet(item: $workspace, onDismiss: workspaceDidDismiss) { sheet in
            let route = sheet.route
            NativeWorkspaceView(api: api, user: user, route: route, onLogout: onLogout,
                                onCompletion: { completion in
                guard completion.conversationID == route.conversationID,
                      completion.sourceMessageID == route.sourceMessageID else { return }
                workspaceCompletions.store(completion, currentOwner: reminders.owner?.apiIdentity)
            })
                .environmentObject(reminders)
                .onAppear { presentation.acknowledgeAppearance(sheet.requestID) }
        }
        .onChange(of: reminders.owner?.apiIdentity) { _, identity in
            if identity != api.identity { workspaceCompletions.clear() }
            else { queuePayment() }
        }
        .onChange(of: paymentCapture?.id, initial: true) { _, _ in queuePayment() }
        .onChange(of: reminders.recordingLaunch?.id) { _, _ in queueRecording() }
        .onChange(of: reminders.reviewLaunch?.presentationID) { _, _ in queueReview() }
        .task {
            queueRecording()
            queueReview()
        }
        .environmentObject(transfers)
        .task(id: presentation.observationID) { await presentWhenAvailable() }
    }

    private var homeStack: some View {
        NavigationStack(path: $homePath) {
            HomeView(api: api, username: user.username, onRecord: triggerRecording, onSelectTab: { selectedTab = $0 }, userID: user.id)
                .navigationDestination(for: HomeDestination.self) { destination in
                    switch destination {
                    case .profile: MyView(api: api, user: user, onLogout: onLogout)
                    case .statistics: LedgerStatisticsView(api: api)
                    case .items: LedgerItemsView(api: api)
                    case .offlineBills:
                        if let bills = api.offlineBills, bills.current(api) {
                            LedgerOfflineBillsView(api: api, bills: bills).id(api.identity)
                        }
                    case .offlineTransfers:
                        if let bills = api.offlineBills, bills.current(api) {
                            LedgerOfflineTransfersView(api: api, mutation: bills.transfers).id(api.identity)
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private var tabShell: some View {
        if #available(iOS 26.0, *) {
            TabView(selection: $selectedTab) {
                Tab("首页", systemImage: "house", value: JizhangTab.home) {
                    homeStack
                }
                Tab("账单", systemImage: "list.bullet.rectangle", value: JizhangTab.bills) {
                    NavigationStack { BillsView(api: api, onRecord: triggerRecording) }
                }
                Tab("计划", systemImage: "chart.pie", value: JizhangTab.plan) {
                    NavigationStack { PlanView(api: api).toolbar { recordButton } }
                }
                Tab("AI 助手", systemImage: "sparkles", value: JizhangTab.assistant) {
                    AssistantView(api: api, launch: assistantLaunch, onLaunchCheckpoint: reminders.checkpoint)
                        .onAppear { assistantVisible = true }
                        .onDisappear { assistantVisible = false }
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            TabView(selection: $selectedTab) {
                homeStack
                    .tabItem { Label("首页", systemImage: "house") }
                    .tag(JizhangTab.home)
                NavigationStack { BillsView(api: api, onRecord: triggerRecording) }
                    .tabItem { Label("账单", systemImage: "list.bullet.rectangle") }
                    .tag(JizhangTab.bills)
                NavigationStack { PlanView(api: api).toolbar { recordButton } }
                    .tabItem { Label("计划", systemImage: "chart.pie") }
                    .tag(JizhangTab.plan)
                AssistantView(api: api, launch: assistantLaunch, onLaunchCheckpoint: reminders.checkpoint)
                    .onAppear { assistantVisible = true }
                    .onDisappear { assistantVisible = false }
                    .tabItem { Label("AI 助手", systemImage: "sparkles") }
                    .tag(JizhangTab.assistant)
            }
        }
    }

    private func triggerRecording() {
        // A presented sheet covers this toolbar, so reaching this button with a sheet
        // binding while nothing is on screen means that presentation was dropped: clear
        // only that stale binding, never a sheet that is actually visible. Repeat taps
        // still collapse into the queue's single recording slot.
        if UIKitPresentationStatus.isFree() { recording = nil; workspace = nil }
        presentation.enqueue(.recording(DailyRecordingIntent(apiIdentity: api.identity)), owner: api.identity)
        presentation.retry()
    }

    @ToolbarContentBuilder
    private var recordButton: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(action: triggerRecording) {
                Label("记一笔", systemImage: "plus.circle.fill")
            }.accessibilityLabel("记一笔收入或支出")
        }
    }

    private func queuePayment() {
        guard reminders.owner?.apiIdentity == api.identity, let paymentCapture,
              paymentCapture.scope == PaymentCapture.scope(server: api.baseURL, userID: user.id) else { return }
        presentation.enqueue(.payment(paymentCapture), owner: api.identity)
    }

    @ViewBuilder private func recordingContent(_ sheet: NativeRecordingSheet) -> some View {
        if let capture = sheet.payment {
            NavigationStack {
                BillImageImportView(api: api, isModal: true, payment: capture)
            }
            .onAppear {
                presentedPaymentID = capture.id
                presentation.acknowledgeAppearance(sheet.requestID)
            }
        } else {
            LedgerTransactionEditor(api: api, onSaved: { recording = nil })
                .onAppear { presentation.acknowledgeAppearance(sheet.requestID) }
        }
    }

    private func recordingDidDismiss() {
        if let presentedPaymentID, paymentCapture?.id == presentedPaymentID { paymentCapture = nil }
        presentedPaymentID = nil
        retryPendingPresentation()
    }

    private func queueRecording() {
        guard let intent = reminders.recordingLaunch, intent.apiIdentity == api.identity else { return }
        presentation.enqueue(.recording(intent), owner: api.identity)
    }

    private func queueReview() {
        guard let intent = reminders.reviewLaunch, intent.apiIdentity == api.identity else { return }
        presentation.enqueue(.review(intent), owner: api.identity)
    }

    private func retryPendingPresentation() {
        if presentation.first != nil { presentation.retry() }
    }

    private func workspaceDidDismiss() {
        if let completion = workspaceCompletions.takeAfterDismiss(currentOwner: reminders.owner?.apiIdentity) {
            NotificationCenter.default.post(name: .jizhangNativeWorkspaceCompleted, object: completion)
        }
        retryPendingPresentation()
    }

    private func presentWhenAvailable() async {
        guard let request = presentation.first else { return }
        let stillCurrent = { reminders.owner?.apiIdentity == api.identity && presentation.first?.id == request.id }
        let gate = NativePresentationGate(available: {
            recording == nil && workspace == nil && UIKitPresentationStatus.isFree()
        })
        let available = await gate.wait(stillCurrent: stillCurrent)
        guard available == .ready, !Task.isCancelled, stillCurrent() else {
            if available == .timedOut { deferPresentationAndRetry(request.id) }
            return
        }
        guard let current = presentation.first, presentation.beginPresentation(current.id) else { return }
        selectedTab = AppPresentationSelection.selectedTab(for: current.target, current: selectedTab)
        switch current.target {
        case .workspace(let route):
            workspace = NativeWorkspaceSheet(requestID: current.id, route: route)
        case .payment(let capture):
            guard paymentCapture?.id == capture.id, capture.apiIdentity == api.identity,
                  capture.scope == PaymentCapture.scope(server: api.baseURL, userID: user.id) else {
                presentation.acknowledgeAppearance(current.id)
                return
            }
            recording = NativeRecordingSheet(requestID: current.id, payment: capture)
        case .recording:
            // The recording sheet presents at the root, so the user keeps the tab they were on.
            recording = NativeRecordingSheet(requestID: current.id)
        case .review(let intent):
            activeReviewID = intent.id
            presentedReview = nil
            let visible = await NativePresentationGate(available: {
                assistantVisible && selectedTab == .assistant && recording == nil && workspace == nil
                    && UIKitPresentationStatus.isFree()
            }, maximumChecks: 80).wait(stillCurrent: stillCurrent)
            guard visible == .ready, !Task.isCancelled, stillCurrent(),
                  let latest = presentation.first, case .review(let latestIntent) = latest.target else {
                if visible == .timedOut { deferPresentationAndRetry(current.id) }
                return
            }
            presentedReview = latestIntent.presentationID
            presentation.acknowledgeAppearance(latest.id)
            return
        }
        // A binding change is only a presentation attempt. Keep the request until the destination
        // acknowledges its appearance; a sheet that is already on screen is never torn down here,
        // because the retained request would immediately open a second one.
        let appeared = await NativePresentationGate(available: {
            presentation.first?.id != current.id
        }, maximumChecks: 80).wait(stillCurrent: { reminders.owner?.apiIdentity == api.identity })
        guard appeared != .cancelled, !Task.isCancelled,
              reminders.owner?.apiIdentity == api.identity else { return }
        switch NativePresentationRecovery.resolveAppearance(stillPending: presentation.first?.id == current.id,
                                                             isPresenterFree: UIKitPresentationStatus.isFree()) {
        case .acknowledged:
            presentationRetryCounts[current.id] = nil
        case .onScreen:
            // Something is presented. The sheet acknowledges itself when it appears; if this is a
            // different modal, the pending request and binding stay untouched. Re-check once the
            // presenter has settled, so a dropped presentation cannot leave a dead binding.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                guard reminders.owner?.apiIdentity == api.identity,
                      UIKitPresentationStatus.isFree() else { return }
                recoverNeverPresented(current.id)
            }
            return
        case .neverPresented:
            recoverNeverPresented(current.id)
        }
    }

    /// Only call this when the presenter is free: clearing the binding is what dismisses a sheet,
    /// so a visible one must never reach here.
    private func recoverNeverPresented(_ id: UUID) {
        guard presentation.first?.id == id else { return }
        if recording?.requestID == id { recording = nil }
        if workspace?.requestID == id { workspace = nil }
        deferPresentationAndRetry(id)
    }

    /// A bounded wait can time out while UIKit is still draining an earlier transition. Keep the
    /// request and re-arm the observation, but only a few times: if the presenter stays unavailable
    /// the explicit "继续打开" button takes over, instead of retrying forever and flickering the
    /// notice.
    private func deferPresentationAndRetry(_ id: UUID) {
        presentation.deferPresentation(id)
        let attempts = (presentationRetryCounts[id] ?? 0) + 1
        presentationRetryCounts[id] = attempts
        guard attempts <= 3 else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, reminders.owner?.apiIdentity == api.identity,
                  presentation.first?.id == id else { return }
            presentation.retry()
        }
    }
}


@MainActor
private struct SessionEndingProgressView: View {
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        HStack(spacing: 10) {
            ProgressView()
                .tint(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
                .accessibilityHidden(true)
            Text("正在退出…").foregroundStyle(.primary)
        }
        .padding(24)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(palette.cardBorder))
    }
}

/// A layout-neutral anchor in the app root. Its cover is installed above all presentations in the
/// same window, rather than rebuilding the tab shell or covering only the presenting SwiftUI view.
private struct AppPrivacyCoverInstaller: UIViewRepresentable {
    let preset: AppThemePreset
    let appearance: AppAppearanceMode
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var colorScheme

    func makeUIView(context: Context) -> AppPrivacyCoverAnchor {
        AppPrivacyCoverAnchor(frame: .zero)
    }

    func updateUIView(_ uiView: AppPrivacyCoverAnchor, context: Context) {
        uiView.update(phase: phase, preset: preset, colorScheme: appearance.colorScheme ?? colorScheme)
    }

    static func dismantleUIView(_ uiView: AppPrivacyCoverAnchor, coordinator: ()) {
        uiView.removePrivacyCover()
    }
}

@MainActor
final class AppPrivacyCoverAnchor: UIView {
    private var phase: ScenePhase = .active
    private var preset: AppThemePreset = .lime
    private var colorScheme: ColorScheme = .light
    private weak var coveredWindow: UIWindow?
    private var controller: UIHostingController<AppPrivacyCoverSurface>?
    private(set) var coverView: UIView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        // UIKit's per-scene notification is synchronous, closing the snapshot gap before SwiftUI
        // propagates scenePhase. Never protect another window scene merely because this one left.
        NotificationCenter.default.addObserver(self, selector: #selector(sceneWillDeactivate(_:)),
                                               name: UIScene.willDeactivateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sceneDidEnterBackground(_:)),
                                               name: UIScene.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sceneDidActivate(_:)),
                                               name: UIScene.didActivateNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if coveredWindow !== window { removePrivacyCover() }
        applyPrivacyCover()
    }

    func update(phase: ScenePhase, preset: AppThemePreset, colorScheme: ColorScheme) {
        self.phase = phase
        self.preset = preset
        self.colorScheme = colorScheme
        applyPrivacyCover()
    }

    func removePrivacyCover() {
        coverView?.removeFromSuperview()
        coverView = nil
        controller = nil
        coveredWindow = nil
    }

    private func applyPrivacyCover() {
        guard let window else { removePrivacyCover(); return }
        // A stale theme/body update carrying .active must not undo UIKit's inactive-scene cover.
        let sceneIsInactive = window.windowScene.map { $0.activationState != .foregroundActive } ?? false
        guard phase != .active || sceneIsInactive else { removePrivacyCover(); return }
        let surface = AppPrivacyCoverSurface(preset: preset, colorScheme: colorScheme)
        if let controller {
            controller.rootView = surface
        } else {
            controller = UIHostingController(rootView: surface)
        }
        guard let view = controller?.view else { return }
        let palette = preset.palette(for: colorScheme)
        view.backgroundColor = UIColor(palette.canvas)
        view.isOpaque = true
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // UIKit can attach a sheet after the anchor's update; zPosition keeps it under this cover.
        view.layer.zPosition = 10_000
        UIView.performWithoutAnimation {
            view.frame = window.bounds
            if view.superview !== window { window.addSubview(view) }
            window.bringSubviewToFront(view)
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }
        coveredWindow = window
        coverView = view
    }

    private func belongsToCurrentScene(_ notification: Notification) -> Bool {
        guard let scene = notification.object as? UIWindowScene, let current = window?.windowScene else { return false }
        return scene === current
    }

    @objc private func sceneWillDeactivate(_ notification: Notification) {
        guard belongsToCurrentScene(notification) else { return }
        phase = .inactive
        applyPrivacyCover()
    }

    @objc private func sceneDidEnterBackground(_ notification: Notification) {
        guard belongsToCurrentScene(notification) else { return }
        phase = .background
        applyPrivacyCover()
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        guard belongsToCurrentScene(notification) else { return }
        phase = .active
        removePrivacyCover()
    }
}

private struct AppPrivacyCoverSurface: View {
    let preset: AppThemePreset
    let colorScheme: ColorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ZStack {
            palette.canvas
            LinearGradient(colors: palette.headerGradient, startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 14) {
                Image(systemName: "leaf.fill")
                    .font(.system(size: 36, weight: .bold))
                    .foregroundStyle(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
                    .frame(width: 80, height: 80)
                    .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                Text("记账").font(.largeTitle.bold()).foregroundStyle(palette.headerInk)
                Text("账本内容已暂时隐藏").font(.subheadline).foregroundStyle(palette.headerInk)
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
