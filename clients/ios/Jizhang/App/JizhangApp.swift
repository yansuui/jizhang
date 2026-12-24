import SwiftUI

@main
@MainActor
struct JizhangApp: App {
    @UIApplicationDelegateAdaptor(JizhangNotificationDelegate.self) private var notificationDelegate
    @StateObject private var session = AppSession()
    @StateObject private var reminders = DailyReminderStore.shared
    @StateObject private var themeStore = ThemeStore.shared
    @State private var selectedTab: JizhangTab = .home
    /// A widget tap can arrive before session restoration finishes; hold it until the shell exists.
    @State private var pendingDeepLinkTab: JizhangTab?
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if let api = session.api, let user = session.user {
                    MainTabView(api: api, user: user, selectedTab: $selectedTab, onLogout: {
                        NativeWorkspaceSessions.clear(apiIdentity: api.identity)
                        ItemThumbnailCache.shared.clear()
                        reminders.deactivate()
                        Task { await session.signOut() }
                    })
                        .id(api.identity)
                        .disabled(session.isBusy)
                        .overlay {
                            if session.isBusy {
                                ProgressView("正在退出…")
                                    .padding(24)
                                    .jizhangGlassSurface(in: RoundedRectangle(cornerRadius: 20, style: .continuous), interactive: false)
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
            .preferredColorScheme(themeStore.appearance.colorScheme)
            .tint(themeStore.activeAccent)
            .task {
                await session.restore()
                reminders.updateSession(api: session.api, user: session.user)
            }
            .onOpenURL { url in
                guard let link = JizhangDeepLink.parse(url) else { return }
                if session.api == nil {
                    pendingDeepLinkTab = link.tab
                } else {
                    selectedTab = link.tab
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
                    pendingDeepLinkTab = nil
                }
                if old == nil, new != nil {
                    // A widget tap may have arrived on the login/restore screen; otherwise keep the
                    // tab the shell already shows.
                    selectedTab = pendingDeepLinkTab ?? selectedTab
                    pendingDeepLinkTab = nil
                }
                if let old, let new, old != new {
                    // The session was replaced by another account without an intermediate logout:
                    // that account's tab and widget amounts cannot stay visible under the new one.
                    selectedTab = .home
                    pendingDeepLinkTab = nil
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
                            .foregroundStyle(palette.warningTint)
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
                        .foregroundStyle(palette.accent)
                        .frame(minHeight: 40)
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
                            .tint(palette.accent)
                        Text("正在恢复账本…")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .jizhangGlassSurface(in: Capsule(), interactive: false)
                    .padding(.top, 6)
                }
            }
            .padding(.horizontal, 24)
        }
    }
}

@MainActor
struct MainTabView: View {
    let api: APIClient
    let user: AuthenticatedUser
    @Binding var selectedTab: JizhangTab
    let onLogout: () -> Void
    @EnvironmentObject private var reminders: DailyReminderStore
    // Each presented sheet carries the queue request it must acknowledge, so the acknowledgement
    // never depends on a second state read inside the sheet content.
    @State private var recording: NativeRecordingSheet?
    @State private var workspace: NativeWorkspaceSheet?
    @StateObject private var presentation: NativePresentationQueue
    @StateObject private var workspaceCompletions: NativeWorkspaceCompletionRelay
    @StateObject private var tabBarState = FloatingTabBarState()
    @StateObject private var keyboard = KeyboardVisibilityObserver()
    @State private var mountedTabs: Set<JizhangTab>
    @State private var activeReviewID: String?
    @State private var assistantMounted = false
    @State private var assistantVisible = false
    @State private var presentedReview: UUID?
    @State private var presentationRetryCounts: [UUID: Int] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(api: APIClient, user: AuthenticatedUser, selectedTab: Binding<JizhangTab>, onLogout: @escaping () -> Void) {
        self.api = api; self.user = user; self._selectedTab = selectedTab; self.onLogout = onLogout
        _mountedTabs = State(initialValue: [selectedTab.wrappedValue])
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
        tabShell
        // Keeps the home-screen widgets current without making any tab own the snapshot: one
        // coalesced read after startup and after every successful ledger write.
        .ledgerWidgetSnapshot(api: api, userID: user.id ?? "")
        .safeAreaInset(edge: .top, spacing: 0) {
            if let notice = reminders.notice {
                HStack(alignment: .top, spacing: 12) {
                    Label(notice, systemImage: "bell.badge").font(.footnote)
                    Spacer(minLength: 0)
                    Button { reminders.clearNotice() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("关闭提醒提示")
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .jizhangGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous), interactive: false)
                .padding(.horizontal, 12).padding(.top, 4)
            }
            if let notice = presentation.notice {
                HStack(alignment: .top, spacing: 12) {
                    Label(notice, systemImage: "clock")
                        .font(.footnote)
                    Spacer(minLength: 0)
                    Button("继续打开") { presentation.retry() }.font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .jizhangGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous), interactive: false)
                .padding(.horizontal, 12).padding(.top, 4)
            }
        }
        .environment(\.openJizhangWorkspace, { route in
            guard reminders.owner?.apiIdentity == api.identity else { return }
            presentation.enqueue(.workspace(route), owner: api.identity)
        })
        .environment(\.jizhangCanManageInvitations, user.canManageInvitations)
        .environment(\.jizhangAccountScope, "\(api.baseURL.absoluteString)|\(user.id ?? user.username)")
        .sheet(item: $recording, onDismiss: retryPendingPresentation) { sheet in
            LedgerTransactionEditor(api: api, onSaved: { recording = nil })
                .onAppear { presentation.acknowledgeAppearance(sheet.requestID) }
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
        }
        .onChange(of: reminders.recordingLaunch?.id) { _, _ in queueRecording() }
        .onChange(of: reminders.reviewLaunch?.presentationID) { _, _ in queueReview() }
        .task {
            queueRecording()
            queueReview()
        }
        .task(id: presentation.observationID) { await presentWhenAvailable() }
    }

    private var tabBarBottomInset: CGFloat {
        (keyboard.isVisible || tabBarState.isCollapsed) ? 0 : JizhangFloatingTabBar.expandedSafeAreaHeight
    }

    @ViewBuilder
    private var tabShell: some View {
        let animation = AppMotion.resolve(AppMotion.snappy, reduceMotion: reduceMotion)
        ZStack {
            tabLayer(for: .home) {
                NavigationStack { HomeView(api: api).toolbar { recordButton } }
            }
            tabLayer(for: .bills) {
                NavigationStack { BillsView(api: api, onRecord: triggerRecording) }
            }
            tabLayer(for: .plan) {
                NavigationStack { PlanView(api: api).toolbar { recordButton } }
            }
            tabLayer(for: .assistant) {
                AssistantView(api: api, launch: assistantLaunch, onLaunchCheckpoint: reminders.checkpoint)
                    .onAppear {
                        assistantMounted = true
                        assistantVisible = (selectedTab == .assistant)
                    }
                    .onDisappear {
                        assistantMounted = false
                        assistantVisible = false
                    }
            }
            tabLayer(for: .my) {
                NavigationStack { MyView(api: api, user: user, onLogout: onLogout) }
            }
        }
        .safeAreaPadding(.bottom, tabBarBottomInset)
        .animation(animation, value: tabBarBottomInset)
        .overlay(alignment: .bottom) {
            if !keyboard.isVisible {
                JizhangFloatingTabBar(selectedTab: $selectedTab, state: tabBarState)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .ignoresSafeArea(.keyboard, edges: .bottom)
            }
        }
        .onChange(of: selectedTab) { _, next in
            mountedTabs.insert(next)
            assistantVisible = (next == .assistant && assistantMounted)
        }
    }

    @ViewBuilder
    private func tabLayer<Content: View>(for tab: JizhangTab, @ViewBuilder content: () -> Content) -> some View {
        if mountedTabs.contains(tab) {
            let active = selectedTab == tab
            content()
                .opacity(active ? 1 : 0)
                .allowsHitTesting(active)
                .accessibilityHidden(!active)
                .zIndex(active ? 1 : 0)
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
        switch current.target {
        case .workspace(let route):
            workspace = NativeWorkspaceSheet(requestID: current.id, route: route)
        case .recording:
            recording = NativeRecordingSheet(requestID: current.id)
            selectedTab = .home
        case .review(let intent):
            activeReviewID = intent.id
            presentedReview = nil
            selectedTab = .assistant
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
