import Foundation

enum GameResult: String, Codable, CaseIterable {
    case win, loss, draw, unknown, interrupted
    var title: String {
        switch self {
        case .win: return "胜"
        case .loss: return "负"
        case .draw: return "流局"
        case .unknown: return "待确认"
        case .interrupted: return "未打完"
        }
    }
    var decided: Bool { self == .win || self == .loss }
}

extension RoundState {
    var personalResult: GameResult {
        guard phase == .end else { return .unknown }
        if bids == [0, 0, 0] { return .draw }
        guard let lord = landlord, let last = finisher else { return .unknown }
        // 农民两席共享胜负。先出完者不是本人，也可能是本方胜利。
        return (last == lord) == (lord == .me) ? .win : .loss
    }
}

struct TableScore: Codable, Equatable {
    var balance: String?
    var base: Int?
    var multiplier: Int?
    var change: Int?
    var result: GameResult?
    var hasColumns = false

    // 结算栏的“万”是客户端缩写。保留原始精度供展示和导出，折算的整数仅用于核对与近似汇总。
    var abbreviation: String?
    var changeText: String? {
        guard let change else { return nil }
        if let abbreviation { return (change < 0 ? "−" : "+") + abbreviation }
        return (change > 0 ? "+" : "") + String(change)
    }
    private struct Amount {
        let n: Int
        let abbreviation: String?
        let precision: Int
        let explicit: Bool

        init?(_ source: String) {
            let text = source.replacingOccurrences(of: "−", with: "-")
            let minus = text.first == "-"
            explicit = minus || text.first == "+"
            let body = explicit ? String(text.dropFirst()) : text
            let unit = body.hasSuffix("万")
            let raw = unit ? String(body.dropLast()) : body
            let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
            guard raw.utf8.count <= 10, !parts.isEmpty, parts.count == 1 || (unit && parts.count == 2),
                parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } })
            else { return nil }
            let decimals = parts.count == 2 ? parts[1].count : 0
            guard decimals <= 4, let value = Int(parts.joined()), value > 0 else { return nil }
            let step = unit ? [10000, 1000, 100, 10, 1][decimals] : 1
            guard value <= 99_999_999 / step else { return nil }
            n = value * step * (minus ? -1 : 1)
            precision = step
            abbreviation = unit ? body : nil
        }
    }

    static func read(_ words: [Word], layout: TableLayout) -> TableScore {
        var value = TableScore()
        let items = words.map { (TableProfile.compact($0.text), $0.box, $0.score) }
        func unique(_ fits: (String, CGRect) -> Bool) -> CGRect? {
            let matches = items.filter { fits($0.0, $0.1) }
            return matches.count == 1 ? matches[0].1 : nil
        }
        func number(near anchor: CGPoint, dx: CGFloat, dy: CGFloat) -> Int? {
            let nums = items.compactMap { text, box, confidence -> Int? in
                guard abs(box.midX - anchor.x) < dx, abs(box.midY - anchor.y) < dy,
                    confidence >= 0.45, text.utf8.count <= 12
                else { return nil }
                let str = text.replacingOccurrences(of: "−", with: "-")
                guard let n = Int(str), (-99_999_999...99_999_999).contains(n),
                    n > 0 && str.allSatisfy(\.isNumber)
                else { return nil }
                return n
            }
            return nums.count == 1 ? nums.first : nil
        }
        // 定位表头后只取本人的第一行。奖励区的头衔分、余豆、另外两行或动画中的数字不相加。
        if let b = unique({ ["底分", "厎分"].contains($0) && (0.36...0.49).contains($1.midX) }),
            let m = unique({ $0 == "倍数" && (0.50...0.62).contains($1.midX) }),
            let c = unique({ $0 == "欢乐豆" && (0.65...0.77).contains($1.midX) }),
            (0.42...0.62).contains(b.midY), abs(b.midY - m.midY) < 0.02, abs(c.midY - m.midY) < 0.02
        {
            value.hasColumns = true
            let y = c.midY + 0.074
            let base = number(near: CGPoint(x: b.midX, y: y), dx: 0.026, dy: 0.021)
            let times = number(near: CGPoint(x: m.midX, y: y), dx: 0.025, dy: 0.021)
            func amount(row: Int) -> Amount? {
                let line = y + CGFloat(row) * 0.078
                let matches = items.compactMap { text, box, confidence -> Amount? in
                    guard abs(box.midX - c.midX) < 0.034, abs(box.midY - line) < 0.02,
                        confidence >= 0.45 else { return nil }
                    return Amount(text)
                }
                return matches.count == 1 ? matches[0] : nil
            }
            let titles = items.filter { abs($0.1.midX - 0.5) < 0.16 && (0.12...0.38).contains($0.1.midY) }
            let win = titles.contains { text, box, _ in
                if ["胜利", "你赢了", "获胜"].contains(text) { return true }
                // 小窗中有描边的“连”常被读成“進”，横线也可能粘在标题末端。
                // 只在表头齐全、正中央的大字标题接受变体，避开玩家头衔和连胜奖励。
                let label = text.trimmingCharacters(in: CharacterSet(charactersIn: "-—"))
                return abs(box.midX - 0.5) < 0.085 && box.height >= 0.056
                    && (label.hasSuffix("连胜") || label.hasSuffix("進胜"))
                    && (Int(label.dropLast(2)) ?? 0) > 0
            }
            let loss = titles.contains { ["失败", "你输了", "连胜中断"].contains($0.0) }
            if win != loss { value.result = win ? .win : .loss }
            guard let base, let times, let own = amount(row: 0),
                !(win && own.n < 0), !(loss && own.n > 0)
            else { return value }

            // 封顶、破产时按实付数结算。其他行只用于核对三家收支，
            // 不能把其他人的得分，或底分乘倍数的理论值补成本人的得分。
            let capped = items.contains { text, box, confidence in
                ["破产", "封顶"].contains(text) && confidence >= 0.45
                    && abs(box.midX - c.midX - 0.07) < 0.035 && (y - 0.02...y + 0.19).contains(box.midY)
            }
            var balanced = false
            if let a = amount(row: 1), let b = amount(row: 2) {
                let tolerance = min(1000, own.precision + a.precision + b.precision - 3)
                balanced = abs(own.n + a.n + b.n) <= tolerance
                    && (a.n < 0 || b.n < 0 || own.n < 0)
                    && (a.n > 0 || b.n > 0 || own.n > 0)
            }
            let gross = base * times
            let ordinary = abs(abs(own.n) - gross) < own.precision
            // 结算动画按行展开，进入下一局前可能只显示一至两行。出现“万”且
            // 胜负、本人栏和上下限吻合时保留显示精度，不能用理论分还原未知尾数。
            let opposite = [amount(row: 1), amount(row: 2)].compactMap { $0 }.contains { ($0.n > 0) != (own.n > 0) }
            let clearFirstRow = items.contains { text, box, confidence in
                abs(box.midX - c.midX) < 0.034 && abs(box.midY - y) < 0.02
                    && confidence >= 0.95 && Amount(text)?.n == own.n
            }
            let scaled = own.abbreviation != nil && ((win && (opposite || clearFirstRow)) ||
                (own.explicit && (loss || abs(own.n) * 10 >= gross * 9)))
            let limited = abs(own.n) <= gross && (balanced || capped || scaled)
            guard ordinary || limited, own.explicit || win || balanced else { return value }
            value.base = base
            value.multiplier = times
            value.change = own.n
            value.abbreviation = own.abbreviation
            value.result = own.n < 0 ? .loss : .win
            return value
        }
        guard layout == .compact else { return value }
        // 欢乐场底栏锚点。余额保留客户端原精度，“万”不换算为精确整数。
        if let x = unique({ $0 == "倍" && (0.62...0.78).contains($1.midX) && $1.midY > 0.89 }) {
            value.multiplier = number(near: CGPoint(x: x.midX + 0.065, y: x.midY), dx: 0.022, dy: 0.018)
            let balances = items.filter { text, box, confidence in
                guard (0.335...0.438).contains(box.midX), abs(box.midY - x.midY) < 0.019,
                    confidence >= 0.45, text.count <= 10 else { return false }
                let raw = text.hasSuffix("万") ? String(text.dropLast()) : text
                return !raw.isEmpty && raw.allSatisfy { $0.isNumber || $0 == "." }
                    && Double(raw) != nil && (!raw.contains(".") || text.hasSuffix("万"))
            }
            if balances.count == 1 { value.balance = balances[0].0 }
        }
        for (text, box, _) in items where abs(box.midX - 0.5) < 0.13 && (0.3...0.53).contains(box.midY) {
            if let mark = text.range(of: "底分"), let n = Int(text[mark.upperBound...]), (1...99999).contains(n) {
                value.base = n
            }
        }
        return value
    }
}
