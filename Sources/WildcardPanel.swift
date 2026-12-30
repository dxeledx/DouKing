import SwiftUI

/// 单癞子不使用普通场的轮转和模型。目标既可取本帧可见动作，也可手填客户端声明的点数。
struct WildcardPanel: View {
    @ObservedObject var desk: Desk
    @State private var source = 0
    @State private var manual = ""
    @State private var onlyChanged = false
    @State private var result: (Query, [WildMove], String)?

    private struct Query: Equatable {
        let hand: [String]
        let rank: String
        let target: [String]?
    }
    private var query: Query {
        let target: [String]?
        switch source {
        case 1: target = []
        case 2:
            let cards = try? RoundDraft.cards(manual, field: "跟牌")
            target = cards?.isEmpty == false ? cards : nil
        default: target = desk.visibleRival
        }
        return Query(hand: desk.cards.map(\.rank), rank: desk.wildRank, target: target)
    }
    var body: some View {
        let current = query
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("单癞子", systemImage: "suit.diamond.fill").font(.headline)
                    Spacer()
                    Text("牌型参考").foregroundStyle(Felt.gold)
                }
                Text("选择癞子点数，查看实体牌和声明牌型。\n仅在本机试算，不会点击游戏。")
                    .font(.system(size: 12)).lineSpacing(3).foregroundStyle(.white.opacity(0.86))
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16).foregroundStyle(.white).background(
                Felt.pine)
            VStack(alignment: .leading, spacing: 10) {
                Picker("本局癞子", selection: Binding(get: { desk.wildRank }, set: desk.chooseWild)) {
                    Text("选择点数").tag("")
                    ForEach(PlayRules.order.prefix(13), id: \.self) { rank in Text(rank).tag(rank) }
                }
                Picker("目标", selection: $source) {
                    Text("按画面").tag(0)
                    Text("领出").tag(1)
                    Text("指定跟牌").tag(2)
                }.labelsHidden().pickerStyle(.segmented)
                if source == 2 {
                    TextField("对手声明的牌，例如 7 7 7 9", text: $manual).textFieldStyle(.roundedBorder)
                } else {
                    Text(
                        current.target.map { $0.isEmpty ? "自由领出" : "跟牌  " + Pack.display($0) }
                            ?? "等待读清本家按钮和对手出牌"
                    )
                    .lineLimit(2).foregroundStyle(Felt.slate)
                }
                Divider()
                let ready = result?.0 == current
                let items = ready ? (result?.1 ?? []) : []
                let rows = onlyChanged ? items.filter { !$0.replaced.isEmpty } : items
                HStack {
                    Text("可组牌型  \(rows.count)").font(.subheadline.bold())
                    Spacer()
                    Toggle("只看替代", isOn: $onlyChanged).toggleStyle(.checkbox)
                }
                if rows.isEmpty {
                    let message = !ready ? "正在核对手牌…" : !items.isEmpty ? "当前可用的牌型无需替代" : result?.2 ?? ""
                    Text(message).font(.callout).foregroundStyle(Felt.slate)
                        .multilineTextAlignment(.center).padding(.horizontal, 18)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(rows, id: \.self) { entry in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(alignment: .firstTextBaseline) {
                                        Text(entry.title).foregroundStyle(
                                            entry.bomb ? Felt.vermilion : Felt.pine)
                                        Text(Pack.display(entry.face)).fontWeight(.semibold).textSelection(
                                            .enabled)
                                    }
                                    if !entry.replaced.isEmpty {
                                        Text(
                                            "拿  " + Pack.display(entry.held) + "  ·  " + current.rank + " 代 "
                                                + Pack.display(entry.replaced)
                                        )
                                        .font(.caption).foregroundStyle(Felt.slate)
                                    }
                                }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Felt.pine.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }.id(current.rank + String(source) + manual)
                }
                Text("同一牌型优先用原牌。单出按原点数，不能替代王，软炸不带牌。炸弹之间请按所在房间的规则比较。")
                    .font(.caption).foregroundStyle(Felt.slate).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 14).padding(.bottom, 14)
        }
        .frame(width: 332).frame(minHeight: 470).background(.white.opacity(0.85))
        .clipShape(RoundedRectangle(cornerRadius: 15)).tint(Felt.pine)
        .task(id: current) {
            // 候选数随癞子张数快速增长。只在点数变化时计算，旧画面算完后不可覆盖新目标。
            guard !current.rank.isEmpty else {
                result = (current, [], "先选择本局的癞子点数")
                return
            }
            guard let target = current.target else {
                result = (current, [], source == 2 ? "请填入有效点数" : "也可以选择「领出」或「指定跟牌」")
                return
            }
            do {
                let moves = try await Task.detached(priority: .utility) {
                    try SingleWild.moves(hand: current.hand, wild: current.rank, beating: target)
                }.value
                guard !Task.isCancelled else { return }
                result = (current, moves, "当前手牌没有匹配的牌型")
            } catch {
                if !Task.isCancelled { result = (current, [], error.localizedDescription) }
            }
        }
    }
}
