import SwiftUI

@MainActor final class LedgerResource<Value>: ObservableObject {
    @Published private(set) var value: Value?
    @Published private(set) var error: String?
    @Published private(set) var loading = false
    private var generation = 0

    func load(_ operation: @MainActor () async throws -> Value) async {
        generation += 1
        let ticket = generation
        loading = true
        error = nil
        defer { if generation == ticket { loading = false } }
        do {
            let result = try await operation()
            guard generation == ticket, !Task.isCancelled else { return }
            value = result
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func clear() {
        generation += 1
        value = nil
        error = nil
        loading = false
    }
}

struct LedgerCard<Content: View>: View {
    let content: Content
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(alignment: .leading, spacing: 16) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(palette.cardBorder, lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(palette.isDark ? 0.22 : 0.045), radius: 14, y: 6)
    }
}

struct LedgerSectionHeading: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline.weight(.bold))
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LedgerLoadingView: View {
    var title = "正在读取…"
    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(title).font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).padding(.vertical, 28)
    }
}

struct LedgerErrorView: View {
    let message: String
    var showingPrevious = false
    var retry: (() -> Void)? = nil
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(alignment: .leading, spacing: 10) {
            Label(showingPrevious ? "刷新失败，当前为上次读取的数据" : "暂时无法读取", systemImage: "exclamationmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.warningTint)
            Text(message).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            if let retry {
                Button(action: retry) {
                    Text("重试")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.warningTint)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(palette.warningTint.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.95))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(palette.warningTint.opacity(palette.isDark ? 0.14 : 0.09), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

struct LedgerEmptyView: View {
    let title: String
    var message: String = "有新的记录后，会显示在这里。"
    var symbol: String = "tray"
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(palette.accent)
                .frame(width: 56, height: 56)
                .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).padding(.vertical, 28)
    }
}

struct LedgerMetric: View {
    let title: String
    let value: String
    var tint: Color = .primary
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            RollingMoneyText(text: value, font: .system(.title3, design: .rounded).weight(.bold), color: tint, minimumScaleFactor: 0.65)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LedgerSymbol: View {
    let name: String
    var color: Color? = nil
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let resolved = color ?? palette.accent
        Image(systemName: name).font(.system(size: 17, weight: .semibold))
            .foregroundStyle(resolved).frame(width: 42, height: 42)
            .background(resolved.opacity(palette.isDark ? 0.18 : 0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct LedgerTransactionRow: View {
    let transaction: LedgerTransaction
    let metadata: LedgerMetadata
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let isIncome = transaction.type == .income
        let categoryHash = transaction.categoryId.utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
        let badgeColor: Color = transaction.isRefund
            ? palette.chartPalette[2]
            : (isIncome ? palette.incomeTint : palette.chartColor(at: categoryHash))
        let symbol = transaction.isRefund
            ? "arrow.uturn.backward"
            : (isIncome ? "arrow.down.left" : "arrow.up.right")
        HStack(alignment: .center, spacing: 12) {
            LedgerSymbol(name: symbol, color: badgeColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(transaction.note.isEmpty ? metadata.categoryName(transaction.categoryId) : transaction.note)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                HStack(spacing: 6) {
                    Text(metadata.categoryName(transaction.categoryId))
                    Text("·").foregroundStyle(.tertiary)
                    Text(metadata.accountName(transaction.accountId))
                    Text("·").foregroundStyle(.tertiary)
                    Text(LedgerFormat.timeOnly(transaction.date))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 4) {
                Text(transaction.sign + LedgerFormat.money(transaction.amountCents))
                    .font(.system(.subheadline, design: .rounded).weight(.bold)).monospacedDigit()
                    .foregroundStyle(isIncome ? palette.incomeTint : Color.primary)
                if transaction.isRefund {
                    StatusBadgePill(title: "退款", color: palette.chartPalette[2])
                }
            }
        }.padding(.vertical, 6)
            // A plain-styled Button only hit-tests its drawn subviews, so the gap between the note
            // and the amount used to be inert. Fill the row's own frame with the tap target.
            .contentShape(Rectangle())
    }
}

struct LedgerFieldRow: View {
    let title: String
    let value: String
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing).textSelection(.enabled)
        }.font(.subheadline).padding(.vertical, 4)
    }
}

struct LedgerAvailabilityView: View {
    let title: String
    let symbol: String
    let message: String
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ScrollView {
            LedgerCard {
                LedgerEmptyView(title: title, message: message, symbol: symbol)
                Text("当前 iOS 版本先提供浏览功能。现有数据仍保存在服务器，可继续通过现有客户端管理。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(20)
        }
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}
