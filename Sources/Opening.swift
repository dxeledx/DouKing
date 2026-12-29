import SwiftUI

struct OpeningView: View {
    let ranks: [String]
    @State private var selection = 0
    @State private var picked = Set<Int>()
    @State private var busy = false
    @State private var result: MoveReply?
    private var isBid: Bool { ranks.count == 17 }
    // 叫到 3 分会立即结束。其余前缀按实际叫分顺序列出，0 代表不叫。
    private let histories = [[], [0], [1], [2], [0, 0], [0, 1], [0, 2], [1, 0], [1, 2], [2, 0]]

    private func title(_ history: [Int]) -> String {
        if history.isEmpty { return "我先叫" }
        return history.map { $0 == 0 ? "不叫" : "叫 \($0) 分" }.joined(separator: " → ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(isBid ? "起手叫分" : "地主首出").font(.headline)
                Spacer()
                Text("HyperDou-Max").font(.caption).foregroundStyle(.secondary)
            }
            if isBid {
                Text(ranks.joined(separator: "  ")).font(.system(size: 14, weight: .medium, design: .rounded))
                Picker("此前叫分", selection: $selection) {
                    ForEach(histories.indices, id: \.self) { i in Text(title(histories[i])).tag(i) }
                }
                .onChange(of: selection) { _, _ in result = nil }
                .disabled(busy)
                Text("仅适用于三人 0–3 分叫分阶段。请核对 17 张初始手牌。")
                    .font(.caption).foregroundStyle(.secondary)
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
                Text("按固定地主模式分析第一手，忽略叫分和加倍历史。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button("核对并分析") { analyze() }
                    .buttonStyle(.borderedProminent).tint(Color(red: 0.05, green: 0.32, blue: 0.28))
                    .disabled(busy || (!isBid && picked.count != 3))
                if busy { ProgressView().controlSize(.small) }
                if let result {
                    Text(result.text).foregroundStyle(result.ok ? Color.primary : Color.orange)
                        .fontWeight(.semibold).textSelection(.enabled)
                }
            }
        }.padding(18).frame(width: 410)
    }

    private func analyze() {
        let prefix = isBid ? histories[selection] : []
        let item = MoveRequest(
            mode: isBid ? "bid123" : "pure", seat: prefix.count,
            hand: ranks, bottom: picked.sorted().map { ranks[$0] }, bids: prefix, doubles: [], plays: [])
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
