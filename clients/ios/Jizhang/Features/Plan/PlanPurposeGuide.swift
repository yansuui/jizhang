import SwiftUI

/// The same four symbols and colors appear on the cards below the overview.
struct PlanWalletIllustration: View {
    let palette: AppThemePalette

    var body: some View {
        ZStack {
            ForEach(Array(LedgerPurpose.allCases.enumerated()), id: \.element.id) { index, purpose in
                let color = palette.purposeColor(purpose)
                let position = CGFloat(index) - 1.5
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(color.gradient)
                    .frame(width: 24, height: 46)
                    .overlay(alignment: .top) {
                        Image(systemName: purpose.symbol)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(AppThemePalette.contrastingInk(on: color))
                            .padding(.top, 7)
                    }
                    .rotationEffect(.degrees(Double(position) * 12), anchor: .bottom)
                    .offset(x: position * 14, y: abs(position) * 4 - 11)
            }
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(.white.opacity(0.5))
                }
                .overlay(alignment: .trailing) {
                    Capsule()
                        .fill(.white.opacity(0.8))
                        .frame(width: 18, height: 11)
                        .overlay(Circle().fill(palette.widgetGradient[0]).frame(width: 5, height: 5))
                        .offset(x: 2)
                }
                .frame(width: 78, height: 34)
                .offset(y: 16)
        }
        .frame(width: 96, height: 68)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct PlanPurposeGuide: View {
    let ratios: LedgerPurposeAmounts?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("为房租和应急留好钱，再看看还有多少能用来旅行。分配只在账本里做标记，不会在账户之间转账。")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    LedgerCard {
                        Label("收入到账，先分好", systemImage: "1.circle.fill")
                            .font(.headline)
                        Text("点「新增收入」→「记工资并分配」，确认后按比例分成四份。普通收入可在原账单详情里按比例拆四份，无需再记一次。")
                            .font(.subheadline)
                        if let ratios {
                            Divider()
                            Text("示例 · 100 元工资按当前比例分配")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(LedgerPurpose.allCases) { purpose in
                                example(purpose, ratios: ratios, palette: palette)
                            }
                        }
                    }
                    LedgerCard {
                        Label("记支出，选资金用途", systemImage: "2.circle.fill")
                            .font(.headline)
                        Text("比如午餐花了 20 元，分类选「餐饮」，资金用途选「日常必要」。只有「日常必要」会少 20 元。")
                            .font(.subheadline)
                        Text("忘了选用途，可以在「待核对」里打开「未归类账单」补选。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    LedgerCard {
                        Label("看余额，安排下次开销", systemImage: "3.circle.fill")
                            .font(.headline)
                        Text("旅行前看看「随心生活」还剩多少。点开用途卡片可查收支明细，剩下的钱会留到下个月。")
                            .font(.subheadline)
                        Text("调整比例只影响今后的分配，已确认的金额保持不变。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(18)
            }
            .background(palette.canvas)
            .navigationTitle("四用途怎么用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }

    private func example(_ purpose: LedgerPurpose, ratios: LedgerPurposeAmounts, palette: AppThemePalette) -> some View {
        // A 100 yuan example has exactly 10,000 cents, so each basis point is one cent.
        let amount = LedgerFormat.money(ratios[purpose])
        let title = Label {
            Text(purpose.title)
        } icon: {
            Image(systemName: purpose.symbol)
                .foregroundStyle(palette.readableTint(palette.purposeColor(purpose), minimumContrast: 4.5))
        }
        return ViewThatFits(in: .horizontal) {
            HStack {
                title
                Spacer(minLength: 8)
                Text(amount).monospacedDigit().bold()
            }
            VStack(alignment: .leading, spacing: 4) {
                title
                Text(amount).monospacedDigit().bold()
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}
