import SwiftUI

enum PlayModel: String, Codable, CaseIterable, Identifiable {
    case maxWP = "max_wp"
    case maxADP = "max_adp"
    case net
    case zeroWP = "douzero_wp"
    case zeroADP = "douzero_adp"

    var id: String { rawValue }
    static var selected: PlayModel {
        UserDefaults.standard.string(forKey: "playModel").flatMap(PlayModel.init(rawValue:)) ?? .maxWP
    }
    var name: String {
        switch self {
        case .maxWP: return "HyperDou-Max · 胜率"
        case .maxADP: return "HyperDou-Max · 得分"
        case .net: return "HyperDou-Net"
        case .zeroWP: return "DouZero · 胜率"
        case .zeroADP: return "DouZero · 得分"
        }
    }
    var short: String {
        switch self {
        case .maxWP: return "Max WP"
        case .maxADP: return "Max ADP"
        case .net: return "Net"
        case .zeroWP: return "DouZero WP"
        case .zeroADP: return "DouZero ADP"
        }
    }
    var explanation: String {
        switch self {
        case .maxWP: return "以获胜为目标，保留残局搜索，缩短中盘等待。"
        case .maxADP: return "考虑倍数和预期得分，使用完整搜索。与 0.9.1 一致。"
        case .net: return "只用 HyperDou 策略网络，不展开搜索。"
        case .zeroWP: return "三席独立网络，按获胜目标给合法动作评分。"
        case .zeroADP: return "三席独立网络，按含炸弹倍数的得分给动作评分。"
        }
    }
}

struct ModelPicker: View {
    @ObservedObject var desk: Desk
    @State private var shown = false
    var body: some View {
        Button {
            shown.toggle()
        } label: {
            HStack(spacing: 5) {
                Text(desk.model.name).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.85)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("出牌模型，" + desk.model.name)
        .help("选择出牌模型。所有模型共用 HyperDou 的叫分和加倍策略。")
        .popover(isPresented: $shown) {
            VStack(alignment: .leading, spacing: 5) {
                Text("出牌模型").font(.headline).padding(.bottom, 4)
                ForEach(PlayModel.allCases) { m in
                    Button {
                        desk.changeModel(m)
                        shown = false
                    } label: {
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: m == desk.model ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(m == desk.model ? Felt.pine : Felt.slate)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(m.name).font(.system(size: 13, weight: .semibold))
                                Text(m.explanation).font(.system(size: 12)).foregroundStyle(Felt.slate)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(9)
                        .background(m == desk.model ? Felt.pine.opacity(0.08) : .clear,
                                    in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!desk.canChangeModel)
                }
                Divider().padding(.vertical, 3)
                Text(desk.canChangeModel
                    ? "叫分、叫抢和普通加倍共用 HyperDou。自动出牌时如主模型响应过慢，DouZero WP 可接手本轮。估算胜率来自其对建议动作的评分，仅供参考。"
                    : "本手正在选牌或等待回读，确认后即可切换。")
                    .font(.caption).foregroundStyle(Felt.slate).fixedSize(horizontal: false, vertical: true)
            }.padding(15).frame(width: 332).foregroundStyle(Felt.ink).background(Felt.paper)
        }
    }
}
