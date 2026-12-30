import Foundation

// 单癞子参考只枚举手上确实能拿出的牌。实体点数与声明点数分开，结果不能作为 Max 请求或点击指令。
struct WildMove: Hashable {
    let held: [String]
    let face: [String]
    let replaced: [String]
    let title: String
    let bomb: Bool
    let main: Int
}

enum SingleWild {
    static func moves(hand: [String], wild: String, beating: [String]) throws -> [WildMove] {
        let order = PlayRules.order
        guard let w = order.firstIndex(of: wild), w < 13 else { throw RoundError("先选择本局的癞子点数") }
        guard (1...20).contains(hand.count), Pack.valid(hand) else { throw RoundError("等待清晰的手牌") }
        let prior = PlayRules.pattern(beating)
        if !beating.isEmpty && prior == nil { throw RoundError("请填对手声明的牌型，例如 7 7 7 9") }
        if prior?.kind == .bomb || prior?.kind == .rocket {
            throw RoundError("不同房间的炸弹排序有差异。切到「领出」可查看自己能组成的炸弹。")
        }
        let count = Pack.counts(hand)
        let available = order.map { count[$0, default: 0] }
        let stock = available[w]
        var found = Set<WildMove>()
        // 普通点数优先用原牌，缺少的张数才从癞子中扣除。大小王始终按原牌使用。
        func price(_ rank: Int, _ n: Int) -> Int {
            if rank == w { return n }
            if rank >= 13 && n > available[rank] { return 99 }
            return max(0, n - available[rank])
        }
        func emit(_ needs: [Int]) {
            let size = needs.reduce(0, +)
            guard size <= hand.count, beating.isEmpty || size == beating.count || size == 2 || size == 4 else {
                return
            }
            var held = [String]()
            var face = [String]()
            var missing = [String]()
            for i in order.indices.reversed() where needs[i] > 0 {
                let n = needs[i]
                let spent = price(i, n)
                guard spent <= stock else { return }
                face += Array(repeating: order[i], count: n)
                if i != w {
                    held += Array(repeating: order[i], count: n - spent)
                    missing += Array(repeating: order[i], count: spent)
                }
            }
            // 单出恢复原点数，纯癞子也只列原点数，不把同一组实体牌虚列成十三种炸弹。
            let spent = needs[w] + missing.count
            guard spent <= stock, !held.isEmpty || missing.isEmpty, PlayRules.legal(face, beating: beating),
                let form = PlayRules.pattern(face)
            else { return }
            if form.kind == .fourPairs || form.kind == .fourSingles {
                guard form.main != w, available[form.main] == 4 else { return }
            }
            let title: String
            switch form.kind {
            case .single: title = "单张"
            case .pair: title = "对子"
            case .triple: title = "三张"
            case .tripleSingle: title = "三带一"
            case .triplePair: title = "三带二"
            case .fourSingles: title = "四带二"
            case .fourPairs: title = "四带两对"
            case .straight: title = "顺子"
            case .pairRun: title = "连对"
            case .plane: title = "飞机"
            case .planeSingles: title = "飞机带单"
            case .planePairs: title = "飞机带对"
            case .rocket: title = "王炸"
            case .bomb: title = form.main == w ? "纯癞炸" : missing.isEmpty ? "硬炸" : "软炸"
            }
            held += Array(repeating: wild, count: spent)
            found.insert(
                WildMove(
                    held: Pack.ordered(held), face: face, replaced: missing, title: title,
                    bomb: form.kind == .bomb || form.kind == .rocket, main: form.main))
        }
        // 枚举主链，再为三张、四张和飞机配附件。按点数递增生成，避免排列顺序产生重复结果。
        func body(_ start: Int, _ length: Int, _ copies: Int) {
            var needs = Array(repeating: 0, count: order.count)
            var cost = 0
            for i in start..<(start + length) {
                needs[i] = copies
                cost += price(i, copies)
            }
            let n = length * copies
            guard cost <= stock, n <= hand.count else { return }
            emit(needs)
            guard copies >= 3 else { return }
            let wings = copies == 4 ? 2 : length
            for k in [1, 2]
            where n + k * wings <= hand.count && (beating.isEmpty || n + k * wings == beating.count) {
                func add(_ lower: Int, _ left: Int, _ used: Int) {
                    guard left > 0 else {
                        emit(needs)
                        return
                    }
                    for i in lower..<order.count where !(start..<(start + length)).contains(i) {
                        // 单翼可拆对子，不能再以同一点数凑出一组四条。双翼为不同的对子。
                        let limit = i >= 13 ? 1 : k == 1 ? 3 : 2
                        let before = needs[i]
                        guard before + k <= limit else { continue }
                        let next = used - price(i, before) + price(i, before + k)
                        guard next <= stock else { continue }
                        needs[i] += k
                        add(k == 1 ? i : i + 1, left - 1, next)
                        needs[i] = before
                    }
                }
                add(0, wings, cost)
            }
        }
        for i in order.indices {
            for copies in 1...(i >= 13 ? 1 : 4) { body(i, 1, copies) }
        }
        if available[13] == 1 && available[14] == 1 { emit(Array(repeating: 0, count: 13) + [1, 1]) }
        for (copies, minLength) in [(1, 5), (2, 3), (3, 2)] {
            for length in minLength...12 where length * copies <= hand.count {
                for start in 0...(12 - length) { body(start, length, copies) }
            }
        }
        // 只按能否出完、是否炸弹、替代张数和长度展示，不给出胜率或冒用模型建议。
        func key(_ move: WildMove) -> (Int, Int, Int, Int, Int) {
            (
                move.held.count == hand.count ? 0 : 1, move.bomb ? 1 : 0, move.replaced.count, -move.held.count,
                move.main
            )
        }
        return found.sorted {
            let a = key($0)
            let b = key($1)
            return a == b ? $0.face.lexicographicallyPrecedes($1.face) : a < b
        }
    }
}
