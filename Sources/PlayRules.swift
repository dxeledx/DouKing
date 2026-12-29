import Foundation

/// 在记牌和执行模型动作之前，用 HyperDou 的单副牌规则检查牌型与跟牌关系。
enum PlayRules {
    private enum Kind {
        case single, pair, triple, bomb, rocket
        case tripleSingle, triplePair, fourSingles, fourPairs
        case straight, pairRun, plane, planeSingles, planePairs
    }

    private typealias Pattern = (kind: Kind, main: Int)
    private static let order = ["3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K", "A", "2", "小王", "大王"]

    /// beating 由牌局跟踪器提供。连续两家不出后恢复自由领出，此时不能再过牌。
    static func legal(_ move: [String], beating: [String]) -> Bool {
        if beating.isEmpty { return pattern(move) != nil }
        guard let prior = pattern(beating) else { return false }
        if move.isEmpty { return true }
        guard let current = pattern(move), prior.kind != .rocket else { return false }
        if current.kind == .rocket { return true }
        if current.kind == .bomb && prior.kind != .bomb { return true }
        // 同牌型时总张数限定连牌长度，带牌本身不参加点数比较。
        return current.kind == prior.kind && move.count == beating.count && current.main > prior.main
    }

    // 只讨论同一手减少了至少五张的情况，炸弹和王炸的张数均不匹配。
    // 同长度顺子若只有一个更高的起点，才可由规则唯一还原。其他牌型留给视觉识别。
    static func uniqueStraight(beating cards: [String], count: Int) -> [String]? {
        guard (5...11).contains(count), cards.count == count, let prior = pattern(cards),
            prior.kind == .straight, prior.main + 1 == 12 - count
        else { return nil }
        return Array(order[(12 - count)..<12].reversed())
    }

    // 对 1 至 3 张的跟牌穷举全部合法牌型。两张可能是王炸，不能只用对子判断。
    // 四张及以上存在更多附件组合，只允许已证明唯一的同长度顺子。
    static func replies(beating cards: [String], count: Int) -> [[String]] {
        guard !cards.isEmpty else { return [] }
        if (1...3).contains(count) {
            var candidates = order.map { Array(repeating: $0, count: count) }
            if count == 2 { candidates.append(["大王", "小王"]) }
            return candidates.filter { legal($0, beating: cards) }
        }
        if let only = uniqueStraight(beating: cards, count: count) { return [only] }
        return []
    }

    // 已按点数从小到大去重，首尾跨度等于张数减一即可判定连续。2 和王不能组成主链。
    private static func consecutive(_ ranks: [Int]) -> Bool {
        guard let first = ranks.first, let last = ranks.last else { return false }
        return last < 12 && last - first + 1 == ranks.count
    }

    private static func pattern(_ cards: [String]) -> Pattern? {
        guard (1...20).contains(cards.count) else { return nil }
        var count = [Int](repeating: 0, count: order.count)
        for card in cards {
            guard let i = order.firstIndex(of: card) else { return nil }
            count[i] += 1
            guard count[i] <= (i < 13 ? 4 : 1) else { return nil }
        }

        let ranks = count.indices.filter { count[$0] != 0 }
        let first = ranks[0]
        if ranks.count == 1 {
            switch count[first] {
            case 1: return (.single, first)
            case 2: return (.pair, first)
            case 3: return (.triple, first)
            default: return (.bomb, first)
            }
        }
        if ranks == [13, 14] { return (.rocket, first) }
        let pairs = ranks.filter { count[$0] == 2 }
        let triples = ranks.filter { count[$0] == 3 }
        if let quad = count.firstIndex(of: 4) {
            // 四带二单可以带同点的一对。四带两对必须点数不同，否则 134 动作编码无法表示。
            if cards.count == 6 { return (.fourSingles, quad) }
            if cards.count == 8 && pairs.count == 2 { return (.fourPairs, quad) }
            return nil
        }
        if triples.isEmpty {
            guard consecutive(ranks) else { return nil }
            if pairs.isEmpty && ranks.count >= 5 { return (.straight, first) }
            if pairs == ranks && ranks.count >= 3 { return (.pairRun, first) }
            return nil
        }
        if triples.count == 1 {
            guard ranks.count == 2 else { return nil }
            return (pairs.isEmpty ? .tripleSingle : .triplePair, triples[0])
        }

        if consecutive(triples) {
            if ranks == triples { return (.plane, first) }
            // 单翼可拆对子或双王；双翼则要求每组各是一对，且没有散牌。
            if cards.count == 4 * triples.count { return (.planeSingles, triples[0]) }
            if pairs.count == triples.count && ranks.count == 2 * triples.count {
                return (.planePairs, triples[0])
            }
        }
        // 四组三张全连时已优先判为不带的飞机。若仅有三组连续，另一组可拆作三张单翼。
        if triples.count == 4 && ranks == triples {
            if consecutive(Array(triples.suffix(3))) { return (.planeSingles, triples[1]) }
            if consecutive(Array(triples.prefix(3))) { return (.planeSingles, first) }
        }
        return nil
    }
}
