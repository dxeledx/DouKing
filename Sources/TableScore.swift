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

    static func read(_ words: [Word], layout: TableLayout) -> TableScore {
        var value = TableScore()
        let items = words.map { (TableProfile.compact($0.text), $0.box, $0.score) }
        func unique(_ fits: (String, CGRect) -> Bool) -> CGRect? {
            let matches = items.filter { fits($0.0, $0.1) }
            return matches.count == 1 ? matches[0].1 : nil
        }
        func number(near anchor: CGPoint, dx: CGFloat, dy: CGFloat, signed: Bool = false) -> Int? {
            let nums = items.compactMap { text, box, confidence -> Int? in
                guard abs(box.midX - anchor.x) < dx, abs(box.midY - anchor.y) < dy,
                    confidence >= 0.45, text.utf8.count <= 12
                else { return nil }
                let str = text.replacingOccurrences(of: "−", with: "-")
                guard let n = Int(str), (-99_999_999...99_999_999).contains(n),
                    signed || (n > 0 && str.allSatisfy(\.isNumber))
                else { return nil }
                return n
            }
            return nums.count == 1 ? nums.first : nil
        }
        // 定位表头后只取本人的第一行。奖励区的头衔分、余豆、另外两行或动画中的数字不相加。
        if let b = unique({ $0 == "底分" && (0.36...0.49).contains($1.midX) }),
            let m = unique({ $0 == "倍数" && (0.50...0.62).contains($1.midX) }),
            let c = unique({ $0 == "欢乐豆" && (0.65...0.77).contains($1.midX) }),
            (0.42...0.62).contains(b.midY), abs(b.midY - m.midY) < 0.02, abs(c.midY - m.midY) < 0.02
        {
            value.hasColumns = true
            let y = c.midY + 0.074
            let base = number(near: CGPoint(x: b.midX, y: y), dx: 0.026, dy: 0.021)
            let times = number(near: CGPoint(x: m.midX, y: y), dx: 0.025, dy: 0.021)
            let delta = number(near: CGPoint(x: c.midX, y: y), dx: 0.034, dy: 0.021, signed: true)
            let titles = items.filter { abs($0.1.midX - 0.5) < 0.16 && (0.12...0.38).contains($0.1.midY) }
            let win = titles.contains { ["胜利", "你赢了", "获胜"].contains($0.0) }
            let loss = titles.contains { ["失败", "你输了", "连胜中断"].contains($0.0) }
            if win != loss { value.result = win ? .win : .loss }
            // 部分客户端把正号画成单独的图标。没有符号时必须由同一张图的胜利标题佐证。
            // 底分乘倍数只用来核对真值，绝不据此为被遮挡的结算栏填数。
            if let base, let times, let delta, base * times == abs(delta), delta != 0,
                (delta < 0 && !win) || (delta > 0 && win)
            {
                value.base = base
                value.multiplier = times
                value.change = delta
                value.result = delta < 0 ? .loss : .win
            }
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
