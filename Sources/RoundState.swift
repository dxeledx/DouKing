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
}

struct MoveReply: Codable {
    var id: Int = 0
    var ok: Bool
    var kind: String?
    var value: Int?
    var cards: [String]?
    var text: String
    var consensus: Bool?
    var command: Command? {
        guard ok else { return nil }
        switch kind {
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
    var bids = [Int]()
    var bottom = [String]()
    var doubles = [Int]()
    var plays = [[String]]()
    var ended = false
    // 单按钮加倍在翻底之前显示，不等于引擎的三家依次加倍。未公开的结果不能写进 doubles。
    var blindOffer = false
    var missingBottom = false
    var inferredPasses = Set<Int>()
    var inferredPlays = Set<Int>()
    var replayedPlays = Set<Int>()
    // 中途连接的部分牌局从某次已确认的自由领出开始。保留公开张数，不伪造首叫者、
    // 地主或已经消失的牌。只有取得完整历史时才允许把牌局交给 Max 和自动点击器。
    var segmentCounts: [Seat: Int]?
    var savedHistory = [String]()
    var leadSeat: Seat? { segmentCounts == nil ? landlord : .me }
    var landlord: Seat? {
        guard let first else { return nil }
        if mode == "pure" { return first }
        guard let high = bids.max(), high > 0, high == 3 || bids.count == 3,
            let index = bids.firstIndex(of: high)
        else { return nil }
        return first.next(index)
    }
    var phase: DealStage {
        if ended || bids == [0, 0, 0] { return .end }
        if segmentCounts != nil { return remaining.values.contains(0) ? .end : .play }
        guard first != nil else { return .waiting }
        guard landlord != nil else { return .bid }
        guard bottom.count == 3 || missingBottom else { return .reveal }
        if mode == "full" && doubles.count < (doubles.starts(with: [0, 0]) ? 2 : 3) { return .double }
        if remaining.values.contains(0) { return .end }
        return .play
    }
    var stage: String {
        switch phase {
        case .waiting: return "等待开局"
        case .bid: return "叫分"
        case .reveal: return blindOffer ? "亮底前加倍" : "等底牌"
        case .double: return "加倍"
        case .play: return segmentCounts != nil ? "中途记牌" : (missingBottom ? "出牌 · 底牌待补" : "出牌")
        case .end: return "已结束"
        }
    }
    var next: Seat? {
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
    var remaining: [Seat: Int] {
        if var counts = segmentCounts {
            for (i, p) in plays.enumerated() { counts[Seat.me.next(i), default: 0] -= p.count }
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
        let all = initial + (landlord == .me ? bottom : [])
        return Pack.ordered(Pack.removing(played(.me), from: all) ?? [])
    }
    // 两家的未打出牌合计。底牌已包含在地主 20 张中，绝不能再从总数中扣第二次。
    var unseen: [String: Int] {
        guard segmentCounts == nil, initial.count == 17 || (missingBottom && initial.count == 20) else {
            return [:]
        }
        var pool = Pack.full
        for c in hand + plays.flatMap({ $0 }) { pool[c, default: 0] -= 1 }
        return pool
    }
    var records: [(Seat, String)] {
        guard let first = first ?? leadSeat else { return [] }
        var rows = [(Seat, String)]()
        for (i, b) in bids.enumerated() { rows.append((first.next(i), b == 0 ? "不叫" : "叫 \(b) 分")) }
        guard let lord = leadSeat else { return rows }
        if segmentCounts != nil {
            rows.append((.me, "中途接入 · 剩 \(initial.count) 张"))
        } else {
            rows.append((lord, "地主 · 底牌 " + (bottom.isEmpty ? "待识别" : Pack.display(bottom))))
        }
        for (i, d) in doubles.enumerated() { rows.append((lord.next(i + 1), d == 1 ? "加倍" : "不加倍")) }
        for (i, p) in plays.enumerated() {
            let label = p.isEmpty ? "不出" : Pack.display(p)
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
        guard next == .me, let first, initial.count == 17 || (missingBottom && initial.count == 20),
            hand.count == remaining[.me]
        else { return nil }
        if blindOffer && phase == .reveal {
            return MoveRequest(
                mode: "covered", seat: (3 - first.rawValue) % 3, hand: hand, bottom: [], bids: bids,
                doubles: [], plays: [])
        }
        return MoveRequest(
            mode: missingBottom ? "partial" : mode, seat: (3 - first.rawValue) % 3, hand: hand, bottom: bottom,
            bids: bids,
            doubles: doubles, plays: plays, remaining: (0..<3).compactMap { remaining[first.next($0)] })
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

    // 后面读清底牌时从同一份起始手牌重放已确认动作。若有冲突，原记录保持原样。
    mutating func recoverBottom(_ cards: [String]) throws {
        guard missingBottom, let lord = landlord, cards.count == 3 else { return }
        var next = self
        if lord == .me {
            guard let pre = Pack.removing(cards, from: initial) else { throw RoundError("底牌不在地主起手中") }
            next.initial = pre
        }
        next.missingBottom = false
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
        let known = hand + plays.flatMap { $0 } + (s == .me ? [] : cards)
        guard Pack.valid(known + (lord == .me ? [] : reserved)) else {
            throw RoundError("点数超出一副牌或与公开底牌冲突")
        }
        plays.append(Pack.ordered(cards))
    }
    mutating func undo() {
        ended = false
        if !plays.isEmpty {
            plays.removeLast()
            inferredPasses.remove(plays.count)
            inferredPlays.remove(plays.count)
            replayedPlays.remove(plays.count)
        } else if segmentCounts != nil {
            self = RoundState()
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
