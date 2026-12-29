import SwiftUI

/// 空闲时只显示可以立即使用的入口。连线后把整块空间交给牌局和决策。
struct WelcomeDesk: View {
    @ObservedObject var desk: Desk

    var body: some View {
        VStack(spacing: 15) {
            GeometryReader { geo in
                let short = geo.size.height < 405
                let margin = max(35, geo.size.width * 0.058)
                ZStack {
                    RadialGradient(
                        colors: [
                            Color(red: 0.10, green: 0.48, blue: 0.385),
                            Color(red: 0.026, green: 0.292, blue: 0.252),
                            Color(red: 0.016, green: 0.185, blue: 0.172),
                        ],
                        center: UnitPoint(x: 0.74, y: 0.30), startRadius: 0, endRadius: geo.size.width * 0.81)
                    // 右侧线条作为扇形手牌的衬底，左侧保持完整的文字对比度。
                    ForEach(0..<6, id: \.self) { i in
                        Circle().stroke(Felt.gold.opacity(i == 1 ? 0.18 : 0.075), lineWidth: i == 1 ? 1.5 : 1)
                            .frame(width: geo.size.width * (0.385 + CGFloat(i) * 0.058))
                            .position(x: geo.size.width * 0.737, y: geo.size.height * 0.54)
                    }
                    HStack(spacing: 20) {
                        VStack(alignment: .leading, spacing: short ? 13 : 18) {
                            HStack(spacing: 7) {
                                Image(systemName: "cpu")
                                Text("HyperDou-Max").fontWeight(.semibold)
                                Circle().fill(Color.white.opacity(0.6)).frame(width: 3, height: 3)
                                Text("本地推理")
                            }
                            .foregroundStyle(Felt.gold)
                            .font(.system(size: 13, weight: .medium)).padding(.vertical, 7).padding(
                                .horizontal, 12
                            )
                            .background(Color.white.opacity(0.085), in: Capsule())
                            VStack(alignment: .leading, spacing: 10) {
                                Text("连接斗地主牌桌").font(.system(size: short ? 33 : 40, weight: .bold))
                                    .foregroundStyle(.white)
                                Text("选择游戏或投屏窗口，从叫分开始跟踪。\n自动记录三家出牌，轮到你时显示建议。")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.77)).lineSpacing(6)
                            }
                            Button(action: desk.choose) {
                                HStack(spacing: 10) {
                                    Image(systemName: "macwindow")
                                    Text("选择窗口")
                                    Text("⌘ L").font(.system(size: 12, weight: .semibold, design: .rounded))
                                        .opacity(0.6).padding(.leading, 9)
                                }.font(.system(size: 15, weight: .semibold)).foregroundStyle(Felt.pine)
                                    .padding(.horizontal, 22).frame(height: 46).background(
                                        LinearGradient(
                                            colors: [Color(red: 1, green: 0.88, blue: 0.60), Felt.gold],
                                            startPoint: .top, endPoint: .bottom),
                                        in: RoundedRectangle(cornerRadius: 12)
                                    )
                                    .shadow(color: .black.opacity(0.10), radius: 7, y: 4)
                            }.buttonStyle(.plain).padding(.top, short ? 2 : 9)
                        }
                        Spacer()
                    }.padding(.horizontal, margin)
                    CardFan()
                        .scaleEffect(min(1.20, geo.size.width / 1060, geo.size.height / 390))
                        .position(x: geo.size.width * 0.735, y: geo.size.height * 0.50)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            HStack(spacing: 14) {
                entry("导入截图", hint: "分析已保存的牌桌画面", symbol: "photo.on.rectangle", action: desk.load)
                entry("体验示例", hint: "用示例牌局试一次叫分", symbol: "play.rectangle.fill", action: desk.showExample)
                entry("本机样本", hint: "查看保存的截图和记录", symbol: "folder.fill", action: desk.openSamples)
            }.frame(height: 91)
            HStack(spacing: 7) {
                Image(systemName: "lock.fill").font(.system(size: 11))
                Text(desk.sampling ? "仅采集选中的窗口，样本保存在本机" : "采样已关闭，画面仅在本机识别")
                Spacer()
                Text(
                    "DouKing  \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")"
                )
                .monospacedDigit()
            }.padding(.horizontal, 4).font(.system(size: 12)).foregroundStyle(Felt.slate)
        }
    }
    private func entry(_ title: String, hint: String, symbol: String, action: @escaping () -> Void) -> some View
    {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .semibold)).frame(width: 44, height: 44)
                    .foregroundStyle(Felt.pine).background(
                        Felt.pine.opacity(0.078), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Felt.ink)
                    Text(hint).font(.system(size: 12)).foregroundStyle(Felt.slate).lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(
                    Felt.slate.opacity(0.54))
            }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 18)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 15))
                .overlay(RoundedRectangle(cornerRadius: 15).stroke(Felt.pine.opacity(0.085), lineWidth: 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct CardFan: View {
    var body: some View {
        ZStack {
            card(
                "K", "suit.diamond.fill", .white,
                [Color(red: 0.98, green: 0.78, blue: 0.29), Color(red: 0.85, green: 0.46, blue: 0.06)]
            )
            .rotationEffect(.degrees(-19)).offset(x: -90, y: 12)
            card(
                "Q", "suit.heart.fill", .white,
                [Color(red: 0.98, green: 0.33, blue: 0.26), Color(red: 0.72, green: 0.11, blue: 0.10)]
            )
            .rotationEffect(.degrees(-3)).offset(x: -13, y: -5)
            card("A", "suit.spade.fill", Felt.pine, [.white, Color(red: 0.99, green: 0.956, blue: 0.86)])
                .rotationEffect(.degrees(14)).offset(x: 73, y: 13)
        }.frame(width: 400, height: 310)
    }
    private func card(_ rank: String, _ symbol: String, _ ink: Color, _ colors: [Color]) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16).fill(
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: 13).stroke(ink.opacity(0.19), lineWidth: 1).padding(7)
            Image(systemName: symbol).font(.system(size: 76, weight: .semibold)).padding(.top, 7)
            ForEach([0, 180], id: \.self) { angle in
                VStack(spacing: 2) {
                    Text(rank).font(.system(size: 28, weight: .bold, design: .serif))
                    Image(systemName: symbol).font(.system(size: 15))
                }.offset(x: -52, y: -73).rotationEffect(.degrees(Double(angle)))
            }
        }.frame(width: 156, height: 224).foregroundStyle(ink)
            .shadow(color: .black.opacity(0.20), radius: 16, x: 0, y: 12)
    }
}
