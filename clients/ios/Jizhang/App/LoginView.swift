import SwiftUI

@MainActor
struct LoginView: View {
    @ObservedObject var session: AppSession
    @State private var username = ""
    @State private var password = ""
    @State private var serverAddress = ServerAddress.defaultAddress
    @State private var showsPassword = false
    @State private var showsConnection = false
    @State private var loadedPreferences = false
    @State private var showsRegistration = false
    @FocusState private var focusedField: Field?
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    private enum Field: Hashable { case username, password, server }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 180)
                VStack(spacing: 24) {
                    brand(palette: palette)
                        .padding(.top, 4)
                    HeroOverviewCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("欢迎回来")
                                .font(.title2.weight(.bold))
                            Text("登录你的账本，让收支一目了然。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        VStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 7) {
                                Text("账号").font(.subheadline.weight(.medium))
                                TextField("输入账本账号", text: $username)
                                    .textContentType(.username)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .submitLabel(.next)
                                    .focused($focusedField, equals: .username)
                                    .onSubmit { focusedField = .password }
                                    .loginField(background: palette.elevatedRow)
                            }
                            VStack(alignment: .leading, spacing: 7) {
                                Text("密码").font(.subheadline.weight(.medium))
                                HStack {
                                    Group {
                                        if showsPassword { TextField("输入密码", text: $password) }
                                        else { SecureField("输入密码", text: $password) }
                                    }
                                    .textContentType(.password)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .focused($focusedField, equals: .password)
                                    .submitLabel(.go)
                                    .onSubmit(submit)
                                    Button { showsPassword.toggle() } label: {
                                        Image(systemName: showsPassword ? "eye.slash" : "eye")
                                            .foregroundStyle(.secondary)
                                            .frame(width: 44, height: 44)
                                    }
                                    .accessibilityLabel(showsPassword ? "隐藏密码" : "显示密码")
                                }
                                .padding(.leading, 14)
                                .background(palette.elevatedRow)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.cardBorder))
                            }
                        }
                        .disabled(session.isBusy)

                        if let message = session.errorMessage {
                            Label(message, systemImage: "info.circle")
                                .font(.subheadline)
                                .foregroundStyle(palette.warningTint)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel(message)
                        }

                        let loginDisabled = session.isBusy || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty
                        Button(action: submit) {
                            HStack(spacing: 10) {
                                if session.isBusy { ProgressView().tint(palette.pillActiveForeground) }
                                Text(session.isRestoring ? "正在恢复登录…" : session.isBusy ? "正在登录…" : "登录账本")
                                    .fontWeight(.semibold)
                                if !session.isBusy { Image(systemName: "arrow.right") }
                            }
                            .foregroundStyle(loginDisabled ? Color.secondary : palette.pillActiveForeground)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(loginDisabled ? palette.elevatedRow : palette.pillActiveBackground, in: Capsule())
                        }
                        .buttonStyle(SpringCardButtonStyle(scale: 0.97))
                        .disabled(loginDisabled)

                        Button("邀请码注册") {
                            focusedField = nil
                            password = ""
                            session.clearError()
                            showsRegistration = true
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.accent)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .disabled(session.isBusy)

                        if session.isRestoring {
                            Button("改用账号密码登录") { session.cancelRestore() }
                                .frame(maxWidth: .infinity, minHeight: 44)
                        } else if session.canRetryRestore {
                            Button("重试恢复上次登录") { Task { await session.restore(force: true) } }
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .disabled(session.isBusy)
                        }
                    }

                    DisclosureGroup(isExpanded: $showsConnection) {
                        VStack(alignment: .leading, spacing: 12) {
                            TextField("https://你的服务器", text: $serverAddress)
                                .keyboardType(.URL)
                                .textContentType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .focused($focusedField, equals: .server)
                                .submitLabel(.done)
                                .loginField(background: palette.elevatedRow)
                            Text("填写记账服务的 HTTPS 地址。AI 模型接口在登录后的 AI 设置中配置。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 12)
                    } label: {
                        Label("连接你的账本", systemImage: "network")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .frame(minHeight: 44)
                    }
                    .disabled(session.isBusy)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 0.75))

                    Text("看清收支 · 安排生活")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .padding(.bottom, 24)
                }
                .frame(maxWidth: 460)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity)
                .padding(.top, -116)
                .zIndex(1)
            }
        }
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showsRegistration, onDismiss: { session.clearError() }) {
            RegistrationView(session: session, serverAddress: serverAddress)
        }
        .onAppear {
            guard !loadedPreferences else { return }
            loadedPreferences = true
            serverAddress = session.savedServerAddress
            username = session.savedUsername
        }
    }

    private func brand(palette: AppThemePalette) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "leaf.fill")
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(palette.accent)
                .frame(width: 72, height: 72)
                .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 0.75))
                .shadow(color: Color.black.opacity(palette.isDark ? 0.28 : 0.08), radius: 14, y: 6)
                .accessibilityHidden(true)
            Text("记账")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .foregroundStyle(palette.headerInk)
            Text("让每一笔，都有答案。")
                .font(.subheadline)
                .foregroundStyle(palette.headerInk.opacity(0.75))
        }
    }

    private func submit() {
        guard !session.isBusy else { return }
        focusedField = nil
        Task {
            await session.signIn(serverAddress: serverAddress, username: username, password: password)
            if session.api != nil { password = "" }
        }
    }
}

private extension View {
    func loginField(background: Color) -> some View {
        padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
