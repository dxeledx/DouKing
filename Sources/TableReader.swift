import CoreGraphics
import Foundation

// 所有分区坐标均相对于输入图左上角，避免用窗口的逻辑点数直接索引 Retina 图像。
private struct TablePixels {
    struct Blob {
        let rect: CGRect
        let density: CGFloat
        var ratio: CGFloat { rect.width / rect.height }
    }
    let width: Int
    let height: Int
    let paper: [UInt8]
    let digits: [UInt8]
    let amber: [UInt8]
    let ink: [UInt8]
    let shade: [UInt8]
    let fadedPaper: [UInt8]
    let header: CGFloat
    let sideClock: Seat?
    var w: CGFloat { CGFloat(width) }
    var h: CGFloat { CGFloat(height) }
    var bounds: CGRect { CGRect(x: 0, y: 0, width: w, height: h) }

    init?(_ image: CGImage) {
        let width = image.width
        let height = image.height
        guard width >= 100, height >= 90, width <= 4096, height <= 4096,
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let p = context.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        defer { withExtendedLifetime(context) {} }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var paper = [UInt8](repeating: 0, count: width * height)
        var digits = paper
        var amber = paper
        var ink = paper
        var shade = paper
        var fadedPaper = [UInt8](repeating: 0, count: width * (height / 3))
        // 牌面、余牌数字和倒计时各自构成连通域。只在两侧头像附近搜索数量。
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                let r = Int(p[i * 4])
                let g = Int(p[i * 4 + 1])
                let b = Int(p[i * 4 + 2])
                let high = max(r, g, b)
                let low = min(r, g, b)
                shade[i] = UInt8(low)
                // 缩小窗口后牌框的抗锯齿会将桌布和浅色牌面连起来。用低色差的牌纸定位，
                // 牌角的红黑笔画仍从独立 ink 掩码读取，不丢失红桃和方块。
                if low >= 173 && high - low < 25 { paper[i] = 1 }
                if i < fadedPaper.count && low >= 113 && high - low < 34 { fadedPaper[i] = 1 }
                if r > g + 40 && r > b + 30 && g < 133 {
                    ink[i] = 2
                } else if 2 * r + 5 * g + b < 1024 {
                    ink[i] = 1
                }
                if r > 184 && g > 96 && g < 235 && b < 145 && r > g + 14 && g > b + 40 {
                    amber[i] = 1
                }
                if y < height / 2 && (x < width / 4 || x > width * 3 / 4) {
                    if r > 192 && g > 152 && b < 156 && g > b + 52 {
                        digits[i] = 2
                    } else if low > 136 && high - low < 110 {
                        digits[i] = 1
                    }
                }
            }
        }
        self.width = width
        self.height = height
        self.paper = paper
        self.digits = digits
        self.amber = amber
        self.ink = ink
        self.shade = shade
        self.fadedPaper = fadedPaper
        // 共享的是整个小程序窗口。量取白色标题栏，牌桌顶部的搜索范围从内容起点计算。
        var bar = 0
        for y in 0..<(height / 5) {
            var n = 0
            for x in 1...39 where shade[y * width + x * width / 40] > 234 { n += 1 }
            if n < 30 {
                if y > 4 { break }
                continue
            }
            bar = y + 1
        }
        self.header = CGFloat(bar) / CGFloat(height)
        // 欢乐桌把计时器放在出牌区与头像之间。外侧头像常有橙色圆框，
        // 也有玩家使用紫色方形表盘，不能用整张图里的金色圆形推断轮次。
        let gameHeight = CGFloat(height - bar)
        let cy = CGFloat(bar) + gameHeight * 0.33
        let radius = min(CGFloat(width) * 0.030, gameHeight * 0.054)
        func clock(_ center: CGFloat) -> Bool {
            let cx = center * CGFloat(width)
            var warm = 0
            var violet = 0
            var strokes = 0
            var lines = 0
            // 检查同一小块里的表盘面积和中央白色数字。出牌纸、花色、警灯和
            // “不出”文字都可能盖住这块区域，单独满足颜色或亮度均不足以定座。
            for row in -16...16 {
                let y = Int(cy + radius * CGFloat(row) / 16)
                var stroke = false
                for col in -16...16 {
                    let x = Int(cx + radius * CGFloat(col) / 16)
                    let index = 4 * (y * width + x)
                    let red = Int(p[index])
                    let green = Int(p[index + 1])
                    let blue = Int(p[index + 2])
                    if red > 163 && green > 62 && red > blue + 57 && green > blue + 21 { warm += 1 }
                    if red > 125 && blue > 175 && blue > green + 29 && blue > red + 4 && red >= green - 28 {
                        violet += 1
                    }
                    if abs(col) <= 10 && abs(row) <= 7 && red > 204 && green > 198 && blue > 188 {
                        strokes += 1
                        stroke = true
                    }
                }
                if stroke { lines += 1 }
            }
            return (warm >= 425 || violet >= 345) && (20...220).contains(strokes) && lines >= 7
        }
        let left = clock(0.190)
        let right = clock(0.814)
        self.sideClock = left == right ? nil : (left ? .left : .right)
    }

    func norm(_ rect: CGRect) -> CGRect {
        rect.applying(CGAffineTransform(scaleX: 1 / w, y: 1 / h))
    }

    func components(_ mask: [UInt8], minHeight: Int, maxHeight: Int, maxY: Int) -> [Blob] {
        let upper = min(maxY, height)
        guard upper >= 3 else { return [] }
        var work = mask
        var queue = [Int]()
        var result = [Blob]()
        for x in 0..<width {
            work[x] = 0
            work[(upper - 1) * width + x] = 0
        }
        for y in 0..<upper {
            work[y * width] = 0
            work[(y + 1) * width - 1] = 0
        }
        let offsets = [-width - 1, -width, 1 - width, -1, 1, width - 1, width, width + 1]
        for start in width..<(width * (upper - 1)) where work[start] > 0 {
            let val = work[start]
            let top = start / width
            var x0 = start % width
            var x1 = x0
            var bottom = top
            var count = 0
            work[start] = 0
            queue.append(start)
            while let pos = queue.popLast() {
                let x = pos % width
                x0 = min(x0, x)
                x1 = max(x1, x)
                bottom = max(bottom, pos / width)
                count += 1
                for d in offsets where work[pos + d] == val {
                    work[pos + d] = 0
                    queue.append(pos + d)
                }
            }
            let bh = bottom + 1 - top
            let bw = x1 + 1 - x0
            guard bh >= minHeight, bh <= maxHeight, bw >= 2 else { continue }
            let rect = CGRect(x: x0, y: top, width: bw, height: bh)
            result.append(Blob(rect: rect, density: CGFloat(count) / CGFloat(bh * bw)))
        }
        return result
    }
}

enum TableReader {
    private static let key: [Seat: String] = [.left: "left", .right: "right", .me: "me"]

    static func read(
        _ image: CGImage, hand: [RankHit], buttons: Buttons, regions: [String: CGRect], custom: [Glyph],
        knownHand: [String] = []
    ) -> TableRead {
        var result = TableRead()
        guard let px = TablePixels(image) else { return result }
        // 出牌与“不出”若同帧出现，保留冲突交给 Evidence，不能把残留气泡当作新动作。
        result.passes = buttons.passes
        if (1...20).contains(hand.count) && !hand.contains(where: { $0.rank == "?" }) {
            result.remaining[.me] = hand.count
        }
        let shapes = px.components(
            px.paper, minHeight: max(8, px.height / 34), maxHeight: Int(px.h * 0.35), maxY: px.height
        )
        .filter { $0.ratio >= 0.54 }
        let paper = shapes.filter { $0.density >= 0.50 }
        // 结算瞬间，手牌区已空，中央的最后一手可能被手牌识别器读到。缩小窗口时
        // 斜排的“胜利”不一定能被 OCR 读出，用右上角斜条和独立的牌列读取相互核对。
        if !buttons.settlement, !buttons.managed, buttons.offered.isEmpty, buttons.targets.isEmpty,
            regions["me"] == nil, regions["hand"] == nil, !hand.isEmpty, hand.count == knownHand.count,
            hand.allSatisfy({ $0.usable && (0.47...0.66).contains($0.box.minY) && $0.box.maxY < 0.70 }),
            Pack.ordered(hand.map(\.rank)) == Pack.ordered(knownHand)
        {
            let middle = paper.filter {
                let box = px.norm($0.rect)
                return abs(box.midX - 0.5) < 0.045 && (0.47...0.64).contains(box.minY)
                    && (0.12...0.24).contains(box.height) && box.maxY < 0.84 && $0.ratio < 2.8
                    && hasWinnerRibbon(px, $0.rect)
            }
            if middle.count == 1 {
                let row = readRow(image, px, rect: middle[0].rect, custom: custom)
                if row.count == hand.count,
                    zip(hand, row).allSatisfy({ $0.rank == $1.rank && $0.box.intersects($1.box) })
                {
                    result.played[.me] = row
                    result.remaining[.me] = 0
                    return result
                }
            }
        }
        // 小窗中的斜角胜利标记可能盖住牌边或无法被文字识别。仅当上一手确实只剩一张、
        // 当前手牌区已空、中央牌框左上角重新读到同一点数时，才认作本家出完。
        if hand.isEmpty, knownHand.count == 1, buttons.offered.isEmpty, buttons.targets.isEmpty,
            regions["me"] == nil
        {
            let middle = shapes.filter { shape in
                let box = px.norm(shape.rect)
                return abs(box.midX - 0.5) < 0.065 && (0.47...0.70).contains(box.midY)
                    && (0.12...0.27).contains(box.height) && (0.56...0.82).contains(shape.ratio)
                    && shape.density > 0.42
            }
            if middle.count == 1 {
                let rect = middle[0].rect
                let box = CGRect(
                    x: rect.minX + 1, y: rect.minY + 1, width: rect.height * 0.276, height: rect.height * 0.37)
                let possible = RankReader.read(image, region: px.norm(box), custom: custom)
                if possible.count == 1, let rank = possible.first, rank.rank == knownHand[0],
                    rank.score >= 0.74,
                    rank.box.height * px.h > rect.height * 0.15
                {
                    result.played[.me] = possible
                }
            }
        }
        if buttons.settlement {
            // 对家出完时，胜利角标会贴在最后一手的右上角。先核对头像余量为零，
            // 再读同一张牌的点数，不能把仍留在另一侧的上一手归给赢家。
            let counts = countPair(px, buttons: buttons, regions: regions)
            for (seat, n) in counts { result.remaining[seat] = n }
            // 浅色背景会把牌纸和胜利角标连到一起。仅在对应座位余量归零时，
            // 用独立的点数带再核对一次，后续仍要与最后一次已知余量逐张匹配。
            for side in [Seat.left, .right] where counts[side] == 0 && regions[key[side]!] == nil {
                let long = sideRows(image, px, side: side, custom: custom)
                let row = long.isEmpty ? shortRow(image, px, side: side, custom: custom) : long
                if !row.isEmpty { result.played[side] = row }
            }
            for badge in buttons.words
            where badge.text == "胜利" && badge.score >= 0.5
                && (0.19...0.45).contains(badge.box.midY) && (0.035...0.16).contains(badge.box.height)
            {
                let side: Seat = badge.box.midX < 0.5 ? .left : .right
                guard counts[side] == 0, abs(badge.box.midX - 0.5) > 0.09 else { continue }
                let point = CGPoint(x: badge.box.midX, y: badge.box.midY)
                let winners = paper.filter {
                    let box = px.norm($0.rect)
                    return box.contains(point) && (0.10...0.25).contains(box.height)
                        && point.y < box.midY && (box.midX < 0.5) == (side == .left)
                }
                if winners.count == 1 {
                    let row = readRow(image, px, rect: winners[0].rect, custom: custom)
                    if plausible(row) && (result.played[side]?.count ?? 0) <= row.count {
                        result.played[side] = row
                    }
                }
            }
            // 只认最后一手牌自身的胜利角标；结算列表翻开的对手余牌不是一次出牌。
            if let badge = buttons.words.first(where: {
                $0.text == "胜利" && (0.39...0.68).contains($0.box.midX)
                    && (0.43...0.69).contains($0.box.midY)
                    && ($0.score >= 0.7
                        || (buttons.managed && hand.isEmpty && $0.score >= 0.5
                            && (0.08...0.16).contains($0.box.height)))
            }) {
                let area = CGPoint(x: badge.box.midX, y: badge.box.midY)
                if badge.score >= 0.7,
                    let card = paper.first(where: { px.norm($0.rect).contains(area) && $0.ratio < 2.8 })
                {
                    let move = readRow(image, px, rect: card.rect, custom: custom)
                    if !move.isEmpty { result.played[.me] = move }
                }
                // 托管蒙层会截断胜利牌的下半部。小窗角标只用于定位，必须另读出左侧的
                // 单张牌，后续还要由记牌器核对与本家最后一张手牌完全相同。
                if result.played[.me] == nil && buttons.managed && hand.isEmpty {
                    let roi = CGRect(
                        x: badge.box.midX - 0.117, y: badge.box.midY - 0.065, width: 0.111, height: 0.134)
                    let faces = RankReader.read(image, region: roi, custom: custom)
                    if faces.count == 1, let face = faces.first, face.score > 0.78, face.box.height > 0.036,
                        face.box.midX < badge.box.midX, PlayRules.legal([face.rank], beating: [])
                    {
                        result.played[.me] = faces
                    }
                }
            }
            return result
        }
        result.bottom = kitty(image, px, blobs: paper, region: regions["bottom"], custom: custom)
        if buttons.layout == .compact, regions["bottom"] == nil,
            let integrated = integratedKitty(image, px, blobs: paper, custom: custom)
        {
            result.bottom = integrated
        }
        if result.bottom.isEmpty {
            // 底牌被打出时会单独变暗。只在顶部带状区域内查找同组的浅色和灰色小牌。
            let height = min(px.height / 3, Int(px.h * (px.header + 0.17)))
            let faded = px.components(
                px.fadedPaper, minHeight: max(8, px.height / 34), maxHeight: height, maxY: height
            )
            .filter { $0.density >= 0.54 && $0.ratio >= 0.54 }
            result.bottom = kitty(image, px, blobs: faded, region: regions["bottom"], custom: custom)
        }
        // 中央三张大牌翻开时仍处于叫分过渡，不能把最左和最右的两张分给左右家。
        if !buttons.bids.isEmpty && result.bottom.isEmpty && hand.count == 17 && buttons.offered.isEmpty {
            result.played = [:]
        } else {
            let rows = table(
                image, px, blobs: shapes, regions: regions, hand: hand, buttons: buttons, custom: custom)
            result.played.merge(rows) { exact, _ in exact }
        }
        result.turn = turn(px, buttons: buttons)
        let bidding = buttons.offered.contains {
            if case .bid = $0 { return true }
            return false
        }
        for (side, n) in countPair(px, buttons: buttons, played: result.played, regions: regions) {
            // 初始 17 张的叫分画面中不存在“对手只剩 7 张”。细窄的 1 被压缩后经常
            // 消失，此时把该读数留空，不能用它阻塞已确认的起手叫分按钮。
            if !bidding || hand.count != 17 || n == 17 { result.remaining[side] = n }
        }
        result.landlord = identifyLandlord(result, words: buttons.words)
        if buttons.layout == .compact, !hand.isEmpty {
            // 斜角“地主”会随手牌减少而向中心移动，不能一直要求它在最右一列。
            let owner = buttons.words.contains { w in
                w.text == "地主" && w.score >= 0.3 && (0.58...0.79).contains(w.box.midY)
                    && (0.46...1).contains(w.box.midX) && w.box.height > 0.045
            }
            if owner && result.remaining[.left] != 20 && result.remaining[.right] != 20 {
                result.landlord = .me
            }
        }
        return result
    }

    // 一些牌桌把三张底牌嵌在记牌器右端，整条白底是同一个连通域。
    // 只读末端三个独立牌格的上半部，不将记牌器的 Q、J、10 等列标题认成底牌。
    private static func integratedKitty(
        _ image: CGImage, _ px: TablePixels, blobs: [TablePixels.Blob], custom: [Glyph]
    ) -> [RankHit]? {
        for blob in blobs {
            let r = blob.rect
            let box = px.norm(r)
            guard box.minY >= px.header - 0.006, box.maxY < px.header + 0.16,
                (0.26...0.70).contains(box.width), (0.048...0.13).contains(box.height),
                (6.8...9.5).contains(blob.ratio), blob.density > 0.62
            else { continue }
            var hits = [RankHit]()
            for i in 0..<3 {
                // 极小窗口中记牌条会与左侧图标连成一块，整条宽度会把第一格推偏。
                // 此时仍以右边缘为锚，用牌桌净高度估计独立小牌的宽度。
                let unit = r.width > px.w * 0.475 ? px.h * (1 - px.header) * 0.038 : r.width / 21.4
                let cx = r.maxX - (3.25 - CGFloat(i) * 1.06) * unit
                let cell = CGRect(
                    x: cx - unit * 0.483, y: r.minY + r.height * 0.108, width: unit * 0.966,
                    height: r.height * 0.49
                ).integral.intersection(px.bounds)
                guard !cell.isEmpty else { break }
                let row = RankReader.read(image, region: px.norm(cell), custom: custom)
                var narrow: RankHit?
                if row.count == 1, let rank = row.first, rank.score >= 0.72,
                    rank.box.height * px.h > 0.28 * r.height
                {
                    // 小窗会把 Q 的尾部抹掉，也会把 10 的两笔分开，只留下像 8 的右半边。
                    // 重读完整牌角，只有多档阈值支持且整体字形更清晰时才推翻原读数。
                    if rank.sample.aspect < 0.72 && (rank.rank == "10" || rank.score < 0.86) {
                        narrow = rank
                    } else {
                        hits.append(rank)
                        continue
                    }
                }
                // 已打出的底牌会被淡化为灰字。分隔线比灰字还深，必须先裁去边框，
                // 再在原点数的位置检查完整字形，不能把整张白卡送去做相似度比较。
                let core = CGRect(
                    x: cx - unit * 0.36, y: r.minY + r.height * 0.18, width: unit * 0.72,
                    height: r.height * 0.39
                ).integral.intersection(px.bounds)
                guard !core.isEmpty else { break }
                var best: RankHit?
                var queenVotes = 0
                var tenVotes = 0
                var loopVotes = [String: Int]()
                // 小字的暗笔画会先于淡灰色花色显现，单独检查中低亮度有助于保住 10 的细竖笔。
                for threshold: UInt8 in [108, 122, 134, 145, 157, 165, 175, 193, 210, 217, 221, 224, 228] {
                    var rect = CGRect.null
                    for y in Int(core.minY)..<Int(core.maxY) {
                        for x in Int(core.minX)..<Int(core.maxX) where px.shade[y * px.width + x] < threshold {
                            rect = rect.union(CGRect(x: x, y: y, width: 1, height: 1))
                        }
                    }
                    guard !rect.isNull, (0.30...0.49).contains(rect.height / r.height),
                        (0.38...1.18).contains(rect.width / rect.height), abs(rect.midX - cx) < unit * 0.21
                    else { continue }
                    let sample = Glyph(rect) { px.shade[$1 * px.width + $0] < threshold }
                    let (name, score) = sample.match(learned: custom)
                    let (printed, quality) = sample.match()
                    let result = score > 0.93 ? (name, score) : (printed, quality)
                    if printed == "Q" && quality >= 0.80 { queenVotes += 1 }
                    // 压缩后 6 和 9 的开口可能粘连成 8。仅在多次重读都能看清开口时改判。
                    if (printed == "6" || printed == "9") && quality >= 0.80 {
                        loopVotes[printed, default: 0] += 1
                    }
                    if printed == "10", quality >= 0.77, let narrow,
                        rect.width > 1.22 * narrow.box.width * px.w,
                        rect.width > 0.69 * rect.height
                    {
                        tenVotes += 1
                    }
                    if result.1 > max(best?.score ?? 0, 0.75), Pack.ranks.contains(result.0) {
                        best = RankHit(
                            rank: result.0, box: px.norm(rect), red: false, sample: sample, score: result.1)
                    }
                }
                if let narrow {
                    guard let best, best.score > narrow.score,
                        (narrow.rank == "10" && best.rank == "Q" && queenVotes >= 2)
                            || (best.rank == "10" && tenVotes >= 2)
                            || (narrow.rank == "8" && loopVotes[best.rank, default: 0] >= 4
                                && best.score >= 0.86 && best.score - narrow.score > 0.04)
                    else {
                        hits.append(narrow)
                        continue
                    }
                    hits.append(
                        RankHit(
                            rank: best.rank, box: best.box, red: narrow.red, sample: best.sample,
                            score: best.score))
                } else if let best {
                    hits.append(best)
                }
            }
            if hits.count == 3 && Pack.valid(hits.map(\.rank)) { return hits }
        }
        return nil
    }

    // 胜利角标从牌顶斜向右边缘。沿对角线的两端都必须有橙色，条带外应仍是牌纸。
    private static func hasWinnerRibbon(_ px: TablePixels, _ rect: CGRect) -> Bool {
        let edge = Int(rect.height * 0.59)
        guard edge > 6, edge <= Int(rect.width) else { return false }
        var upper = 0
        var lower = 0
        var outside = 0
        for dy in 0..<edge {
            let start = (Int(rect.minY) + dy) * px.width + Int(rect.maxX) - 1
            for dx in 0..<edge where px.amber[start - dx] != 0 {
                if dx + dy >= edge { outside += 1 } else if dx > dy { upper += 1 } else { lower += 1 }
            }
        }
        let area = edge * edge
        return upper * 14 > area && lower * 14 > area && outside * 16 < area
    }

    // 欢乐牌桌的长顺和连对可能折在头像内侧。第一行末尾露出的牌角正下方
    // 还可以有第二个点数，即便二者相同也不能按横坐标合并。行列数只用于
    // 验证形状，所有点数均须在原图逐个读到，不能用余量差补出缺少的对子。
    private static func wrapped(_ image: CGImage, _ px: TablePixels, blob: TablePixels.Blob,
                                side: Seat, custom: [Glyph]) -> [RankHit] {
        let rect = blob.rect
        let width = rect.width / px.w
        let height = rect.height / px.w
        guard (0.261...0.356).contains(width), (0.116...0.185).contains(height),
            blob.density > 0.42, side != .me
        else { return [] }
        let num = Int(((height - 0.088) / 0.041).rounded()) + 1
        guard (2...3).contains(num) else { return [] }
        let step = (rect.height - px.w * 0.088) / CGFloat(num - 1)
        guard (0.037...0.046).contains(step / px.w) else { return [] }
        func line(_ level: Int) -> [RankHit] {
            // 第二排的点数与第一排未被盖住的小花色挨得很近。从点数顶端
            // 上方少许开始扫描，让花色轮廓在裁剪边缘被排除。
            let y = rect.minY + CGFloat(level) * step + (level == 0 ? -1 : 0.095 * step)
            let band = CGRect(x: rect.minX - 1, y: y,
                              width: rect.width + 2, height: step * (level == 0 ? 0.98 : 0.84))
            return RankReader.read(image, region: px.norm(band), custom: custom)
        }
        let top = line(0)
        guard (8...10).contains(top.count), let first = top.first, let last = top.last else { return [] }
        let dx = (last.box.midX - first.box.midX) / CGFloat(top.count - 1)
        let anchor = top.map(\.box.minY).sorted()[top.count/2]
        let size = top.map(\.box.height).sorted()[top.count/2]
        guard (0.026...0.034).contains(dx), (0.60...0.79).contains(size * px.h / step),
            (0.15...0.76).contains((first.box.midX * px.w - rect.minX) / (dx * px.w)),
            (1.35...2.2).contains((rect.maxX - last.box.midX * px.w) / (dx * px.w))
        else { return [] }
        var hits = [RankHit]()
        func aligned(_ part: RankHit, column: Int, level: Int) -> Bool {
            part.usable && part.score >= 0.71 && !part.rank.hasSuffix("王")
                && abs(part.box.midX - first.box.midX - CGFloat(column) * dx) < dx * 0.21
                && abs(part.box.minY - anchor - CGFloat(level) * step / px.h) < size * 0.22
                && (0.79...1.21).contains(part.box.height / size)
        }
        for level in 0..<num {
            var parts = level == 0 ? top : line(level)
            let start = side == .right ? top.count - parts.count : 0
            if level > 0 && (parts.isEmpty || !parts.enumerated().allSatisfy({
                aligned($1, column: start + $0, level: level)
            })) {
                // 连排的花色有时会比最后一张独立数字更像“一行”。从靠头像的一侧
                // 逐格重读，只取连续出现且字高、间距和第一行相符的牌角。
                parts.removeAll()
                for j in top.indices {
                    let col = side == .right ? top.count - j - 1 : j
                    let x = first.box.midX + CGFloat(col) * dx
                    let y = anchor + CGFloat(level) * step / px.h
                    let cell = CGRect(x: x - dx * 0.49, y: y - size * 0.10, width: dx * 0.99, height: size * 1.22)
                    let row = RankReader.read(image, region: cell, custom: custom)
                    guard row.count == 1, let hit = row.first, aligned(hit, column: col, level: level)
                    else { break }
                    parts.append(hit)
                }
                if side == .right { parts.reverse() }
            }
            let firstColumn = side == .right ? top.count - parts.count : 0
            guard !parts.isEmpty, parts.count <= top.count, level == num - 1 || parts.count == top.count,
                parts.enumerated().allSatisfy({ aligned($1, column: firstColumn + $0, level: level) })
            else { return [] }
            hits += parts
        }
        let ranks = hits.map(\.rank)
        guard hits.count <= 20, Pack.valid(ranks), plausible(hits), ranks == Pack.ordered(ranks) else { return [] }
        return hits
    }

    private static func table(
        _ image: CGImage, _ px: TablePixels, blobs: [TablePixels.Blob],
        regions: [String: CGRect], hand: [RankHit], buttons: Buttons, custom: [Glyph]
    ) -> [Seat: [RankHit]] {
        var result = [Seat: [RankHit]]()
        let buttonBoxes = Array(buttons.targets.values)
        let topOfHand = hand.map(\.box.minY).min() ?? 0.73
        var ambiguous = Set<Seat>()
        for blob in blobs {
            let rect = blob.rect
            let area = px.norm(rect)
            // 不接受顶部摊牌、头像边缘、底部操作区或与手牌重叠的候选。
            guard area.minY > 0.09, area.height > 0.05, area.maxY < topOfHand + 0.018,
                area.midX > 0.105, area.midX < 0.895, blob.density > 0.28
            else { continue }
            let stacked = buttons.layout == .compact && area.width >= 0.261 &&
                (0.18...0.39).contains(area.minY) && abs(area.midX - 0.5) > 0.142
                && (0.116...0.185).contains(rect.height / px.w)
            let seat: Seat
            if stacked {
                seat = area.midX < 0.5 ? .left : .right
            } else if area.midY > 0.41 && abs(area.midX - 0.5) < 0.15 {
                seat = .me
            } else if area.midY < 0.5 && area.midX < 0.46 {
                seat = .left
            } else if area.midY < 0.5 && area.midX > 0.54 {
                seat = .right
            } else {
                continue
            }
            guard let id = key[seat], regions[id] == nil,
                !regions.values.contains(where: { $0.contains(CGPoint(x: area.midX, y: area.midY)) })
            else { continue }
            if stacked {
                let folded = wrapped(image, px, blob: blob, side: seat, custom: custom)
                // 折行牌列外接矩形的下方留白有时会覆盖本家的“要不起”。
                // 逐个核对实读字框，按钮覆盖任一牌角仍拒绝这手。
                if !folded.isEmpty, !folded.contains(where: { hit in
                    regions.values.contains { $0.intersects(hit.box) }
                        || buttonBoxes.contains { $0.intersects(hit.box) }
                }) {
                    if result[seat] != nil { ambiguous.insert(seat) }
                    result[seat] = folded
                    continue
                }
            }
            guard !buttonBoxes.contains(where: { $0.intersects(area) }) else { continue }
            var hits = [RankHit]()
            // 欢乐场的王炸右上角有斜标，小王插图又占去大片纸面。压缩后白纸占比
            // 会低于普通牌，分别读两列不同颜色的 JOK，不能将其中一列当成单王。
            if buttons.layout == .compact, seat != .me, (0.22...0.40).contains(area.minY),
                (0.077...0.101).contains(rect.height / px.w), (1.02...1.17).contains(blob.ratio),
                blob.density > 0.52 {
                hits = compactRocket(px, rect: rect)
            }
            if hits.isEmpty, area.height > 0.085, blob.density > 0.64 {
                hits = readRow(image, px, rect: rect, custom: custom)
            }
            // 顺子、连对和炸弹的动效会切断白色牌纸。完整牌框识别失败时独立核对顶部牌角。
            if hits.isEmpty, seat != .me, area.minY > 0.14, area.midY < 0.48 {
                // 烟花、花朵和扫光可能把白色牌纸连到背景。单王的识别只依赖一条竖排字形。
                if (0.095...0.235).contains(area.height), (0.52...1.08).contains(blob.ratio),
                    let hit = exposedJoker(px, rect: rect)
                {
                    hits = [hit]
                } else {
                    hits = exposedRow(image, px, rect: rect, custom: custom)
                }
            }
            guard !hits.isEmpty else { continue }
            if result[seat] != nil { ambiguous.insert(seat) }
            result[seat] = hits
        }
        for seat in ambiguous { result[seat] = nil }

        // 浅色天空、护栏会把一张小牌与整块背景连起来，导致纸面密度和外接框失真。
        // 此时独立搜索头像内侧的牌角，再用同色花色和下方纸面验证。不能仅凭余量补点数。
        if buttons.bids.isEmpty && buttons.doubles.isEmpty && !buttons.settlement {
            for side in [Seat.left, .right]
            where !buttons.passes.contains(side) && regions[key[side]!] == nil {
                // 第一行本身也可能恰好是合法的六张顺子，不能在这里短路。先检查换行，
                // 再用原来的单行识别补上只有一两张的小牌或不同布局的牌桌。
                var hits = [RankHit]()
                if result[side] == nil || result[side]?.count == 6 {
                    hits = sideRows(image, px, side: side, custom: custom)
                }
                if hits.isEmpty, result[side] == nil, !ambiguous.contains(side) {
                    hits = shortRow(image, px, side: side, custom: custom)
                    if hits.isEmpty { hits = sideJokers(px, side: side) }
                }
                if !hits.isEmpty,
                    (result[side]?.count ?? 0) < hits.count,
                    !hits.contains(where: { hit in
                        regions.values.contains(where: { $0.intersects(hit.box) })
                            || buttonBoxes.contains(where: { $0.intersects(hit.box) })
                            || hit.box.maxY >= topOfHand
                    })
                {
                    result[side] = hits
                }
            }
        }

        // 手框覆盖自动区域的判定，但仍需要逐字可信和合法牌型，不能拿估计值补牌。
        for (seat, id) in key {
            guard let area = regions[id] else { continue }
            let enclosed = blobs.filter { blob in
                let box = px.norm(blob.rect)
                return blob.density > 0.64 && box.height > 0.065
                    && area.contains(CGPoint(x: box.midX, y: box.midY))
            }
            guard enclosed.count <= 1 else { continue }
            let cards =
                enclosed.count == 1
                ? readRow(image, px, rect: enclosed[0].rect, custom: custom)
                : RankReader.read(image, region: area, custom: custom)
            if plausible(cards), !buttonBoxes.contains(where: { $0.intersects(area) }) { result[seat] = cards }
        }
        // 手框有重叠时，同一处点数不能拆给两家；选到自己的手牌也不能记为桌面出牌。
        if !regions.isEmpty {
            for (seat, cards) in result {
                let others = result.filter { $0.key != seat }.flatMap(\.value) + hand
                if cards.contains(where: { hit in others.contains { $0.box.intersects(hit.box) } }) {
                    ambiguous.insert(seat)
                }
            }
            for seat in ambiguous { result[seat] = nil }
        }
        return result
    }

    private static func plausible(_ row: [RankHit]) -> Bool {
        !row.isEmpty && row.allSatisfy { $0.score >= 0.686 } && PlayRules.legal(row.map(\.rank), beating: [])
    }

    // 单王的黑白花纹会与背景连通，整张白牌的外接框不再可靠。以去掉标题栏
    // 的内容高度确定牌角大小，分别验证 J、O、K 三个字母和颜色，不靠牌量猜王。
    private static func sideJokers(_ px: TablePixels, side: Seat) -> [RankHit] {
        let h = px.h * (1 - px.header) * 0.187
        let x = px.w * (side == .left ? 0.23 : 0.695)
        let y = px.h * px.header + px.h * (1 - px.header) * 0.212
        func column(_ start: CGFloat) -> RankHit? {
            for dx in [0.0, 0.035, 0.06] {
                let rect = CGRect(x: start + dx * h, y: y, width: 0.20 * h, height: 0.69 * h)
                if let hit = joker(px, box: rect, strict: true), hit.score >= 0.78,
                    (0.31...0.52).contains(hit.box.height * px.h / h)
                {
                    return hit
                }
            }
            return nil
        }
        guard let one = column(x) else { return [] }
        if let other = column(x + (side == .left ? 0.29 : -0.29) * h) {
            guard other.rank != one.rank else { return [] }
            return [one, other].sorted { $0.box.minX < $1.box.minX }
        }
        return [one]
    }

    // JJ 横屏牌桌在头像内侧每六张换行。按内容区定位第一条点数带，避免天空、护栏
    // 粘到白色牌框，也避免把第一行 J 和下面的 5、花色拼成竖排的“小王”。
    private static func sideRows(_ image: CGImage, _ px: TablePixels, side: Seat, custom: [Glyph])
        -> [RankHit]
    {
        let content = 1 - px.header
        let band = CGRect(
            x: side == .left ? 0.195 : 0.53, y: px.header + content * 0.213,
            width: 0.27, height: content * 0.064)
        let top = RankReader.read(image, region: band, custom: custom)
        guard (4...6).contains(top.count), let first = top.first, let last = top.last else { return [] }
        let unit = top.map(\.box.height).sorted()[top.count / 2]
        let pitch = (last.box.midX - first.box.midX) / CGFloat(top.count - 1)
        let step = pitch * px.w / px.h
        let y = top.map(\.box.minY).sorted()[top.count / 2]
        guard (0.033...0.057).contains(unit / content), (0.90...1.65).contains(step / unit),
            (0.022...0.040).contains(pitch)
        else { return [] }
        func aligned(_ hit: RankHit, _ column: Int, _ level: Int) -> Bool {
            hit.score >= 0.73 && !hit.rank.hasSuffix("王")
                && abs(hit.box.midX - first.box.midX - CGFloat(column) * pitch) < pitch * 0.20
                && abs(hit.box.minY - y - CGFloat(level) * step * 1.19) < unit * 0.20
                && (0.76...1.26).contains(hit.box.height / unit)
        }
        guard top.enumerated().allSatisfy({ aligned($1, $0, 0) }) else { return [] }
        var hits = top
        // 下一行压住上一行的花色。逐格按首行的真实间距和字高验证，只接收从首列
        // 连续出现的点数。未换行的列下面是小花色，不能因余量减少就把它读成一张牌。
        if top.count == 6 {
            for level in 1...3 {
                var extra = [RankHit]()
                for column in 0..<6 {
                    let cell = CGRect(
                        x: first.box.midX + (CGFloat(column) - 0.49) * pitch,
                        y: y + (CGFloat(level) * 1.19 - 0.15) * step,
                        width: 0.99 * pitch, height: 1.12 * step)
                    let parts = RankReader.read(image, region: cell, custom: custom)
                    guard parts.count == 1, let hit = parts.first, aligned(hit, column, level) else { break }
                    extra.append(hit)
                }
                hits += extra
                if extra.count < 6 { break }
            }
        }
        // 三带一的附件可比三张主体更大（例如 3337），按牌型和实际字距校验。
        // 保留视觉顺序与原始框，进入记牌器后再统一按点数排序。
        guard plausible(hits), Pack.valid(hits.map(\.rank)) else { return [] }
        return hits
    }

    private static func shortRow(_ image: CGImage, _ px: TablePixels, side: Seat, custom: [Glyph]) -> [RankHit]
    {
        let top = 0.155 + 0.82 * px.header
        let area = CGRect(x: side == .left ? 0.185 : 0.55, y: top, width: 0.265, height: 0.233)
        let row = RankReader.read(image, region: area, custom: custom)
        guard (1...3).contains(row.count), plausible(row), let first = row.first,
            row.map(\.rank) == Pack.ordered(row.map(\.rank))
        else { return [] }
        for (i, hit) in row.enumerated() {
            let rect = hit.box.applying(CGAffineTransform(scaleX: px.w, y: px.h))
            let h = rect.height
            guard hit.score >= 0.74, !hit.rank.hasSuffix("王"), (0.024...0.068).contains(hit.box.height),
                (0.19...0.415).contains(hit.box.midY),
                abs(hit.box.minY - first.box.minY) < first.box.height * 0.23,
                (0.72...1.35).contains(hit.box.height / first.box.height)
            else { return [] }
            if i > 0 && !(0.76...1.85).contains((hit.box.midX - row[i - 1].box.midX) * px.w / h) { return [] }
            let ink: UInt8 = hit.red ? 2 : 1
            var suit = 0
            var paper = 0
            var area = 0
            let x0 = max(0, Int(rect.midX - h * 0.34))
            let x1 = min(px.width, Int(rect.midX + h * 0.34))
            let y0 = max(0, Int(rect.maxY))
            let y1 = min(px.height, Int(rect.maxY + h * 1.40))
            guard x1 > x0, y1 > y0 else { return [] }
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let k = y * px.width + x
                    if CGFloat(y) < rect.maxY + h * 0.94 && px.ink[k] == ink { suit += 1 }
                    if px.paper[k] > 0 { paper += 1 }
                    area += 1
                }
            }
            guard suit * 24 > area, paper * 100 > area * 41 else { return [] }
        }
        return row
    }

    // 特效遮挡后剩下的白块高度不代表牌高。改用点数字高衡量字距、首尾留白和基线。
    // 必须逐张读出合法的长牌列，不能因看见特效文字或余量下降就直接填入一组牌。
    private static func exposedRow(_ image: CGImage, _ px: TablePixels, rect: CGRect, custom: [Glyph])
        -> [RankHit]
    {
        guard rect.width >= 0.095 * px.w, rect.width > 1.24 * rect.height else { return [] }
        let band = rect.insetBy(dx: -2, dy: -2).intersection(px.bounds)
        let row = RankReader.read(image, region: px.norm(band), custom: custom)
        guard (4...20).contains(row.count), let first = row.first, let last = row.last,
            row.allSatisfy({ $0.score >= 0.73 && !$0.rank.hasSuffix("王") }),
            plausible(row), row.map(\.rank) == Pack.ordered(row.map(\.rank))
        else { return [] }
        let unit = row.map { $0.box.height * px.h }.sorted()[row.count / 2]
        let pitch = (last.box.midX - first.box.midX) * px.w / CGFloat(row.count - 1)
        guard (0.023...0.075).contains(unit / px.h), (0.8...1.75).contains(pitch / unit),
            (0.13...0.92).contains((first.box.midX * px.w - rect.minX) / unit),
            (1.42...3.10).contains((rect.maxX - last.box.midX * px.w) / unit),
            (0...0.69).contains((first.box.minY * px.h - rect.minY) / unit)
        else { return [] }
        for (i, hit) in row.enumerated() {
            let distance = (hit.box.midX - first.box.midX) * px.w
            guard abs(distance - CGFloat(i) * pitch) < 0.23 * pitch,
                abs(hit.box.midY - first.box.midY) * px.h < 0.22 * unit,
                (0.72...1.28).contains(hit.box.height * px.h / unit)
            else { return [] }
        }
        return row
    }

    private static func readRow(_ image: CGImage, _ px: TablePixels, rect: CGRect, custom: [Glyph]) -> [RankHit]
    {
        let h = rect.height
        let w = rect.width
        let crop = rect.insetBy(dx: -2, dy: -2).intersection(px.bounds)
        // 仅有王的单张和火箭没有普通牌作锚点，先检测独立的纵排 JOK。
        if w / h <= 1.21 {
            let first = CGRect(x: rect.minX, y: rect.minY, width: h * 0.30, height: h * 0.74)
            if let j = joker(px, box: first) {
                if w / h < 0.82 { return [j] }
                let second = first.offsetBy(dx: 0.29 * h, dy: 0)
                if let k = joker(px, box: second), j.rank != k.rank { return [j, k] }
                return []
            }
        }
        let row = RankReader.read(image, region: px.norm(crop), custom: custom)
        let boundaries = seams(px, rect: rect)
        if boundaries.count >= 2 && boundaries.count != row.count {
            // 顺子或长连对中字形高低不一，整行提取有时会跳过 Q 的相邻牌。
            // 仅在能独立数清分隔线时逐格重读，任何格未读到均拒绝提交这手牌。
            let gap = boundaries[1] - boundaries[0]
            var separate = [RankHit]()
            for x in boundaries {
                let cell = CGRect(x: x, y: rect.minY, width: gap, height: h * 0.73)
                if let special = joker(px, box: cell) {
                    separate.append(special)
                } else {
                    let upper = px.norm(CGRect(x: x, y: rect.minY, width: gap, height: h * 0.37))
                    let parts = RankReader.read(image, region: upper, custom: custom)
                    guard parts.count == 1, parts[0].box.height * px.h > h * 0.125 else { return [] }
                    separate.append(parts[0])
                }
            }
            return plausible(separate) ? separate : []
        }
        guard plausible(row), let first = row.first, let last = row.last else { return [] }
        // 以露出的左上角和末张整牌的右侧留白核对行宽，抑制漏读后一对变成单张的错误。
        let lead = (first.box.midX * px.w - rect.minX) / h
        let tail = (rect.maxX - last.box.midX * px.w) / h
        guard (0.025...0.295).contains(lead), (0.33...0.88).contains(tail) else { return [] }
        for hit in row {
            let top = (hit.box.minY * px.h - rect.minY) / h
            let scale = hit.box.height * px.h / h
            guard top < 0.22 && (hit.rank.hasSuffix("王") || (0.128...0.42).contains(scale)) else { return [] }
        }
        let gaps = zip(row, row.dropFirst()).map { ($1.box.midX - $0.box.midX) * px.w / h }
        guard gaps.allSatisfy({ (0.13...0.51).contains($0) }) else { return [] }
        return row
    }

    private static func seams(_ px: TablePixels, rect: CGRect) -> [CGFloat] {
        let height = rect.height
        guard rect.width >= height * 0.82 else { return [] }
        let start = Int(rect.minX + height * 0.16)
        let end = Int(rect.maxX - height * 0.49)
        let step = max(2, Int(height * 0.038))
        let y0 = Int(rect.minY + height * 0.54)
        let y1 = Int(rect.minY + height * 0.87)
        var edges = [rect.minX]
        for x in start..<end {
            var count = 0
            for y in y0..<y1 {
                let i = y * px.width + x
                let level = Int(px.shade[i])
                if level > 120 && level + 13 < min(px.shade[i - step], px.shade[i + step]) { count += 1 }
            }
            if count * 4 >= (y1 - y0) * 3 && CGFloat(x) - edges.last! > height * 0.12 {
                edges.append(CGFloat(x))
            }
        }
        guard (2...20).contains(edges.count),
            (0.51...0.85).contains((rect.maxX - edges.last!) / height)
        else { return [] }
        let pitch = (edges.last! - rect.minX) / CGFloat(edges.count - 1)
        guard (0.18...0.46).contains(pitch / height) else { return [] }
        return zip(edges, edges.dropFirst()).allSatisfy({ abs($1 - $0 - pitch) <= 0.16 * pitch }) ? edges : []
    }

    private static func compactRocket(_ px: TablePixels, rect: CGRect) -> [RankHit] {
        let h = rect.height
        func column(_ start: CGFloat) -> RankHit? {
            for offset in [0.03, 0.0, 0.055] as [CGFloat] {
                let box = CGRect(x: rect.minX + (start + offset) * h, y: rect.minY + h * 0.025,
                                 width: h * 0.224, height: h * 0.69)
                if let hit = joker(px, box: box, strict: true), hit.score >= 0.74,
                    (0.39...0.54).contains(hit.box.height * px.h / h) { return hit }
            }
            return nil
        }
        guard let red = column(0), red.rank == "大王",
            let black = column(0.335), black.rank == "小王",
            abs(black.box.midY - red.box.midY) * px.h < h * 0.045,
            (0.29...0.39).contains((black.box.midX - red.box.midX) * px.w / h)
        else { return [] }
        return [red, black]
    }

    // 动效粘在牌边时，先在左上角小范围尝试几条窄带，再核对完整的竖排字形。
    // 王炸的第二张会在右边露出另一个 JOK，不能把这种情况降格为单王。
    private static func exposedJoker(_ px: TablePixels, rect: CGRect) -> RankHit? {
        let h = rect.height
        func letterColumn(_ offset: CGFloat) -> RankHit? {
            let box = CGRect(x: rect.minX + offset * h, y: rect.minY, width: 0.20 * h, height: 0.69 * h)
            guard let hit = joker(px, box: box, strict: true), hit.score >= 0.74 else { return nil }
            return hit
        }
        for shift in [0.0, 0.055, 0.11, 0.165] {
            if let hit = letterColumn(shift) {
                guard letterColumn(shift + 0.29) == nil else { return nil }
                return hit
            }
        }
        return nil
    }

    // 判定同色的纵排 J、O、K。单独的 J 和花色不应触发王。
    private static func joker(_ px: TablePixels, box: CGRect, strict: Bool = false) -> RankHit? {
        let crop = box.integral.intersection(px.bounds)
        guard !crop.isEmpty else { return nil }
        var rows = [CGRect]()
        var current = CGRect.null
        var reds = 0
        var ink = 0
        for y in Int(crop.minY)..<Int(crop.maxY) {
            var line = CGRect.null
            for x in Int(crop.minX)..<Int(crop.maxX) {
                let c = px.ink[y * px.width + x]
                guard c > 0 else { continue }
                ink += 1
                if c == 2 { reds += 1 }
                line = line.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
            if line.isNull {
                if !current.isNull {
                    rows.append(current)
                    current = .null
                }
            } else {
                current = current.union(line)
            }
        }
        if !current.isNull { rows.append(current) }
        // 圆角和高光常在 J 上方留下约 3% 牌高的孤立小斑点。按实际字高下限过滤，
        // 颜色也只统计三行字本身，避免下方花朵的红色影响黑色小王。
        rows = rows.filter { $0.height >= max(4, crop.height * 0.081) }
        if rows.count >= 3 {
            for index in 0...min(1, rows.count - 3) {
                let letters = Array(rows[index...index + 2])
                let unit = letters.map(\.height).sorted()[1]
                guard (0.104...0.26).contains(unit / crop.height),
                    letters.allSatisfy({
                        (0.63...1.42).contains($0.height / unit) && (0.39...1.55).contains($0.width / unit)
                            && abs($0.midX - letters[1].midX) < unit * 0.38
                    }),
                    letters[0].minY - crop.minY < 0.235 * crop.height,
                    zip(letters, letters.dropFirst()).allSatisfy({
                        (0.78...1.58).contains(($1.midY - $0.midY) / unit)
                    })
                else { continue }
                let marks = letters.map { r in Glyph(r) { px.ink[$1 * px.width + $0] != 0 }.match() }
                guard marks[0].0 == "J", marks[0].1 > 0.69, marks[1].0 == "0", marks[1].1 > 0.70,
                    marks[2].0 == "K", marks[2].1 > 0.63
                else { continue }
                var colors = Set<Bool>()
                for r in letters {
                    var red = 0
                    var total = 0
                    for y in Int(r.minY)..<Int(r.maxY) {
                        for x in Int(r.minX)..<Int(r.maxX) {
                            let value = px.ink[y * px.width + x]
                            if value > 0 { total += 1 }
                            if value == 2 { red += 1 }
                        }
                    }
                    guard total > 0, red * 4 < total || red * 4 > 3 * total else { return nil }
                    colors.insert(red * 2 > total)
                }
                guard colors.count == 1, let red = colors.first else { return nil }
                let area = letters[0].union(letters[1]).union(letters[2])
                return RankHit(
                    rank: red ? "大王" : "小王", box: px.norm(area), red: red,
                    sample: Glyph(area) { px.ink[$1 * px.width + $0] != 0 },
                    score: marks.map(\.1).reduce(0, +) / 3)
            }
        }
        if strict { return nil }
        guard rows.count >= 3, ink > 0, reds * 4 < ink || reds * 4 > ink * 3,
            rows[0].height < crop.height * 0.36
        else { return nil }
        let names = rows.prefix(3).map { rect in
            Glyph(rect) { px.ink[$1 * px.width + $0] != 0 }.match()
        }
        guard names[1].0 == "0" && (names[0].0 == "J" || names[2].0 == "K") else { return nil }
        let area = rows[0].union(rows[1]).union(rows[2])
        let red = reds * 2 > ink
        return RankHit(
            rank: red ? "大王" : "小王", box: px.norm(area), red: red,
            sample: Glyph(area) { px.ink[$1 * px.width + $0] != 0 }, score: names[1].1)
    }

    private static func kitty(
        _ image: CGImage, _ px: TablePixels, blobs: [TablePixels.Blob],
        region: CGRect?, custom: [Glyph]
    ) -> [RankHit] {
        // 顶部小牌可能横排点数和花色，也可能是三个竖向缩略牌。要求牌高、间距、基线同时匹配。
        let cards = blobs.filter {
            let a = px.norm($0.rect)
            if let region { return region.contains(CGPoint(x: a.midX, y: a.midY)) }
            let center = a.midX
            let belowTitle = (a.minY - px.header) / max(0.1, 1 - px.header)
            // 有记牌器时底牌通常靠左；另一类布局的底牌单独居中。每张都要在牌桌上沿。
            let top =
                belowTitle < 0.112 || (a.maxY < 0.215 && (0.3...0.58).contains(center) && a.height < 0.105)
            return top && a.minY >= px.header - 0.01 && a.height < 0.154 && (0.24...0.76).contains(center)
        }.sorted { $0.rect.minX < $1.rect.minX }
        var candidates = [[CGRect]]()
        for (idx, blob) in cards.enumerated() {
            let a = blob.rect
            let group = cards[idx...].map(\.rect).filter {
                abs($0.minY - a.minY) < 0.23 * a.height && (0.74...1.92).contains($0.height / a.height)
            }
            var strip = [CGRect]()
            for part in group {
                if let prev = strip.last, part.minX - prev.maxX > a.height * 0.55 { break }
                if let prev = strip.last, part.minX < prev.maxX - 0.33 * a.height { continue }
                // 紧邻的小牌偶尔由一两列抗锯齿像素连在一起。
                let units = part.width / a.height
                let count = units > 3.85 ? 3 : (units > 2.53 ? 2 : 1)
                guard units / CGFloat(count) <= 2.05 else { break }
                for n in 0..<count {
                    let w = part.width / CGFloat(count)
                    strip.append(
                        CGRect(
                            x: part.minX + CGFloat(n) * w, y: part.minY, width: w,
                            height: min(part.height, a.height * 1.05)))
                }
            }
            if strip.count != 3 { continue }
            let union = strip.reduce(CGRect.null) { $0.union($1) }
            guard region != nil || abs(union.midX / px.w - 0.5) < 0.14 else { continue }
            let cells = strip.map(\.width)
            guard cells.max()! < cells.min()! * 1.5 else { continue }
            candidates.append(strip)
        }
        // 若同时出现图标等多组白框，优先核对两个常见的底牌栏中心。
        func distance(_ group: [CGRect]) -> CGFloat {
            let x = group[1].midX / px.w
            return min(abs(x - 0.4), abs(x - 0.5))
        }
        for strip in candidates.sorted(by: { distance($0) < distance($1) }) {
            let hits = strip.compactMap { smallCard(image, px, box: $0, custom: custom) }
            if hits.count == 3 && hits.allSatisfy({ $0.score >= 0.715 && $0.rank != "?" }) { return hits }
        }
        if let region {
            let hits = RankReader.read(image, region: region, custom: custom)
            if hits.count == 3 && hits.allSatisfy({ $0.score >= 0.72 }) { return hits }
        }
        return []
    }

    private static func smallCard(_ image: CGImage, _ px: TablePixels, box: CGRect, custom: [Glyph]) -> RankHit?
    {
        let horizontal = box.width > box.height
        if !horizontal, let king = joker(px, box: box) { return king }
        let width = horizontal ? box.width * 0.535 : box.width
        let area = CGRect(x: box.minX, y: box.minY, width: width, height: box.height).insetBy(dx: -1, dy: -1)
            .intersection(px.bounds)
        let probe = Int(box.midY) * px.width + Int(box.maxX - box.width * 0.14)
        let dark = px.shade.indices.contains(probe) && px.shade[probe] < 160
        // 底牌变灰后，下面的黑桃有时比上面的数字更清楚，不能把花色认成 A，
        // 令同一局一直卡在底牌冲突。竖版只接收起笔在牌面上段的点数。
        let hit = RankReader.read(image, region: px.norm(area), custom: custom, dimmed: dark).first {
            horizontal || $0.box.minY * px.h < box.minY + 0.38 * box.height
        }
        if let hit, hit.score >= 0.735 { return hit }
        // 已打出的底牌会变灰。只在已成组的三张卡片中尝试较低对比度的数字。
        let left = Int(box.minX) + 1
        let right = Int(box.minX + width) - 1
        let top = box.minY <= 1 ? 0 : Int(box.minY) + 1
        let bottom = Int(box.minY + box.height * (horizontal ? 0.87 : 0.56))
        guard right > left, bottom > top, right <= px.width, bottom <= px.height else { return nil }
        var best = hit
        for threshold in [UInt8(88), 108, 128, 156, 198] {
            var glyphBox = CGRect.null
            var red = 0
            var n = 0
            for y in top..<bottom {
                for x in left..<right {
                    let idx = y * px.width + x
                    if px.shade[idx] >= threshold { continue }
                    glyphBox = glyphBox.union(CGRect(x: x, y: y, width: 1, height: 1))
                    n += 1
                    if px.ink[idx] == 2 { red += 1 }
                }
            }
            guard !glyphBox.isNull, glyphBox.height > box.height * (horizontal ? 0.46 : 0.28),
                (0.34...1.45).contains(glyphBox.width / glyphBox.height)
            else { continue }
            let sample = Glyph(glyphBox) { px.shade[$1 * px.width + $0] < threshold }
            let (rank, score) = sample.match()
            if rank != "0" && score > (best?.score ?? 0) {
                best = RankHit(
                    rank: rank, box: px.norm(glyphBox), red: red * 3 > n, sample: sample, score: score)
            }
        }
        return best
    }

    private static func identifyLandlord(_ result: TableRead, words: [Word]) -> Seat? {
        var farmers = Set<Seat>()
        var landlords = Set<Seat>()
        for (seat, n) in result.remaining where n > 17 { landlords.insert(seat) }
        for word in words where word.score > 0.5 {
            let x = word.box.midX
            let y = word.box.midY
            let text = word.text.replacingOccurrences(of: " ", with: "")
            guard text == "农民" || text == "地主", x < 0.24 || x > 0.76, y > 0.055 else { continue }
            let seat: Seat = y > 0.475 ? .me : (x < 0.5 ? .left : .right)
            if text == "地主" { landlords.insert(seat) } else { farmers.insert(seat) }
        }
        if farmers.count == 2 { landlords.formUnion(Set(Seat.allCases).subtracting(farmers)) }
        guard landlords.count == 1 && landlords.isDisjoint(with: farmers) else { return nil }
        return landlords.first
    }

    private static func turn(_ px: TablePixels, buttons: Buttons) -> Seat? {
        if !buttons.targets.isEmpty || buttons.rowEnabled { return .me }
        if buttons.layout == .compact { return px.sideClock }
        let timers = px.components(
            px.amber, minHeight: Int(px.h * 0.063), maxHeight: Int(px.h * 0.166), maxY: px.height)
        var votes = Set<Seat>()
        for blob in timers where (0.82...1.21).contains(blob.ratio) && (0.43...0.805).contains(blob.density) {
            let rect = px.norm(blob.rect)
            guard rect.midY > 0.12 && rect.midY < 0.73 else { continue }
            let seat: Seat
            if rect.midY > 0.47 {
                if !buttons.offered.isEmpty { continue }
                seat = .me
            } else if rect.midX < 0.4 {
                seat = .left
            } else if rect.midX > 0.6 {
                seat = .right
            } else {
                continue
            }
            votes.insert(seat)
        }
        return votes.count == 1 ? votes.first : nil
    }

    private struct CounterHit {
        let value: Int
        let box: CGRect
        let score: Float
    }

    // 紧凑桌面的余量在头像内侧。按游戏内容区域换算高度，同时读取镜像的两格，
    // 将装饰边框、头像下方的金币余额和顶部的记牌器排除在外。
    private static func compactCounters(_ px: TablePixels, words: [Word]) -> [Seat: Int] {
        let content = (1 - px.header) * px.h
        let centerY = px.header * px.h + content * 0.445
        let dy = Int(content * 0.022)
        let dx = Int(px.w * 0.0122)
        func number(_ center: CGFloat) -> Int? {
            let x0 = Int((px.w * center).rounded())
            let y0 = Int(centerY.rounded())
            guard x0 > dx, y0 > dy, x0 + dx < px.width, y0 + dy < px.height else { return nil }
            let ocr = words.compactMap { w -> Int? in
                guard abs(w.box.midY * px.h - centerY) < content * 0.016,
                    abs(w.box.midX - center) < 0.013, w.box.width < 0.044,
                    let n = Int(w.text), (0...20).contains(n)
                else { return nil }
                return n
            }
            var scores = [Int: Float]()
            for threshold: UInt8 in [165, 176, 185, 195, 205] {
                var parts = [CGRect]()
                var r = CGRect.null
                for x in x0 - dx...x0 + dx {
                    var col = CGRect.null
                    for y in y0 - dy...y0 + dy where px.shade[y * px.width + x] >= threshold {
                        col = col.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                    if !col.isNull {
                        r = r.union(col)
                    } else if !r.isNull {
                        parts.append(r)
                        r = .null
                    }
                }
                if !r.isNull { parts.append(r) }
                parts.removeAll { $0.height < content * 0.011 }
                guard (1...2).contains(parts.count),
                    abs(parts.reduce(CGRect.null) { $0.union($1) }.midX - CGFloat(x0)) <= px.w * 0.0045,
                    parts.allSatisfy({
                        (0.019...0.036).contains($0.height / content)
                            && (0.23...0.92).contains($0.width / $0.height)
                            && abs($0.midY - centerY) < 0.0055 * content
                    })
                else { continue }
                var value = 0
                var confidence: Float = 1
                for glyph in parts {
                    let (mark, score) = Glyph(glyph) { px.shade[$1 * px.width + $0] >= threshold }.match(
                        learned: Glyph.numerals)
                    let digit = glyph.width < glyph.height * 0.45 ? 1 : (Int(mark) ?? 99)
                    value = value * 10 + digit
                    confidence = min(confidence, score)
                }
                if (0...20).contains(value), confidence > 0.685, String(value).count == parts.count {
                    scores[value, default: 0] += confidence
                }
            }
            if let n = ocr.first, ocr.count == 1 { scores[n, default: 0] += 1.65 }
            let order = scores.sorted { ($0.value, -$0.key) > ($1.value, -$1.key) }
            guard let first = order.first, first.value >= 1.31,
                order.count == 1 || first.value - order[1].value > 0.20
            else { return nil }
            return first.key
        }
        var seats = [Seat: Int]()
        seats[.left] = number(0.1176)
        seats[.right] = number(0.8837)
        return seats
    }

    private static func countPair(
        _ px: TablePixels, buttons: Buttons, played: [Seat: [RankHit]] = [:],
        regions: [String: CGRect] = [:]
    )
        -> [Seat: Int]
    {
        var compact = buttons.layout == .compact ? compactCounters(px, words: buttons.words) : [:]
        // 一家出完时仍需读到另一家的余量。非结算画面上的 0 必须有本席亮出的牌支持，
        // 后续还要用这手牌的张数和牌型核实，不能见到 0 就直接结束。
        for seat in [Seat.left, .right]
        where compact[seat] == 0 && !buttons.settlement
            && (played[seat] ?? []).isEmpty
        { compact[seat] = nil }
        var result = compact.isEmpty ? mirroredCounts(px, buttons: buttons, played: played) : compact
        for side in [Seat.left, .right] {
            guard let roi = regions[side == .left ? "leftCount" : "rightCount"] else { continue }
            // 用户往往会把整块头像徽标一起框入。只要实际数字还在框内，优先沿用
            // 已剔除边框、经过多阈值投票的本帧结果，不让装饰线盖掉清晰的“17”。
            let center = CGPoint(x: side == .left ? 0.1176 : 0.8837, y: px.header + (1 - px.header) * 0.445)
            if let n = compact[side], roi.contains(center) {
                result[side] = n
                continue
            }
            // 框选区作为数字搜索范围，禁止把框中心当成点击点，或用之前的数值代填。
            let words = buttons.words.compactMap { w -> Int? in
                let t = TableProfile.compact(w.text).replacingOccurrences(of: "剩", with: "")
                    .replacingOccurrences(of: "张", with: "")
                guard roi.contains(CGPoint(x: w.box.midX, y: w.box.midY)), w.score >= 0.45,
                    let n = Int(t), (0...20).contains(n)
                else { return nil }
                return n
            }
            let value = words.count == 1 ? words[0] : counterInBox(px, box: roi)
            result[side] = value == 0 && !buttons.settlement && played[side] == nil ? nil : value
        }
        return result
    }

    private static func counterInBox(_ px: TablePixels, box: CGRect) -> Int? {
        let crop = box.applying(CGAffineTransform(scaleX: px.w, y: px.h)).integral.intersection(px.bounds)
        guard !crop.isEmpty, crop.width < px.w * 0.22, crop.height < px.h * 0.18 else { return nil }
        var candidates = [Int: Int]()
        for white in [true, false] {
            for limit in [UInt8(165), 190, 212] {
                func active(_ x: Int, _ y: Int) -> Bool {
                    let shade = px.shade[y * px.width + x]
                    return white ? shade >= limit : shade < 255 - limit
                }
                var parts = [CGRect]()
                var r = CGRect.null
                for x in Int(crop.minX)..<Int(crop.maxX) {
                    var col = CGRect.null
                    for y in Int(crop.minY)..<Int(crop.maxY) where active(x, y) {
                        col = col.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                    if !col.isNull {
                        r = r.union(col)
                    } else if !r.isNull {
                        parts.append(r)
                        r = .null
                    }
                }
                if !r.isNull { parts.append(r) }
                parts.removeAll { $0.height < crop.height * 0.26 }
                guard (1...2).contains(parts.count),
                    parts.allSatisfy({
                        $0.height > 5 && $0.height > crop.height * 0.39
                            && (0.19...0.97).contains($0.width / $0.height)
                    })
                else { continue }
                let ranks = parts.map { Glyph($0, pixel: active).match(learned: Glyph.numerals) }
                guard ranks.allSatisfy({ $0.1 >= 0.71 }), let value = Int(ranks.map { $0.0 }.joined()),
                    (0...20).contains(value),
                    String(value).count == ranks.count
                else { continue }
                candidates[value, default: 0] += 1
            }
        }
        let certain = candidates.filter { $0.value >= 2 }
        return certain.count == 1 ? certain.first?.key : nil
    }

    private static func mirroredCounts(_ px: TablePixels, buttons: Buttons, played: [Seat: [RankHit]]) -> [Seat:
        Int]
    {
        var readings = [CounterHit]()
        for word in buttons.words where word.score >= 0.55 {
            let rect = word.box
            guard rect.midY >= 0.042, rect.midY < 0.45, abs(rect.midX - 0.5) > 0.25, rect.height < 0.075,
                let n = Int(word.text.replacingOccurrences(of: "张", with: "")), (0...20).contains(n)
            else { continue }
            readings.append(CounterHit(value: n, box: rect, score: 0.92 + 0.08 * word.score))
        }
        // 小尺寸头像旁的数字 OCR 常被忽略。额外尝试白字和金字，要求两个座位高度与横坐标近似镜像。
        let digits = px.components(
            px.digits, minHeight: max(7, px.height / 57), maxHeight: Int(px.h * 0.065), maxY: px.height / 2
        )
        .filter {
            (0.18...0.96).contains($0.ratio) && (0.21...0.86).contains($0.density)
                && $0.rect.midY > px.h * 0.04 && $0.rect.midY < px.h * 0.45 && $0.rect.midX > px.w * 0.025
                && $0.rect.midX < px.w * 0.975
        }
        .map(\.rect).sorted { $0.midX < $1.midX }
        for a in digits {
            let row = digits.filter {
                abs($0.midY - a.midY) < a.height * 0.22 && abs($0.height - a.height) <= a.height * 0.28
            }
            if row.contains(where: { $0.maxX <= a.minX + 1 && a.minX - $0.maxX < a.height * 0.54 }) { continue }
            var group = [a]
            for other in row where other.minX >= a.maxX - 1 {
                if other.minX - group.last!.maxX > a.height * 0.54 { break }
                group.append(other)
            }
            if group.count > 2 { continue }
            var value = 0
            var confidence: Float = 1
            for (i, r) in group.enumerated() {
                let hit = Glyph(r) { px.digits[$1 * px.width + $0] > 0 }.match(learned: Glyph.numerals)
                let slim = i == 0 && r.width < r.height * 0.46
                let digit = slim ? 1 : Int(hit.0) ?? 99
                if i == 0 && digit == 0 && group.count > 1 { confidence = 0 }
                value = value * 10 + digit
                var score = hit.1
                if slim, group.count == 2, r.height <= 17, score >= 0.60, score < 0.72,
                    group[1].width > r.width * 1.25
                {
                    // 小窗中“17”的十位仅有三四个像素宽。必须有近乎贯穿的竖笔画，
                    // 右侧另有完整个位；不把孤立细线或倾斜的 7 放宽成余量。
                    for x in Int(r.minX)..<Int(r.maxX) {
                        let rows = Int(r.minY)..<Int(r.maxY)
                        if rows.filter({ px.digits[$0 * px.width + x] == 1 }).count * 5 >= rows.count * 4 {
                            score = 0.74
                            break
                        }
                    }
                }
                confidence = min(confidence, score)
            }
            if confidence >= 0.72 && (0...20).contains(value) {
                let box = group.reduce(CGRect.null) { $0.union($1) }
                readings.append(CounterHit(value: value, box: px.norm(box), score: confidence))
            }
        }
        var best: CGFloat = 0
        var counts = [Seat: Int]()
        // JJ 的金币积分在白色余牌数上方，缩放后“856 / 9595”中的个别金色数字
        // 会分离成看似对称的“6 / 9”。两套读法共用颜色检查，优先选同排的白字。
        // 仍保留只有金色数字的其他皮肤，避免硬编码某一套坐标。
        let candidates = readings.map { hit -> CounterHit in
            let rect = hit.box.applying(CGAffineTransform(scaleX: px.w, y: px.h)).integral.intersection(
                px.bounds)
            guard !rect.isEmpty else { return hit }
            var white = 0
            var gold = 0
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) {
                    let c = px.digits[y * px.width + x]
                    if c == 1 { white += 1 }
                    if c == 2 { gold += 1 }
                }
            }
            let isGold = gold >= 4 && gold * 4 > white
            return CounterHit(value: hit.value, box: hit.box, score: hit.score - (isGold ? 0.36 : 0))
        }
        for left in candidates where left.box.midX < 0.25 {
            for right in candidates where right.box.midX > 0.75 {
                // 两侧必须成对有效。不能先挑中伪造的“0 和 1”再只丢掉 0，否则叫分时
                // 另一侧的 1 会被当成余牌。无胜利文字时，零余量还须有同一席合法出牌。
                if left.value == 0 || right.value == 0 {
                    guard left.value != right.value else { continue }
                    let finalSeat: Seat = left.value == 0 ? .left : .right
                    guard
                        buttons.settlement
                            || (buttons.offered.isEmpty && buttons.bids.isEmpty
                                && played[finalSeat]?.isEmpty == false)
                    else { continue }
                }
                let horizontal = abs(left.box.midX + right.box.midX - 1)
                let vertical = abs(left.box.midY - right.box.midY)
                let scale = left.box.height / right.box.height
                guard horizontal <= 0.032 && vertical <= 0.024 && (0.6...1.6).contains(scale) else { continue }
                let score =
                    CGFloat(left.score + right.score) - horizontal * 6 - vertical * 9 - left.box.midY * 0.28
                if score > best {
                    best = score
                    counts = [.left: left.value, .right: right.value]
                }
            }
        }
        return counts
    }
}
