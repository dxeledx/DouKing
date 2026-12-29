import CoreGraphics
import Foundation

enum SelectionStep {
    case click(CGPoint)
    case ready
    case wait(String)
    case stop(String)
}

/// 每次建议新建一个实例。只消费调用方确认过的新帧，单步返回左上原点的归一化坐标。
struct HandSelection {
    private struct Row {
        let size: CGSize
        let ranks: [String]
        let centers: [CGFloat]
        let tops: [CGFloat]
        let unit: CGFloat
    }

    private var original: Row?
    private var goal: [String: Int] = [:]
    private var baseline: CGFloat = 0
    private var lift: CGFloat?
    private var raised = Set<Int>()
    private var pending: Int?
    private var touched = Set<Int>()
    private var waitCount = 0
    private var failure: String?

    private mutating func reject(_ reason: String) -> SelectionStep {
        failure = reason
        return .stop(reason)
    }

    private mutating func wait(_ reason: String) -> SelectionStep {
        waitCount += 1
        if waitCount >= 8 { return reject(reason + "，已停止自动选牌") }
        return .wait(reason)
    }

    private static func counts(_ ranks: [String]) -> [String: Int] {
        ranks.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    mutating func step(image: CGImage, hand: [RankHit], wanted: [String], playEnabled: Bool) -> SelectionStep {
        if let failure { return .stop(failure) }
        let wantedCount = Self.counts(wanted)
        let held = Self.counts(hand.map(\.rank))
        guard !wanted.isEmpty, !hand.isEmpty, hand.count <= 20,
            wantedCount.allSatisfy({ held[$0.key, default: 0] >= $0.value }),
            held.allSatisfy({ $0.value <= ($0.key.hasSuffix("王") ? 1 : 4) })
        else {
            return reject("目标牌与当前手牌不符")
        }
        guard let row = Self.measure(image, hand) else { return wait("未能确认手牌顶边或点数") }
        let eps = max(2, row.unit * 0.15)
        let minLift = row.unit * 0.32
        let maxLift = row.unit * 1.35
        if let original {
            guard original.size == row.size, original.ranks == row.ranks, goal == wantedCount,
                zip(row.centers, original.centers).allSatisfy({ abs($0 - $1) <= eps })
            else {
                return reject("选牌期间手牌或窗口位置发生变化")
            }
        } else {
            // 从牌顶确定上下两行，不能按多数牌推定谁在下方，可能已选中绝大多数牌。
            baseline = row.tops.max()!
            let span = baseline - row.tops.min()!
            if span > eps {
                guard (minLift...maxLift).contains(span) else { return wait("手牌抬起高度不明确") }
                lift = span
                raised = Set(row.tops.indices.filter { baseline - row.tops[$0] > span / 2 })
            }
            self.original = row
            goal = wantedCount
        }

        // 即使发出了鼠标事件也不算选中。先核对其余牌保持不动，再核对这一张实际升降。
        for i in row.tops.indices where i != pending {
            let expected = baseline - (raised.contains(i) ? lift ?? 0 : 0)
            if abs(row.tops[i] - expected) > eps { return wait("有非目标牌移动或手牌仍在动画中") }
        }
        if let i = pending {
            let dy = baseline - row.tops[i]
            if raised.contains(i) {
                guard abs(dy) <= eps else { return wait("等待多选的牌落下") }
                raised.remove(i)
            } else {
                // 首帧全部等高（含只剩一张）时，必须亲眼看到牌面上移才能认定已选中。
                if dy < -eps { return reject("手牌意外落下，请确认是否已全选") }
                guard (minLift...maxLift).contains(dy), abs(dy - (lift ?? dy)) <= eps else {
                    return wait("等待目标牌抬起")
                }
                if lift == nil { lift = dy }
                raised.insert(i)
            }
            pending = nil
            waitCount = 0
        }

        // 同点数优先保留已抬起的牌。先取消多余牌，再按缺口逐张选牌。
        var need = goal
        var next: Int?
        for i in raised.sorted() {
            let rank = row.ranks[i]
            if need[rank, default: 0] == 0 {
                next = i
                break
            }
            need[rank, default: 0] -= 1
        }
        if next == nil {
            next = row.ranks.indices.first { !raised.contains($0) && need[row.ranks[$0], default: 0] > 0 }
        }
        guard let i = next else {
            guard Self.counts(raised.map { row.ranks[$0] }) == goal, lift != nil else {
                return reject("抬起的牌与建议牌型不一致")
            }
            return playEnabled ? .ready : wait("等待出牌按钮可用")
        }
        guard touched.insert(i).inserted else { return reject("牌面变化异常，已拒绝重复点击") }
        pending = i
        waitCount = 0
        return .click(
            CGPoint(
                x: row.centers[i] / row.size.width,
                y: (hand[i].box.minY + row.unit * 0.50 / row.size.height)))
    }

    private static func measure(_ image: CGImage, _ hand: [RankHit]) -> Row? {
        let w = image.width
        let h = image.height
        let size = CGSize(width: w, height: h)
        let bounds = CGRect(origin: .zero, size: size)
        let boxes = hand.map { $0.box.applying(CGAffineTransform(scaleX: size.width, y: size.height)) }
        // 王的框是 J/O/K 三行，不能把框中心拿来与单行数字比较。
        // 有普通点数时用它确定基准高度，避免两张王只读到第一行时把整行比例缩小。
        var heights = hand.indices.filter { !hand[$0].rank.hasSuffix("王") }.map { boxes[$0].height }.sorted()
        if heights.isEmpty { heights = boxes.map { $0.height * 0.56 }.sorted() }
        let unit = heights[heights.count / 2]
        guard unit >= 10, unit < size.height * 0.19, w <= 4096, h <= 4096,
            hand.indices.allSatisfy({ i in
                hand[i].usable && bounds.contains(boxes[i])
                    && boxes[i].minY > size.height * 0.55 && boxes[i].width >= unit * 0.2
                    && boxes[i].height >= unit * (hand[i].verifiedJoker ? 0.36 : 0.64)
                    && boxes[i].height <= unit * (hand[i].rank.hasSuffix("王") ? 2.5 : 1.4)
            })
        else { return nil }
        let centers = boxes.map(\.midX)
        guard zip(centers, centers.dropFirst()).allSatisfy({ (0.65...2.4).contains(($1 - $0) / unit) }) else {
            return nil
        }
        // 仅解码牌角附近的横带，寻找桌布或灰边过渡到白色牌面的水平边缘。
        let y0 = max(0, Int(boxes.map(\.minY).min()! - unit * 0.75))
        let y1 = min(h, Int(ceil(boxes.map(\.maxY).max()!)))
        guard let crop = image.cropping(to: CGRect(x: 0, y: y0, width: w, height: y1 - y0)),
            let ctx = CGContext(
                data: nil, width: w, height: y1 - y0, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let p = ctx.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        defer { withExtendedLifetime(ctx) {} }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: y1 - y0))
        func paper(_ x: Int, _ y: Int) -> Int {
            let pixel = p.advanced(by: ((y - y0) * w + x) * 4)
            let lo = min(pixel[0], pixel[1], pixel[2])
            let hi = max(pixel[0], pixel[1], pixel[2])
            return hi - lo < 65 ? Int(lo) : 0
        }
        var tops = [CGFloat]()
        for box in boxes {
            let start = max(0, Int(box.midX - unit * 0.27))
            let end = min(w, Int(box.midX + unit * 0.27) + 1)
            let glyph = Int(box.minY.rounded())
            let from = max(y0, glyph - Int(unit * 0.60))
            guard glyph > from + 2, glyph < y1, end - start >= 4 else { return nil }
            var top: Int?
            var previous = 256
            var strongest = 8
            for y in from..<glyph {
                var sum = 0
                for x in start..<end { sum += paper(x, y) }
                let level = sum / (end - start)
                // 叠牌处可能是白底上的浅灰边，保留最强的亮度上升沿。
                // 不把红字的抗锯齿轮廓误当作新的牌顶。
                let delta = level - previous
                if y < glyph - 1 && level >= 160 && delta > strongest {
                    top = y
                    strongest = delta
                }
                previous = level
            }
            // 拒绝空白占位或没有牌角文字的旧检测框，避免误把按钮作为手牌。
            guard let top else { return nil }
            var dark = 0
            let inkRange = glyph..<min(y1, glyph + Int(unit * 0.52))
            for y in inkRange {
                for x in start..<end where paper(x, y) < 140 { dark += 1 }
            }
            guard dark * 15 >= inkRange.count * (end - start) else { return nil }
            tops.append(CGFloat(top))
        }
        return Row(size: size, ranks: hand.map(\.rank), centers: centers, tops: tops, unit: unit)
    }
}
