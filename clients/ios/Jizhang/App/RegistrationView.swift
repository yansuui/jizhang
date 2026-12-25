import SwiftUI

@MainActor
struct RegistrationView: View {
    @ObservedObject var session: AppSession
    let serverAddress: String
    @Environment(\.dismiss) private var dismiss
    @State private var draft = RegistrationDraft()
    @State private var showsPassword = false
    @FocusState private var focusedField: AuthenticationField?
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    intro(palette: palette)
                    fields(palette: palette)
                    if let message = session.errorMessage {
                        Label(message, systemImage: "exclamationmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(AuthenticationAppearance(palette: palette).errorTint)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(message)
                    }
                    submitButton(palette: palette)
                    Text("如果注册后网络中断，可返回登录页使用刚设置的账号和密码登录。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
                .padding(20)
            }
            .background(palette.canvas.ignoresSafeArea())
            .jizhangSoftScrollEdge()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("邀请码注册")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(session.isBusy)
                }
            }
        }
        .interactiveDismissDisabled(session.isBusy)
        .onDisappear {
            draft.password = ""
            draft.confirmation = ""
            draft.invitationCode = ""
        }
    }

    private func intro(palette: AppThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("用邀请码开启自己的账本")
                .font(.headline)
            Text("账单、AI 对话和助手配置只属于当前账号。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Label(
                (try? ServerAddress.parse(serverAddress).host) ?? "请先在登录页设置服务器地址",
                systemImage: "network"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
    }

    private func fields(palette: AppThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            field("邀请码") {
                boxed(
                    TextField("邀请码", text: $draft.invitationCode)
                        .focused($focusedField, equals: .invitation)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .username },
                    palette: palette,
                    isFocused: focusedField == .invitation
                )
            }
            field("账号") {
                boxed(
                    TextField("3–64 位字母、数字、点、下划线或短横线", text: $draft.username)
                        .textContentType(.username)
                        .focused($focusedField, equals: .username)
                        .submitLabel(.next)
                        .onSubmit {
                            focusedField = AuthenticationField.password.forPasswordVisibility(showsPassword)
                        },
                    palette: palette,
                    isFocused: focusedField == .username
                )
            }
            field("密码") {
                passwordRow(palette: palette)
            }
            field("再次输入密码") {
                confirmationRow(palette: palette)
            }
            Text("账号为 3–64 位英文字母、数字、点、下划线或短横线；密码为 8–128 位。邀请码只能使用一次。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .disabled(session.isBusy)
        .padding(18)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
    }

    private func field<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.subheadline.weight(.medium))
            content()
        }
    }

    private func boxed<Content: View>(
        _ content: Content, palette: AppThemePalette, isFocused: Bool
    ) -> some View {
        content
            .padding(.horizontal, 14)
            .authenticationFieldSurface(palette: palette, isFocused: isFocused)
    }

    private func passwordRow(palette: AppThemePalette) -> some View {
        HStack(spacing: 4) {
            ZStack(alignment: .leading) {
                SecureField("密码", text: $draft.password)
                    .focused($focusedField, equals: .password)
                    .opacity(showsPassword ? 0 : 1)
                    .disabled(showsPassword)
                    .allowsHitTesting(!showsPassword)
                    .accessibilityHidden(showsPassword)
                TextField("密码", text: $draft.password)
                    .focused($focusedField, equals: .passwordVisible)
                    .opacity(showsPassword ? 1 : 0)
                    .disabled(!showsPassword)
                    .allowsHitTesting(showsPassword)
                    .accessibilityHidden(!showsPassword)
            }
            .textContentType(.newPassword)
            .submitLabel(.next)
            .onSubmit {
                focusedField = AuthenticationField.confirmation.forPasswordVisibility(showsPassword)
            }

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

    private func confirmationRow(palette: AppThemePalette) -> some View {
        ZStack(alignment: .leading) {
            SecureField("再次输入密码", text: $draft.confirmation)
                .focused($focusedField, equals: .confirmation)
                .opacity(showsPassword ? 0 : 1)
                .disabled(showsPassword)
                .allowsHitTesting(!showsPassword)
                .accessibilityHidden(showsPassword)
            TextField("再次输入密码", text: $draft.confirmation)
                .focused($focusedField, equals: .confirmationVisible)
                .opacity(showsPassword ? 1 : 0)
                .disabled(!showsPassword)
                .allowsHitTesting(showsPassword)
                .accessibilityHidden(!showsPassword)
        }
        .textContentType(.newPassword)
        .submitLabel(.go)
        .onSubmit(submit)
        .padding(.horizontal, 14)
        .authenticationFieldSurface(
            palette: palette,
            isFocused: focusedField == .confirmation || focusedField == .confirmationVisible
        )
    }

    private func submitButton(palette: AppThemePalette) -> some View {
        let disabled = session.isBusy || draft.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || draft.password.isEmpty || draft.confirmation.isEmpty
            || draft.invitationCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button(action: submit) {
            HStack(spacing: 10) {
                if session.isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(AuthenticationAppearance(palette: palette).spinnerTint)
                        .accessibilityHidden(true)
                }
                Text(session.isBusy ? "正在创建账本…" : "注册并登录")
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.jizhangProminent)
        .disabled(disabled)
    }

    private func togglePasswordVisibility() {
        let focused = focusedField
        showsPassword.toggle()
        focusedField = focused?.forPasswordVisibility(showsPassword)
    }

    private func submit() {
        guard !session.isBusy else { return }
        focusedField = nil
        Task {
            await session.register(serverAddress: serverAddress, draft: draft)
            if session.api != nil {
                draft.password = ""
                draft.confirmation = ""
                draft.invitationCode = ""
                dismiss()
            }
        }
    }
}
