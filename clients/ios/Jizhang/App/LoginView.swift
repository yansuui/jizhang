import SwiftUI

@MainActor
struct LoginView: View {
    @ObservedObject var session: AppSession
    @State private var username = ""
    @State private var password = ""
    @State private var serverAddress = ServerAddress.defaultAddress
    @State private var showsPassword = false
    @State private var showsConnection = false
    @State private var connectionError: String?
    @State private var loadedPreferences = false
    @State private var showsRegistration = false
    @FocusState private var focusedField: AuthenticationField?
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ScrollView {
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
                                .onSubmit {
                                    focusedField = AuthenticationField.password.forPasswordVisibility(showsPassword)
                                }
                                .padding(.horizontal, 14)
                                .authenticationFieldSurface(palette: palette, isFocused: focusedField == .username)
                        }
                        VStack(alignment: .leading, spacing: 7) {
                            Text("密码").font(.subheadline.weight(.medium))
                            HStack {
                                // Both fields stay in the hierarchy so toggling visibility
                                // moves focus instead of destroying the keyboard's first responder.
                                ZStack(alignment: .leading) {
                                    SecureField("输入密码", text: $password)
                                        .focused($focusedField, equals: .password)
                                        .opacity(showsPassword ? 0 : 1)
                                        .disabled(showsPassword)
                                        .allowsHitTesting(!showsPassword)
                                        .accessibilityHidden(showsPassword)
                                    TextField("输入密码", text: $password)
                                        .focused($focusedField, equals: .passwordVisible)
                                        .opacity(showsPassword ? 1 : 0)
                                        .disabled(!showsPassword)
                                        .allowsHitTesting(showsPassword)
                                        .accessibilityHidden(!showsPassword)
                                }
                                .textContentType(.password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.go)
                                .onSubmit(submit)
                                Button(action: togglePasswordVisibility) {
                                    Image(systemName: showsPassword ? "eye.slash" : "eye")
                                        .foregroundStyle(.secondary)
                                        .frame(width: 44, height: 44)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(showsPassword ? "隐藏密码" : "显示密码")
                            }
                            .padding(.leading, 14)
                            .padding(.trailing, 2)
                            .authenticationFieldSurface(
                                palette: palette,
                                isFocused: focusedField == .password || focusedField == .passwordVisible
                            )
                        }
                    }
                    .disabled(session.isBusy)

                    if let message = session.errorMessage {
                        Label(message, systemImage: "exclamationmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(AuthenticationAppearance(palette: palette).errorTint)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(message)
                    }

                    let loginDisabled = session.isBusy || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty
                    Button(action: submit) {
                        HStack(spacing: 10) {
                            if session.isBusy {
                                ProgressView()
                                    .tint(AuthenticationAppearance(palette: palette).spinnerTint)
                                    .accessibilityHidden(true)
                            }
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
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .buttonStyle(.jizhangSecondary)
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
                            .onSubmit(applyServerAddress)
                            .onChange(of: serverAddress) { _, _ in connectionError = nil }
                            .padding(.horizontal, 14)
                            .authenticationFieldSurface(palette: palette, isFocused: focusedField == .server)
                        if let connectionError {
                            Label(connectionError, systemImage: "exclamationmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(AuthenticationAppearance(palette: palette).errorTint)
                                .fixedSize(horizontal: false, vertical: true)
                        }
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
            .padding(.top, 24)
            .background(alignment: .top) {
                AtmosphericHeaderBackdrop(height: 240)
                    .allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: AtmosphericHeaderBackdrop.coordinateSpaceName)
        .background(palette.canvas.ignoresSafeArea())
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

    private func togglePasswordVisibility() {
        let focused = focusedField
        showsPassword.toggle()
        focusedField = focused?.forPasswordVisibility(showsPassword)
    }

    private func applyServerAddress() {
        focusedField = nil
        do {
            // Apply only to this login draft. AppSession owns persistence and session identity.
            serverAddress = try ServerAddress.parse(serverAddress).absoluteString
            connectionError = nil
            showsConnection = false
        } catch {
            connectionError = error.localizedDescription
        }
    }
}

/// Login and registration share routing so Return never focuses a hidden credential field.
enum AuthenticationField: Hashable {
    case invitation, username, server
    case password, passwordVisible, confirmation, confirmationVisible

    func forPasswordVisibility(_ isVisible: Bool) -> AuthenticationField {
        switch self {
        case .password, .passwordVisible:
            return isVisible ? .passwordVisible : .password
        case .confirmation, .confirmationVisible:
            return isVisible ? .confirmationVisible : .confirmation
        default:
            return self
        }
    }
}

/// Busy submit buttons use the disabled elevated surface, not their enabled accent/pill fill.
struct AuthenticationAppearance {
    let palette: AppThemePalette

    var spinnerTint: Color {
        palette.busyIndicatorTint
    }

    var errorTint: Color {
        let cardInk = palette.readableTint(palette.destructiveText, on: palette.cardSurface, minimumContrast: 4.5)
        return palette.readableTint(cardInk, on: palette.canvas, minimumContrast: 4.5)
    }
}

extension View {
    func authenticationFieldSurface(palette: AppThemePalette, isFocused: Bool = false) -> some View {
        frame(minHeight: 48)
            .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isFocused
                            ? palette.readableTint(palette.accent, on: palette.elevatedRow)
                            : palette.cardBorder,
                        lineWidth: isFocused ? 1.5 : 1
                    )
            )
    }
}
