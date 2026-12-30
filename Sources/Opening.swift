import SwiftUI

struct OpeningView: View {
    let ranks: [String]
    let model: PlayModel
    @State private var mode: String
    @State private var landlord: Seat
    @State private var bottomText: String
    @State private var selection = 0
    @State private var picked = Set<Int>()
    @State private var busy = false
    @State private var result: MoveReply?
    private var hasSeventeen: Bool { ranks.count == 17 }
    // 叫到 3 分会立即结束。其余前缀按实际叫分顺序列出，0 代表不叫。
    private let histories = [[], [0], [1], [2], [0, 0], [0, 1], [0, 2], [1, 0], [1, 2], [2, 0]]

    init(ranks: [String], bottom: [String], owner: Seat?, preferred: TableChoice?, bids: [Int], model: PlayModel = .selected) {
        self.model = model
        self.ranks = ranks
        let isLandlord = ranks.count == 20
        _mode = State(
            initialValue: isLandlord
                ? (preferred == .stake ? "stake" : "pure") : (preferred?.rawValue ?? "bid123"))
        _landlord = State(initialValue: isLandlord ? .me : owner == .right ? .right : .left)
        _bottomText = State(initialValue: Pack.display(bottom))
        if let index = histories.firstIndex(of: bids) { _selection = State(initialValue: index) }
        // 地主的三张底牌已在手中。按出现次数预选，避免重复点数全被选中。
        if isLandlord, bottom.count == 3 {
            var indices = Set<Int>()
            for rank in bottom {
                if let id = ranks.indices.first(where: { ranks[$0] == rank && !indices.contains($0) }) {
                    indices.insert(id)
                }
            }
            if indices.count == 3 { _picked = State(initialValue: indices) }
        }
    }

    private func title(_ history: [Int]) -> String {
        if history.isEmpty { return "我先叫" }
        return history.map { $0 == 0 ? "不叫" : "叫 \($0) 分" }.joined(separator: " → ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("起手分析").font(.headline)
                Spacer()
                Text(mode == "pure" ? model.name : "HyperDou · 开局").font(.caption).foregroundStyle(.secondary)
            }
            Picker("分析阶段", selection: $mode) {
                if hasSeventeen {
                    Text("叫分").tag("bid123")
                    Text("叫地主").tag("call")
                    Text("抢地主").tag("rob")
                } else {
                    Text("首出").tag("pure")
                }
                Text("普通加倍").tag("stake")
            }.pickerStyle(.segmented).labelsHidden().disabled(busy)
                .onChange(of: mode) { _, _ in result = nil }
            if hasSeventeen {
                Text(ranks.joined(separator: "  ")).font(.system(size: 14, weight: .medium, design: .rounded))
                if mode == "bid123" {
                    Picker("此前叫分", selection: $selection) {
                        ForEach(histories.indices, id: \.self) { i in Text(title(histories[i])).tag(i) }
                    }
                    .onChange(of: selection) { _, _ in result = nil }
                    .disabled(busy)
                } else if mode == "stake" {
                    HStack {
                        Picker("地主", selection: $landlord) {
                            Text("左家").tag(Seat.left)
                            Text("右家").tag(Seat.right)
                        }.frame(width: 125).onChange(of: landlord) { _, _ in result = nil }
                        TextField("三张底牌，例如 9 6 5", text: $bottomText)
                            .onChange(of: bottomText) { _, _ in result = nil }
                    }.disabled(busy)
                }
            } else {
                Text("请从地主的 20 张初始手牌中选出 3 张底牌。")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 10), spacing: 6) {
                    ForEach(ranks.indices, id: \.self) { i in
                        Button {
                            if picked.contains(i) {
                                picked.remove(i)
                            } else if picked.count < 3 {
                                picked.insert(i)
                            }
                            result = nil
                        } label: {
                            Text(ranks[i]).font(.system(size: 13, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: 32)
                                .background(
                                    picked.contains(i) ? Color.teal : Color.secondary.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 5)
                                )
                                .foregroundStyle(picked.contains(i) ? Color.white : Color.primary)
                        }.buttonStyle(.plain).disabled(busy)
                    }
                }
            }
            Text(
                mode == "pure"
                    ? "按固定地主模式分析首出。"
                    : mode == "bid123"
                        ? "请核对 17 张起手牌和此前的叫分顺序。"
                        : mode == "stake" ? "按地主位置和三张底牌估算普通加倍，不考虑道具。" : "用 Max 叫分策略估计叫抢。此处独立分析，不会点击或写入牌局。"
            )
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("核对并分析") { analyze() }
                    .buttonStyle(.borderedProminent).tint(Color(red: 0.05, green: 0.32, blue: 0.28))
                    .disabled(busy || (!hasSeventeen && picked.count != 3))
                if busy { ProgressView().controlSize(.small) }
                if let result {
                    Text(result.text).foregroundStyle(result.ok ? Color.primary : Color.orange)
                        .fontWeight(.semibold).textSelection(.enabled)
                }
            }
        }.padding(18).frame(width: 410).background(Felt.paper)
    }

    private func analyze() {
        let prefix = mode == "bid123" ? histories[selection] : []
        var bottom = picked.sorted().map { ranks[$0] }
        if mode == "stake" && hasSeventeen {
            guard let cards = try? RoundDraft.cards(bottomText, field: "底牌"),
                cards.count == 3, Pack.valid(ranks + cards)
            else {
                result = MoveReply(ok: false, text: "请核对三张底牌与手牌")
                return
            }
            bottom = cards
        }
        let item = MoveRequest(
            mode: mode, seat: mode == "stake" ? (3 - landlord.rawValue) % 3 : prefix.count,
            hand: ranks, bottom: bottom, bids: prefix, doubles: [], plays: [], model: model)
        let root = Bundle.main.bundleURL.deletingLastPathComponent()
        busy = true
        result = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let answer = MaxEngine.shared.run(item, root: root)
            DispatchQueue.main.async {
                result = answer
                busy = false
            }
        }
    }
}
