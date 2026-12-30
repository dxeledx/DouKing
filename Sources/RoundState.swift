import Foundation

enum Pack {
    static let ranks = ["大王", "小王", "2", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "3"]
    static let full = Dictionary(uniqueKeysWithValues: ranks.map { ($0, $0.hasSuffix("王") ? 1 : 4) })
    static func counts(_ cards: [String]) -> [String: Int] {
        Dictionary(grouping: cards, by: { $0 }).mapValues(\.count)
    }
    static func valid(_ cards: [String]) -> Bool {
        counts(cards).allSatisfy { $0.value <= (full[$0.key] ?? 0) }
    }
    static func ordered(_ cards: [String]) -> [String] {
        cards.sorted { (ranks.firstIndex(of: $0) ?? 99) < (ranks.firstIndex(of: $1) ?? 99) }
    }
    static func removing(_ sub: [String], from cards: [String]) -> [String]? {
        var rest = cards
        for rank in sub {
            guard let i = rest.firstIndex(of: rank) else { return nil }
            rest.remove(at: i)
        }
        return rest
    }
    static func display(_ cards: [String]) -> String {
        cards.map { $0 == "大王" ? "大" : ($0 == "小王" ? "小" : $0) }.joined(separator: " ")
    }
}

// 快照以屏幕座位顺序（我、右、左）记录本轮开始前的张数与已知点数下界。
// 已消失的牌只在引擎内部采样，不写成确切的历史动作。
struct ResumeSnapshot: Codable, Equatable {
    let counts: [Int]
    let leader: Int
    let landlord: Int?
    let spent: [[String]]
}

struct MoveRequest: Codable, Equatable {
    var id = 0
    var mode: String
    var seat: Int
    var hand: [String]
    var bottom: [String]
    var bids: [Int]
    var doubles: [Int]
    var plays: [[String]]
    var remaining: [Int]?
    // 漏牌时只把合法的候选历史送入引擎，主记录仍明确保留未知点数。
    var alternatives: [[[String]]]?
    var targets: [[String]]?
    var snapshot: ResumeSnapshot?
    var declarations: [Declaration]?
    var model: PlayModel?
}

struct MoveReply: Codable {
    var id: Int = 0
    var ok: Bool
    var kind: String?
    var value: Int?
    var cards: [String]?
    var text: String
    var consensus: Bool?
    var votes: Int?
    var scenarios: Int?
    var model: String?
    var winEstimate: Double?
    var estimateLabel: String? {
        guard let p = winEstimate, p.isFinite, (0...1).contains(p) else { return nil }
        if p < 0.01 { return "<1%" }
        if p > 0.99 { return ">99%" }
        return "\(Int((100 * p).rounded()))%"
    }
    var command: Command? {
        guard ok else { return nil }
        switch kind {
        case "call", "rob", "stake":
            if let k = kind, let c = TableChoice(rawValue: k), let v = value, (0...1).contains(v) {
                return .choice(c, v)
            }
        case "bid": if let v = value, (0...3).contains(v) { return .bid(v) }
        case "double": if let v = value, (0...1).contains(v) { return .double(v) }
        case "play": if let cards { return cards.isEmpty ? .pass : .play }
        default: break
        }
        return nil
    }
}

enum DealStage { case waiting, bid, reveal, double, play, end }

struct RoundError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// 一局只保存本人的起手牌及已发生的公开动作。手牌、余牌和下一位出牌人均从同一记录派生。
struct RoundState: Equatable {
    var first: Seat?
    var initial = [String]()  // 通常是取底前的 17 张；本家从已拿底的开局接入时可暂存 20 张。
    var mode = "bid123"
    // 叫抢与同期加倍按公开宣告记账。只有在取底或公开牌量确认地主后才进入纯出牌模式。
    var offer: TableChoice?
    var declarations = [Declaration]()
    var isContest: Bool { mode == "auction" || declarations.contains { $0.choice != .stake } }
    mutating func record(_ event: Declaration) {
        guard !declarations.contains(event), declarations.count < 12 else { return }
        if event.choice == .stake {
            if let old = declarations.firstIndex(where: { $0.seat == event.seat && $0.choice == .stake }) {
                if event.value == 2 { declarations[old] = event }
                return
            }
        }
        declarations.append(event)
    }
    var bids = [Int]()
    var bottom = [String]()
    var doubles = [Int]()
    var plays = [[String]]()
    var ended = false
    // 历史与结算图分开保存。胜利角标只能用于终局显示，不能当成确定点数重放。
    var finishBadge: Seat?
    var finisher: Seat? { remaining.first(where: { $0.value == 0 })?.key ?? (ended ? finishBadge : nil) }
    // 单按钮加倍在翻底之前显示，不等于引擎的三家依次加倍。未公开的结果不能写进 doubles。
    var blindOffer = false
    var missingBottom = false
    // 底牌缩略图变灰后只差一个点数时保留原读数供复核，估计阶段不把它送给模型。
    var disputedBottom = [String]()
    var inferredPasses = Set<Int>()
    var inferredPlays = Set<Int>()
    var replayedPlays = Set<Int>()
    // 仅在漏掉整手、但牌数和轮转已经核实时维护。每条候选都通过 play 的完整校验。
    var possibleHistories = [[[String]]]()
    // 历史截断后，接入时的总减牌量减去此前实读的牌，才是无法追溯的点数数量。
    var unknownCount: Int {
        if let snapshot {
            return max(0, 54 - snapshot.counts.reduce(0, +) - snapshot.spent.reduce(0) { $0 + $1.count })
        }
        return plays.reduce(0) { $0 + $1.filter { $0 == "?" }.count }
    }
    // 中途连接或连续缺帧时保留可验证的当前一轮。底牌若属于本人，已经在快照手牌中。
    var segmentCounts: [Seat: Int]?
    var snapshot: ResumeSnapshot?
    var savedHistory = [String]()
    var leadSeat: Seat? { segmentCounts == nil ? landlord : Seat(rawValue: snapshot?.leader ?? 0) }
    var landlord: Seat? {
        if let snapshot { return snapshot.landlord.flatMap(Seat.init(rawValue:)) }
        guard let first else { return nil }
        if mode == "pure" { return first }
        guard let high = bids.max(), high > 0, high == 3 || bids.count == 3,
            let index = bids.firstIndex(of: high)
        else { return nil }
        return first.next(index)
    }
    var phase: DealStage {
        if ended || bids == [0, 0, 0] { return .end }
        if let offer { return offer == .stake ? .double : .bid }
        if mode == "auction" { return .reveal }
        if segmentCounts != nil { return remaining.values.contains(0) ? .end : .play }
        guard first != nil else { return .waiting }
        guard landlord != nil else { return .bid }
        guard bottom.count == 3 || missingBottom else { return .reveal }
        if mode == "full" && doubles.count < (doubles.starts(with: [0, 0]) ? 2 : 3) { return .double }
        if remaining.values.contains(0) { return .end }
        return .play
    }
    var stage: String {
        if !ended, let offer { return offer.title }
        if !ended, mode == "auction" { return "等待定地主" }
        switch phase {
        case .waiting: return "等待开局"
        case .bid: return "叫分"
        case .reveal: return blindOffer ? "亮底前加倍" : "等底牌"
        case .double: return "加倍"
        case .play:
            return snapshot != nil ? "快照恢复" : (missingBottom ? "出牌 · 底牌待补" : (unknownCount > 0 ? "已续接" : "出牌"))
        case .end: return "已结束"
        }
    }
    var next: Seat? {
        if !ended, offer != nil { return .me }
        switch phase {
        case .bid: return first?.next(bids.count)
        case .reveal: return blindOffer ? .me : nil
        case .double: return landlord?.next(1 + doubles.count)
        case .play: return leadSeat?.next(plays.count)
        default: return nil
        }
    }
    var rival: [String] {
        plays.suffix(2).reversed().first { !$0.isEmpty } ?? []
    }
    var rivalOptions: [[String]] {
        guard !possibleHistories.isEmpty else { return [rival] }
        var targets = [[String]]()
        for moves in possibleHistories {
            let current = moves.suffix(2).reversed().first { !$0.isEmpty } ?? []
            if !targets.contains(current) { targets.append(current) }
        }
        return targets
    }
    func safePlay(_ cards: [String]) -> Bool {
        rivalOptions.allSatisfy { PlayRules.legal(cards, beating: $0) }
            && Pack.removing(cards, from: hand) != nil
    }
    var remaining: [Seat: Int] {
        if var counts = segmentCounts, let leadSeat {
            for (i, p) in plays.enumerated() { counts[leadSeat.next(i), default: 0] -= p.count }
            return counts
        }
        guard first != nil else { return [:] }
        var counts: [Seat: Int] = [.me: 17, .left: 17, .right: 17]
        if let lord = landlord, !blindOffer {
            counts[lord] = 20
            for (i, p) in plays.enumerated() { counts[lord.next(i), default: 0] -= p.count }
        }
        return counts
    }
    func played(_ seat: Seat) -> [String] {
        guard let lord = leadSeat else { return [] }
        return plays.enumerated().filter { lord.next($0.offset) == seat }.flatMap(\.element)
    }
    var hand: [String] {
        let all = initial + (landlord == .me && segmentCounts == nil ? bottom : [])
        return Pack.ordered(Pack.removing(played(.me), from: all) ?? [])
    }
    // 有缺口时每个点数显示仍可能在外面的张数上限，不能把各列上限相加当成实际余量。
    // 底牌已包含在地主 20 张中，绝不能再从总数中扣第二次。
    var unseen: [String: Int] {
        guard snapshot != nil || initial.count == 17 || (missingBottom && initial.count == 20) else {
            return [:]
        }
        var pool = Pack.full
        if let snapshot {
            for c in snapshot.spent.joined() { pool[c, default: 0] -= 1 }
        }
        for c in hand + plays.flatMap({ $0 }) where c != "?" { pool[c, default: 0] -= 1 }
        return pool
    }
    var records: [(Seat, String)] {
        guard let first = first ?? leadSeat else { return [] }
        var rows = [(Seat, String)]()
        for (i, b) in bids.enumerated() { rows.append((first.next(i), b == 0 ? "不叫" : "叫 \(b) 分")) }
        for d in declarations where d.choice != .stake { rows.append((d.seat, d.text)) }
        guard let lord = leadSeat else { return rows }
        if segmentCounts != nil {
            rows.append((.me, "局面续接 · 剩 \(initial.count) 张"))
        } else {
            rows.append((lord, "地主 · 底牌 " + (bottom.isEmpty ? "待识别" : Pack.display(bottom))))
        }
        for event in declarations where event.choice == .stake { rows.append((event.seat, event.text)) }
        for (i, d) in doubles.enumerated() { rows.append((lord.next(i + 1), d == 1 ? "加倍" : "不加倍")) }
        for (i, p) in plays.enumerated() {
            let label = p.contains("?") ? "点数未知 · \(p.count) 张" : (p.isEmpty ? "不出" : Pack.display(p))
            let inferred = p.isEmpty ? inferredPasses.contains(i) : inferredPlays.contains(i)
            rows.append((lord.next(i), label + (inferred ? "（推断）" : (replayedPlays.contains(i) ? "（回查）" : ""))))
        }
        return rows
    }
    var history: [String] { savedHistory + records.map { $0.0.label + "  " + $0.1 } }
    var last: [Seat: String] {
        var result = [Seat: String]()
        for (s, text) in records where !text.hasPrefix("地主") { result[s] = text }
        return result
    }
    var request: MoveRequest? {
        if let offer, !ended, plays.isEmpty {
            if offer == .stake {
                guard let lord = landlord, bottom.count == 3, hand.count == (lord == .me ? 20 : 17) else {
                    return nil
                }
                return MoveRequest(
                    mode: offer.rawValue, seat: (3 - lord.rawValue) % 3, hand: hand, bottom: bottom,
                    bids: [], doubles: [], plays: [], declarations: declarations)
            }
            guard hand.count == 17, landlord == nil else { return nil }
            return MoveRequest(
                mode: offer.rawValue, seat: 0, hand: hand, bottom: [], bids: [], doubles: [],
                plays: [], declarations: declarations)
        }
        if let snapshot {
            guard next == .me, phase == .play, hand.count == remaining[.me],
                !plays.contains(where: { $0.contains("?") })
            else { return nil }
            return MoveRequest(
                mode: "snapshot", seat: 0, hand: hand, bottom: bottom, bids: [], doubles: [], plays: plays,
                remaining: Seat.allCases.compactMap { remaining[$0] }, snapshot: snapshot)
        }
        guard next == .me, let first, initial.count == 17 || (missingBottom && initial.count == 20),
            hand.count == remaining[.me]
        else { return nil }
        if blindOffer && phase == .reveal {
            return MoveRequest(
                mode: "covered", seat: (3 - first.rawValue) % 3, hand: hand, bottom: [], bids: bids,
                doubles: [], plays: [])
        }
        var result = MoveRequest(
            mode: missingBottom ? "partial" : mode, seat: (3 - first.rawValue) % 3, hand: hand, bottom: bottom,
            bids: bids,
            doubles: doubles, plays: plays, remaining: (0..<3).compactMap { remaining[first.next($0)] })
        if !possibleHistories.isEmpty {
            // 按点数顺序分层取样，避免把所有分支都交给搜索而耗尽倒计时。
            let n = possibleHistories.count
            let indices = n <= 3 ? Array(0..<n) : [n / 2, 0, n - 1]
            result.alternatives = indices.map { possibleHistories[$0] }
            result.targets = rivalOptions
        }
        return result
    }
    mutating func start(_ seat: Seat, hand: [String], mode: String) throws {
        guard hand.count == 17, Pack.valid(hand), ["pure", "full", "bid123"].contains(mode) else {
            throw RoundError("请核对取底前的 17 张手牌")
        }
        self = RoundState(first: seat, initial: Pack.ordered(hand), mode: mode)
    }
    mutating func bid(_ value: Int) throws {
        guard phase == .bid, (0...3).contains(value), value == 0 || value > (bids.max() ?? 0) else {
            throw RoundError("叫分顺序冲突，请核对")
        }
        bids.append(value)
    }
    mutating func reveal(_ cards: [String]) throws {
        guard phase == .reveal, cards.count == 3, Pack.valid(initial + cards) else {
            throw RoundError("底牌与起手牌冲突")
        }
        blindOffer = false
        bottom = Pack.ordered(cards)
    }

    // 地主的 20 张或农民的 17 张与公开动作守恒时就可以记牌，不把未读取的底牌写成任何具体点数。
    mutating func beginWithoutBottom(_ cards: [String]) throws {
        guard let lord = landlord, mode != "full", phase == .reveal, Pack.valid(cards),
            cards.count == (lord == .me ? 20 : 17)
        else { throw RoundError("尚未确认起手张数") }
        blindOffer = false
        initial = Pack.ordered(cards)
        missingBottom = true
    }

    // 两个读数都能组成合法整局时，先用公开手牌继续。地主已拿到的三张必须
    // 仍算在 20 张起手内，既不能扣掉也不能在重放时再加一次。
    mutating func suspendBottom(alternate: [String]) {
        guard mode == "pure", phase == .play, let lord = landlord, !missingBottom,
            bottom.count == 3, alternate.count == 3, possibleHistories.isEmpty
        else { return }
        var provisional = self
        provisional.disputedBottom = bottom
        if lord == .me { provisional.initial = Pack.ordered(initial + bottom) }
        provisional.bottom = []
        provisional.missingBottom = true
        var test = provisional
        guard (try? test.recoverBottom(alternate)) != nil,
            test.hand == hand, test.remaining == remaining
        else { return }
        self = provisional
    }

    // 后面读清底牌时从同一份起始手牌重放已确认动作。若有冲突，原记录保持原样。
    mutating func recoverBottom(_ cards: [String]) throws {
        guard missingBottom, let lord = landlord, cards.count == 3 else { return }
        var next = self
        if lord == .me {
            guard let pre = Pack.removing(cards, from: initial) else { throw RoundError("底牌不在地主起手中") }
            next.initial = pre
        }
        next.missingBottom = false
        next.disputedBottom = []
        next.plays = []
        try next.reveal(cards)
        for move in plays { try next.play(move) }
        self = next
    }
    mutating func double(_ value: Int) throws {
        guard phase == .double, [0, 1].contains(value) else { throw RoundError("加倍轮次冲突") }
        doubles.append(value)
    }
    mutating func play(_ cards: [String]) throws {
        if !possibleHistories.isEmpty {
            try extendHistories([cards])
            return
        }
        guard phase == .play, let s = next, let lord = leadSeat, cards.count <= (remaining[s] ?? 0),
            PlayRules.legal(cards, beating: rival)
        else { throw RoundError("出牌顺序或牌型冲突，请核对") }
        if s == .me && Pack.removing(cards, from: hand) == nil { throw RoundError("所出牌不在本人手牌中") }
        // 公开底牌属于地主。地主已出的同点数优先抵扣，保留未打出的底牌。
        var reserved = segmentCounts == nil ? bottom : []
        for card in played(lord) + (s == lord ? cards : []) {
            if let i = reserved.firstIndex(of: card) { reserved.remove(at: i) }
        }
        guard reserved.count <= (remaining[lord] ?? 0) - (s == lord ? cards.count : 0) else {
            throw RoundError("地主余牌不足以包含未打出的底牌")
        }
        var known = hand + plays.flatMap { $0 } + (s == .me ? [] : cards)
        if let snapshot { known += snapshot.spent.flatMap { $0 } }
        guard Pack.valid(known + (lord == .me ? [] : reserved)) else {
            throw RoundError("点数超出一副牌或与公开底牌冲突")
        }
        plays.append(Pack.ordered(cards))
    }

    // 只补对手单张。下一手会继续淘汰与整副牌、公开底牌或跟牌关系冲突的候选。
    mutating func missedSingle() throws {
        guard phase == .play, snapshot == nil, let next, next != .me, !missingBottom, unknownCount < 2 else {
            throw RoundError("需要重新核对桌面")
        }
        let index = plays.count
        try extendHistories(Pack.ranks.map { [$0] })
        if !plays[index].contains("?") { inferredPlays.insert(index) }
    }

    private mutating func extendHistories(_ choices: [[String]]) throws {
        let bases = possibleHistories.isEmpty ? [plays] : possibleHistories
        var paths = [[[String]]]()
        for history in bases {
            for move in choices {
                var trial = self
                trial.possibleHistories = []
                trial.plays = history
                guard (try? trial.play(move)) != nil else { continue }
                paths.append(trial.plays)
            }
        }
        guard !paths.isEmpty else { throw RoundError("后续动作与剩余候选都不相符") }
        mergeHistories(paths)
    }

    private mutating func mergeHistories(_ paths: [[[String]]]) {
        guard let head = paths.first else { return }
        var common = head
        for i in head.indices {
            if paths.dropFirst().contains(where: { $0[i] != head[i] }) {
                common[i] = Array(repeating: "?", count: head[i].count)
            } else if plays.indices.contains(i), plays[i].contains("?") {
                inferredPlays.insert(i)
            }
        }
        plays = common
        possibleHistories = paths.count > 1 ? paths : []
    }

    mutating func resolveVisible(_ e: Evidence) {
        guard !possibleHistories.isEmpty, let lead = leadSeat, !plays.isEmpty else { return }
        for i in plays.indices.suffix(2) where plays[i].contains("?") {
            let seat = lead.next(i)
            guard let observed = e.played[seat], !observed.isEmpty, e.remaining[seat] == remaining[seat] else {
                continue
            }
            let matching = possibleHistories.filter { $0[i] == observed }
            if !matching.isEmpty {
                mergeHistories(matching)
                inferredPlays.remove(i)
            }
        }
    }
    mutating func undo() {
        ended = false
        finishBadge = nil
        if !plays.isEmpty {
            plays.removeLast()
            if !possibleHistories.isEmpty {
                var seen = Set<[[String]]>()
                let prefixes = possibleHistories.map { Array($0.dropLast()) }.filter {
                    seen.insert($0).inserted
                }
                mergeHistories(prefixes)
            }
            inferredPasses.remove(plays.count)
            inferredPlays.remove(plays.count)
            replayedPlays.remove(plays.count)
        } else if segmentCounts != nil {
            self = RoundState()
        } else if !declarations.isEmpty && (declarations.last?.choice == .stake || bottom.isEmpty) {
            let item = declarations.removeLast()
            if item.seat == .me { offer = item.choice }
        } else if !doubles.isEmpty {
            doubles.removeLast()
        } else if !bottom.isEmpty {
            bottom = []
        } else if !bids.isEmpty {
            if missingBottom && initial.count == 20 {
                self = RoundState()
                return
            }
            missingBottom = false
            blindOffer = false
            bids.removeLast()
        } else {
            self = RoundState()
        }
    }
}
