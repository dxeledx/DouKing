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

    // 同一组选牌下点击同一张牌是一次尝试。未投递时由 Desk 回滚，确实投递后
    // 必须经过等待和重新读图才能重试。此计数只用于选牌，绝不用于重复提交出牌。
    private struct Attempt: Hashable {
        let raised: Set<Int>
        let index: Int
    }

    private var original: Row?
    private var baseline: CGFloat = 0
    private var lift: CGFloat?
    private var attempts = [Attempt: Int]()
    private var lastTap: TimeInterval?
    private var taps = 0
    private var unchangedFrames = 0
    private var lastRaised: Set<Int>?
    private(set) var progress = ""

    private static func counts(_ ranks: [String]) -> [String: Int] {
        ranks.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    // 临近倒计时且模型尚未返回时，只接纳能清楚分出两排的客户端预选。
    // 这里仅提供候选点数，正式提交仍要重新检查牌型、轮次、抬起位置和按钮。
    static func preselected(_ image: CGImage, hand: [RankHit]) -> [String] {
        guard let row = measure(image, hand), let base = row.tops.max() else { return [] }
        let raised = row.tops.indices.filter { base - row.tops[$0] >= row.unit * 0.32 }
        guard let first = raised.first, base - row.tops[first] <= row.unit * 1.35,
            row.tops.allSatisfy({
                abs($0 - base) <= row.unit * 0.15 || abs($0 - row.tops[first]) <= row.unit * 0.20
            })
        else { return [] }
        return Pack.ordered(raised.map { row.ranks[$0] })
    }

    mutating func step(
        image: CGImage, hand: [RankHit], wanted: [String], playEnabled: Bool,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> SelectionStep {
        let goal = Self.counts(wanted)
        let held = Self.counts(hand.map(\.rank))
        guard !wanted.isEmpty, !hand.isEmpty, hand.count <= 20,
            goal.allSatisfy({ held[$0.key, default: 0] >= $0.value }),
            held.allSatisfy({ $0.value <= ($0.key.hasSuffix("王") ? 1 : 4) })
        else { return .stop("目标牌与当前手牌不符") }
        guard let row = Self.measure(image, hand) else { return .wait("正在重新定位手牌顶边") }
        let eps = max(2, row.unit * 0.15)
        if let original {
            guard original.ranks == row.ranks else { return .stop("选牌期间手牌已经变化") }
            if original.size != row.size
                || !zip(row.centers, original.centers).allSatisfy({ abs($0 - $1) <= eps })
            {
                // 同一手牌因窗口缩放或移动需要重新定标。不能让旧坐标参与新画面的计算。
                self.original = nil
                lift = nil
                lastRaised = nil
                return .wait("选牌位置变化，正在重新定位")
            }
        }
        if original == nil {
            baseline = row.tops.max()!
            original = row
        } else if lastTap != nil, lift == nil, let low = row.tops.max(),
            (row.unit * 0.32...row.unit * 1.35).contains(low - baseline),
            row.tops.allSatisfy({ abs($0 - low) <= eps || abs($0 - baseline) <= eps })
        {
            // 接入时若整手已被选中，首次只能看见一条高位基线。点击后出现下排，
            // 这时可从实际落差重建原位，不能把一次落牌误报成整手无法操作。
            lift = low - baseline
            baseline = low
            lastRaised = nil
        }

        // JJ 可能预选一对牌，或点击一个王时一起抬起两个王。每次按当前图像重建
        // 整组抬牌，不假定一次点击只能改变一张。牌数与点数必须逐一符合才提交。
        var raised = Set<Int>()
        var heights = [CGFloat]()
        for i in row.tops.indices {
            let dy = baseline - row.tops[i]
            if abs(dy) <= eps { continue }
            guard (row.unit * 0.32...row.unit * 1.35).contains(dy) else {
                return .wait("正在等手牌停止移动")
            }
            heights.append(dy)
            raised.insert(i)
        }
        if let low = heights.min(), let high = heights.max() {
            // 特效偶尔覆盖王的白边，允许少数像素的偏移，但不能把第三排动画当作选牌。
            let tolerance = max(3, row.unit * 0.24)
            guard high - low <= tolerance else { return .wait("正在复核抬牌高度") }
            let median = heights.sorted()[heights.count / 2]
            if let lift, abs(median - lift) > tolerance { return .wait("正在等抬牌动画结束") }
            lift = median
        }
        if Self.counts(raised.map { row.ranks[$0] }) == goal {
            return playEnabled ? .ready : .wait("选牌已核对，等待出牌按钮可用")
        }

        if raised == lastRaised, let lastTap {
            unchangedFrames += 1
            guard unchangedFrames >= 2, now - lastTap >= 0.85 else { return .wait("等待选牌回读") }
        }
        // 同点数优先保留已抬起的牌。先取消多余牌，再按缺口逐张选择。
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
        guard let i = next else { return .wait("正在复核已选牌") }
        let attempt = Attempt(raised: raised, index: i)
        // 两次都未生效时，保留读图能力。迟到的联动选择仍可直接进入提交步骤。
        guard attempts[attempt, default: 0] < 2, taps < 2 * hand.count + 4 else {
            return .wait("未收到选牌变化，正在核对本手")
        }
        attempts[attempt, default: 0] += 1
        taps += 1
        lastTap = now
        unchangedFrames = 0
        lastRaised = raised
        // 客户端可能在第二张 Q 抬起时同时选中第三张 Q 和一张错误的带牌。
        // 进度只包含从像素确认的牌，不能用已发送的点击数当成选中数。
        if raised.contains(i) {
            progress = "正在取消多选的 " + row.ranks[i]
        } else {
            progress = "已选 \(raised.count)/\(wanted.count) · 正在选 " + row.ranks[i]
        }
        return .click(
            CGPoint(
                x: row.centers[i] / row.size.width,
                y: hand[i].box.minY + row.unit * 0.50 / row.size.height))
    }

    private static func measure(_ image: CGImage, _ hand: [RankHit]) -> Row? {
        guard !hand.isEmpty else { return nil }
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
        for (slot, box) in boxes.enumerated() {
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
            let joker = hand[slot].rank.hasSuffix("王")
            // 王炸联动时顶部火焰会遮住整条白边。只对已读清 JOK 的王，在可核实
            // 同行普通牌的前提下用牌角和字高定位，普通牌仍须量到真实纸边。
            if joker, box.height > unit * 1.1, hand[slot].score >= 0.72,
                hand.contains(where: { !$0.rank.hasSuffix("王") }),
                top == nil || CGFloat(glyph - (top ?? glyph)) < 0.18 * unit
            {
                top = glyph - Int((0.30 * unit).rounded())
            }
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
