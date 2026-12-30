import SwiftUI

// 修正页只修改草稿。每次校验都从第一步重放，取消时不影响桌面上的牌局。
struct RoundDraft {
    var first: Seat?
    var mode: String
    var hand: String
    var bids: String
    var bottom: String
    var doubles: String
    var plays: String
    private let source: RoundState

    init(original: RoundState, visibleHand: [String], visibleBottom: [String]) {
        source = original
        let fresh = original.first == nil
        first = original.first
        mode =
            fresh && visibleBottom.count == 3 ? "pure" : original.mode == "auction" ? "bid123" : original.mode
        hand = Pack.display(fresh ? visibleHand : original.hand)
        bids = original.bids.map(String.init).joined(separator: " ")
        bottom = Pack.display(fresh && visibleBottom.count == 3 ? visibleBottom : original.bottom)
        doubles = original.doubles.map(String.init).joined(separator: " ")
        plays = original.plays.map { $0.isEmpty ? "-" : Pack.display($0) }.joined(separator: "\n")
    }

    // 支持 334410JQ、大王、小王和逐张分隔的记法。未知字符必须显式报错。
    static func cards(_ text: String, field: String) throws -> [String] {
        var result: [String] = []
        var source = text.uppercased().replacingOccurrences(of: "大王", with: "大")
            .replacingOccurrences(of: "小王", with: "小")[...]
        while let char = source.popFirst() {
            if char.isWhitespace || ",，、".contains(char) { continue }
            let rank: String
            switch char {
            case "大", "D": rank = "大王"
            case "小", "X": rank = "小王"
            case "1" where source.first == "0":
                source.removeFirst()
                rank = "10"
            default: rank = String(char)
            }
            guard Pack.ranks.contains(rank) else { throw RoundError("\(field)有无法识别的点数「\(char)」") }
            result.append(rank)
            guard result.count <= 20 else { throw RoundError("\(field)不能超过 20 张") }
        }
        guard Pack.valid(result) else { throw RoundError("\(field)有点数超出一副牌") }
        return result
    }

    private func values(_ text: String, field: String) throws -> [Int] {
        var result: [Int] = []
        for c in text where !c.isWhitespace && !",，、".contains(c) {
            guard let n = Int(String(c)), result.count < 3 else {
                throw RoundError("\(field)请按顺序输入至多三个数字")
            }
            result.append(n)
        }
        return result
    }

    func replay() throws -> RoundState {
        guard let first else { throw RoundError(mode == "pure" ? "请选择地主" : "请选择最先叫分的人") }
        let current = try Self.cards(hand, field: "当前手牌")
        let kitty = try Self.cards(bottom, field: "底牌")
        let calls = mode == "pure" ? [] : try values(bids, field: "叫分")
        let factors = mode == "full" ? try values(doubles, field: "加倍") : []
        var moves = [[String]]()
        for line in plays.split(whereSeparator: { $0.isNewline || $0 == ";" || $0 == "；" }) {
            let turn = line.trimmingCharacters(in: .whitespaces)
            if turn.isEmpty { continue }
            guard moves.count < 162 else { throw RoundError("出牌记录过长，请只保留本局") }
            if ["-", "过", "不出"].contains(turn) {
                moves.append([])
            } else {
                let step = "第 \(moves.count + 1) 手"
                let move = try Self.cards(turn, field: step)
                guard !move.isEmpty else { throw RoundError("\(step)缺少牌面，不出请填 -") }
                moves.append(move)
            }
        }

        // 先用同一套地主判定反推取底前的手牌，再交给正式状态机验证所有动作。
        // 地主打过的底牌也在历史里，必须先补回本人已出的牌，再扣掉三张底。
        let lord = RoundState(first: first, mode: mode, bids: calls).landlord
        guard kitty.isEmpty || kitty.count == 3 else { throw RoundError("底牌请填写三张，未亮底请留空") }
        if !moves.isEmpty && (lord == nil || kitty.isEmpty) {
            throw RoundError("补录出牌需要确定地主并填写底牌")
        }
        var initial = current
        if let lord {
            for (i, cards) in moves.enumerated() where lord.next(i) == .me { initial += cards }
            if lord == .me {
                guard let before = Pack.removing(kitty, from: initial) else {
                    throw RoundError("自己的手牌和已出牌中找不到这三张底牌")
                }
                initial = before
            }
        }
        guard initial.count == 17 else {
            throw RoundError("推算出取底前有 \(initial.count) 张，应为 17 张。请核对手牌和出牌记录")
        }
        var state = RoundState()
        try state.start(first, hand: initial, mode: mode)
        for value in calls { try state.bid(value) }
        if !kitty.isEmpty { try state.reveal(kitty) }
        for value in factors { try state.double(value) }
        if !moves.isEmpty && state.phase == .double { throw RoundError("出牌前需补全加倍记录") }
        for (i, move) in moves.enumerated() {
            let actor = state.next?.label ?? ""
            do { try state.play(move) } catch {
                throw RoundError("第 \(i + 1) 手\(actor) · \(error.localizedDescription)")
            }
        }
        guard state.hand == Pack.ordered(current) else { throw RoundError("重放后的手牌与当前手牌不符") }
        // 补录的是地主确定后的出牌时，仍保留原桌的叫抢和同时加倍宣告。
        if mode == "pure", source.mode == mode, source.landlord == state.landlord, source.bottom == state.bottom
        {
            state.declarations = source.declarations
            if moves.isEmpty && source.offer == .stake { state.offer = .stake }
        }
        return state
    }
}

struct RoundEditor: View {
    let original: RoundState
    let visibleHand: [String]
    let visibleBottom: [String]
    let accept: (RoundState) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: RoundDraft
    private let pine = Color(red: 0.046, green: 0.267, blue: 0.230)

    init(
        original: RoundState, visibleHand: [String], visibleBottom: [String],
        accept: @escaping (RoundState) -> Void
    ) {
        self.original = original
        self.visibleHand = visibleHand
        self.visibleBottom = visibleBottom
        self.accept = accept
        _draft = State(
            initialValue: RoundDraft(
                original: original, visibleHand: visibleHand,
                visibleBottom: visibleBottom))
    }

    var body: some View {
        let preview = Result { try draft.replay() }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("校正本局").font(.title2.bold()).foregroundStyle(pine)
                Spacer()
                Button("还原") {
                    draft = RoundDraft(
                        original: original, visibleHand: visibleHand, visibleBottom: visibleBottom)
                }
            }
            HStack(spacing: 15) {
                Picker("玩法", selection: $draft.mode) {
                    Text("叫分").tag("bid123")
                    Text("叫分与加倍").tag("full")
                    Text("固定地主").tag("pure")
                }.pickerStyle(.segmented)
                Picker(draft.mode == "pure" ? "地主" : "首叫", selection: $draft.first) {
                    Text("请选择").tag(Seat?.none)
                    ForEach(Seat.allCases, id: \.self) { seat in
                        Text(seat.label).tag(Optional(seat))
                    }
                }.frame(width: 146)
            }
            HStack {
                Text("当前手牌")
                TextField("只填手中剩余的牌，大小王可写大、小", text: $draft.hand)
                Button("用画面手牌") { draft.hand = Pack.display(visibleHand) }.disabled(visibleHand.isEmpty)
            }
            HStack {
                Text("三张底牌")
                TextField("未亮底请留空", text: $draft.bottom)
                Button("用画面底牌") { draft.bottom = Pack.display(visibleBottom) }
                    .disabled(visibleBottom.count != 3)
                if draft.mode != "pure" {
                    Text("叫分").padding(.leading, 8)
                    TextField("0 1 2", text: $draft.bids).frame(width: 72)
                }
                if draft.mode == "full" {
                    Text("加倍")
                    TextField("0 1 0", text: $draft.doubles).frame(width: 72)
                }
            }
            Text(instructions).font(.callout).foregroundStyle(.secondary)
            Divider()
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("出牌记录").font(.headline)
                    Text("从地主起每行一手，不出填 -，请勿跳过任何人。")
                        .font(.callout).foregroundStyle(.secondary)
                    TextEditor(text: $draft.plays)
                        .font(.system(size: 14, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(5).background(.white, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                        .accessibilityLabel("出牌记录")
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text("按顺序核对").font(.headline)
                    switch preview {
                    case .success(let round):
                        Text(round.stage + (round.next.map { " · 轮到" + $0.label } ?? ""))
                            .foregroundStyle(pine).fontWeight(.medium)
                        Text(
                            [Seat.left, .me, .right].map { "\($0.label) \(round.remaining[$0] ?? 0) 张" }
                                .joined(separator: "    ")
                        ).monospacedDigit()
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(round.history.enumerated()), id: \.offset) { _, text in
                                    Text(text).frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }.textSelection(.enabled)
                    case .failure(let error):
                        Text(error.localizedDescription).foregroundStyle(.orange).fixedSize(
                            horizontal: false, vertical: true)
                        Spacer()
                    }
                }
                .font(.callout)
                .frame(width: 230, alignment: .leading)
            }.frame(height: 196)
            Divider()
            HStack {
                Text("出牌顺序为我 → 右家 → 左家 → 我").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("确认校正") {
                    if case .success(let state) = preview {
                        accept(state)
                        dismiss()
                    }
                }.buttonStyle(.borderedProminent).disabled((try? preview.get()) == nil)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .textFieldStyle(.roundedBorder)
        .tint(pine)
        .padding(22)
        .frame(width: 660)
        .background(Color(red: 0.973, green: 0.967, blue: 0.943))
        .environment(\.colorScheme, .light)
    }

    private var instructions: String {
        switch draft.mode {
        case "pure": return "不清楚叫分历史时，可指定地主，按纯出牌模式重建。"
        case "full": return "从首叫起依次填分，0 为不叫。加倍从地主下家开始，1 加倍，0 不加。仅填已发生的动作。"
        default: return "从首叫起依次填分，0 为不叫。未叫分请留空，不清楚叫分历史时可选固定地主。"
        }
    }
}
