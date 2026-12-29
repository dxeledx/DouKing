import CoreGraphics
import CoreText
import Foundation

struct RankHit {
    let rank: String
    let box: CGRect
    let red: Bool
    let sample: Glyph
    let score: Float
    // 仅在公开牌史和当前帧能唯一确定竖排王时置位，原始字形分数保留用于复核。
    var verifiedJoker = false
    var usable: Bool { rank != "?" && (score >= 0.68 || verifiedJoker) }
    // 王可能只识别到第一行 J，或识别到整列 JOK。牌顶相同就不因框高变化判为抬牌。
    var anchorY: CGFloat { rank.hasSuffix("王") ? box.minY : box.midY }
}

// 保存归一化的牌角字形，不保存用户名、头像及原始截图。
struct Glyph: Codable {
    static let w = 22, h = 32
    var ink: [UInt8]
    var aspect: Float
    var rank: String

    init(_ rect: CGRect, name: String = "", pixel: (Int, Int) -> Bool) {
        let w = Int(rect.width)
        let h = Int(rect.height)
        var cells = [UInt8](repeating: 0, count: Self.w * Self.h)
        // 先按字形外接框缩放，再用亚像素采样减小投屏的锯齿差异。
        for y in 0..<(Self.h * 2) {
            let yy = Int(rect.minY) + (2 * y + 1) * h / (4 * Self.h)
            for x in 0..<(Self.w * 2) {
                let xx = Int(rect.minX) + (2 * x + 1) * w / (4 * Self.w)
                if pixel(xx, yy) { cells[(y / 2) * Self.w + x / 2] += 1 }
            }
        }
        ink = cells
        aspect = Float(w) / Float(h)
        rank = name
    }

    // 余牌数包含独立的 1，扑克牌点数没有；两条识别路径共享其余字形模板。
    static let numerals = allPrinted.filter { $0.rank.count == 1 && Int($0.rank) != nil }
    private static let printed = allPrinted.filter { $0.rank != "1" }
    private static let allPrinted: [Glyph] = {
        var templates = [Glyph?]()
        // 用系统衬线和无衬线字体生成通用原型，游戏主题和分辨率不参与查表。
        for name in [
            "TimesNewRomanPS-BoldMT", "Georgia-Bold", "TimesNewRomanPSMT",
            "HelveticaNeue-Bold", "Arial-BoldMT", "HelveticaNeue-Medium", "Menlo-Bold", "Cambria-Bold",
        ] {
            let font = CTFontCreateWithName(name as CFString, 96, nil)
            for char in "23456789JQKA01".utf16 {
                var unit = char
                var glyph = CGGlyph()
                guard CTFontGetGlyphsForCharacters(font, &unit, &glyph, 1),
                    let path = CTFontCreatePathForGlyph(font, glyph, nil)
                else { continue }
                let rank = String(UnicodeScalar(char)!)
                templates.append(rasterize(path, rank))
                if rank == "0" {
                    // 压缩投屏后两个数字的笔画有时相连，额外生成紧排的双数字模板。
                    var one: UniChar = 49
                    var left = CGGlyph()
                    guard CTFontGetGlyphsForCharacters(font, &one, &left, 1),
                        let first = CTFontCreatePathForGlyph(font, left, nil)
                    else { continue }
                    for inset in [CGFloat(-0.13), 0.03] {
                        let pair = CGMutablePath()
                        pair.addPath(first)
                        let dx =
                            first.boundingBoxOfPath.maxX - path.boundingBoxOfPath.minX + inset
                            * path.boundingBoxOfPath.width
                        pair.addPath(path, transform: CGAffineTransform(translationX: dx, y: 0))
                        templates.append(rasterize(pair, "10"))
                    }
                }
            }
        }
        return templates.compactMap { $0 }
    }()

    private static func rasterize(_ path: CGPath, _ rank: String) -> Glyph? {
        let bounds = path.boundingBoxOfPath
        let w = Int(ceil(bounds.width))
        let h = Int(ceil(bounds.height))
        guard w > 0, h > 0,
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
            let data = ctx.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
        ctx.addPath(path)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fillPath()
        return withExtendedLifetime(ctx) {
            Glyph(CGRect(x: 0, y: 0, width: w, height: h), name: rank) { data[$1 * w + $0] >= 128 }
        }
    }

    func match(learned: [Glyph]? = nil) -> (String, Float) {
        var result = ("?", Float(0))
        for ref in learned ?? Self.printed where ink.count == ref.ink.count {
            var intersection = 0
            var total = 0
            for i in ink.indices {
                let a = Int(ink[i])
                let b = Int(ref.ink[i])
                intersection += a * b
                total += a * a + b * b
            }
            let score = 2 * Float(intersection) / Float(max(1, total)) - 0.045 * abs(aspect - ref.aspect)
            if score > result.1 { result = (ref.rank, score) }
        }
        return result
    }
}

private struct Mark {
    var box: CGRect
    var red: Bool
    var x: CGFloat { box.midX }
    var y: CGFloat { box.midY }
    var h: CGFloat { box.height }
    var w: CGFloat { box.width }
}

private struct Page {
    let w: Int, h: Int
    let ink: [UInt8]
    let light: [UInt8]

    init?(_ image: CGImage, faintRed: Bool, dimmed: Bool) {
        let w = image.width
        let h = image.height
        guard w > 8, h > 8, w <= 4096, h <= 4096,
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let p = ctx.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        // p 指向上下文持有的像素，读完所有行之前不能释放 CGContext。
        defer { withExtendedLifetime(ctx) {} }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var ink = [UInt8](repeating: 0, count: w * h)
        var paper = ink
        // 约束的是牌自身的明暗对比，避免对桌布颜色、人物和按钮作假设。
        for i in 0..<(w * h) {
            let r = Int(p[4 * i])
            let g = Int(p[4 * i + 1])
            let b = Int(p[4 * i + 2])
            // JJ 托管会给手牌蒙上灰层。只在确认遮罩后使用低亮度阈值，不改变普通牌桌的分割。
            if dimmed {
                if min(r, g, b) >= 90 && max(r, g, b) - min(r, g, b) < 43 { paper[i] = 1 }
                if r > g + 25 && r > b + 19 && g < 86 {
                    ink[i] = 2
                } else if 2 * r + 5 * g + b < 640 {
                    ink[i] = 1
                }
            } else {
                if min(r, g, b) >= 155 && max(r, g, b) - min(r, g, b) < 70 { paper[i] = 1 }
                if (r > g + 42 && r > b + 30 && g < 133) || (faintRed && r > g + 26 && r > b + 20 && g < 158) {
                    ink[i] = 2
                } else if 2 * r + 5 * g + b < 1024 {
                    ink[i] = 1
                }
            }
        }
        self.ink = ink
        self.light = paper
        self.w = w
        self.h = h
    }

    func marks(manual: Bool) -> [Mark] {
        var mask = ink
        var marks = [Mark]()
        // 外圈清空一像素，八邻域连通搜索就不会跨行或越界。
        for x in 0..<w {
            mask[x] = 0
            mask[(h - 1) * w + x] = 0
        }
        for y in 0..<h {
            mask[y * w] = 0
            mask[y * w + w - 1] = 0
        }
        let steps = [-w - 1, -w, 1 - w, -1, 1, w - 1, w, w + 1]
        var todo = [Int]()
        let small = manual ? 5 : max(6, min(w, h) / 60)
        for start in w..<(mask.count - w) where mask[start] != 0 {
            var minX = start % w
            var maxX = minX
            var maxY = start / w
            let minY = maxY
            var count = 0
            var red = 0
            todo.append(start)
            mask[start] = 0
            while let idx = todo.popLast() {
                let x = idx % w
                let y = idx / w
                minX = min(minX, x)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
                count += 1
                if ink[idx] == 2 { red += 1 }
                for d in steps where mask[idx + d] != 0 {
                    mask[idx + d] = 0
                    todo.append(idx + d)
                }
            }
            let height = maxY - minY + 1
            let width = maxX - minX + 1
            guard height >= small, height < (manual ? h : min(w, h) / 4),
                width >= 2, width * 10 >= height * 2, width * 10 <= 13 * height,
                count * 7 > width * height, count * 100 < width * height * 96
            else { continue }
            var white = 0
            for x in minX...maxX { white += Int(light[(minY - 1) * w + x]) + Int(light[(maxY + 1) * w + x]) }
            for y in minY...maxY { white += Int(light[y * w + minX - 1]) + Int(light[y * w + maxX + 1]) }
            guard white > (height + width) * 11 / 10 else { continue }
            marks.append(
                Mark(box: CGRect(x: minX, y: minY, width: width, height: height), red: red * 2 > count))
        }
        return marks.sorted { $0.x < $1.x }
    }

    // 投屏原图中细红笔画容易被断开或连到相邻字母。以 J 为锚点按行切开同色墨迹，
    // 分别验证 O 和 K。这样不依赖下方字母恰好各自形成完整的连通域。
    func verticalJoker(_ j: Mark, dimmed: Bool) -> CGRect? {
        let color: UInt8 = j.red ? 2 : 1
        let l = max(0, Int(j.x - 0.66 * j.h))
        let r = min(w, Int(ceil(j.x + 0.66 * j.h)))
        func letter(_ start: CGFloat, _ stop: CGFloat) -> (CGRect, String, Float)? {
            let a = max(0, Int(j.box.minY + j.h * start))
            let b = min(h, Int(ceil(j.box.minY + j.h * stop)))
            guard a < b, l < r else { return nil }
            var x0 = r
            var x1 = l
            var y0 = b
            var y1 = a
            for y in a..<b {
                for x in l..<r where ink[y * w + x] == color {
                    x0 = min(x0, x)
                    x1 = max(x1, x)
                    y0 = min(y0, y)
                    y1 = max(y1, y)
                }
            }
            guard x1 > x0, y1 > y0 else { return nil }
            let box = CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
            guard (0.58...1.32).contains(box.height / j.h), (0.58...1.34).contains(box.width / j.h),
                abs(box.midX - j.x) < 0.22 * j.h
            else { return nil }
            let hit = Glyph(box) { ink[$1 * w + $0] == color }.match()
            return (box, hit.0, hit.1)
        }
        guard let o = letter(1.03, 2.30), o.1 == "0", o.2 > 0.71 else { return nil }
        if let k = letter(2.31, 3.56), k.1 == "K", k.2 > 0.66 { return j.box.union(k.0) }
        // 托管按钮会遮住第三行，只保留确实读到的 J、O 范围。
        return dimmed && o.2 >= 0.78 ? j.box.union(o.0) : nil
    }
}

enum RankReader {
    // 只处理牌列最左侧、只剩竖排 J 的问号。当前牌列必须可由之前核实的手牌、
    // 公开底牌或本家桌面出牌唯一还原，不能按红黑色把普通 J 猜成王。
    static func reconcileJokers(_ hits: [RankHit], known: [String], table: TableRead) -> [RankHit] {
        let unknown = hits.indices.filter { hits[$0].rank == "?" }
        guard !known.isEmpty, (1...2).contains(unknown.count), unknown.allSatisfy({ $0 < 2 }),
            let reference = hits.first(where: { $0.usable && !$0.rank.hasSuffix("王") }),
            hits.allSatisfy({ $0.usable || $0.rank == "?" })
        else { return hits }
        var expected = known
        if hits.count == 20 && known.count == 17 && table.bottom.count == 3,
            table.bottom.allSatisfy({ $0.score >= 0.65 })
        {
            expected += table.bottom.map(\.rank)
        } else if hits.count < known.count, let played = table.played[.me], !played.isEmpty,
            played.allSatisfy({ $0.score >= 0.64 }),
            let rest = Pack.removing(played.map(\.rank), from: known)
        {
            expected = rest
        }
        guard hits.count == expected.count, Pack.valid(expected) else { return hits }
        var result = hits
        for i in unknown {
            let h = hits[i]
            let mark = h.sample.match()
            guard h.score == 0, mark.0 == "J", mark.1 >= 0.78,
                (0.38...0.70).contains(h.box.height / reference.box.height),
                h.box.minY > 0.55, abs(h.box.minY - reference.box.minY) < reference.box.height * 1.45
            else { return hits }
            result[i] = RankHit(
                rank: h.red ? "大王" : "小王", box: h.box, red: h.red, sample: h.sample, score: h.score,
                verifiedJoker: true)
        }
        let ranks = result.map(\.rank)
        return ranks == Pack.ordered(expected) ? result : hits
    }

    private struct Candidate {
        var rect: CGRect
        var name: String
        var red: Bool
        var score: Float
        var suit: Bool
        var h: CGFloat { rect.height }
        var x: CGFloat { rect.midX }
        var y: CGFloat { rect.midY }
    }

    static func read(
        _ image: CGImage, region: CGRect?, custom: [Glyph] = [], expectedCount: Int? = nil, dimmed: Bool = false
    )
        -> [RankHit]
    {
        let initial = scan(
            image, region: region, custom: custom, faintRed: false, expectedCount: expectedCount, dimmed: dimmed
        )
        if dimmed { return initial }
        // 小图压缩后红色细笔画可能断裂。仅当牌列中间有空位才尝试放宽红色阈值。
        guard initial.count >= 5 else { return initial }
        let gaps = zip(initial, initial.dropFirst()).map { $1.box.midX - $0.box.midX }
        let pitch = gaps.sorted()[gaps.count / 2]
        guard pitch > 0, gaps.contains(where: { $0 > pitch * 1.65 }) else { return initial }
        let next = scan(image, region: region, custom: custom, faintRed: true, expectedCount: expectedCount)
        // 额外找到的牌必须填在原行内部，原有的每一张仍需匹配。
        guard next.count > initial.count,
            abs(next[0].box.midX - initial[0].box.midX) < pitch * 0.25,
            abs(next[next.count - 1].box.midX - initial[initial.count - 1].box.midX) < pitch * 0.25,
            initial.allSatisfy({ previous in
                next.contains {
                    $0.rank == previous.rank && abs($0.box.midX - previous.box.midX) < pitch * 0.25
                        && abs($0.box.midY - previous.box.midY) < previous.box.height * 0.25
                }
            })
        else { return initial }
        return next
    }

    private static func scan(
        _ image: CGImage, region: CGRect?, custom: [Glyph], faintRed: Bool,
        expectedCount: Int?, dimmed: Bool = false
    ) -> [RankHit] {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let rect =
            region.map {
                $0.applying(CGAffineTransform(scaleX: full.width, y: full.height)).integral.intersection(full)
            } ?? full
        guard !rect.isEmpty, let crop = image.cropping(to: rect),
            let page = Page(crop, faintRed: faintRed, dimmed: dimmed)
        else { return [] }
        let marks = page.marks(manual: region != nil)
        // 嘈杂背景或大段文字并非可辨认的牌桌，防止候选组合耗尽实时采集队列。
        guard !marks.isEmpty, marks.count < 650 else { return [] }
        let small = region == nil ? max(9, min(page.h, page.w) / (faintRed ? 35 : 30)) : 6
        var candidates = [Candidate]()
        var jokers = [Candidate]()
        var partials = [Candidate]()
        for m in marks {
            let below = marks.filter { abs($0.x - m.x) < 0.34 * m.h && $0.y > m.y && $0.red == m.red }
            let sample = Glyph(m.box) { page.ink[$1 * page.w + $0] != 0 }
            let (name, score) = sample.match()
            // 大小王的牌角常为竖排 JOK 或 JOKER，不能把第一个 J 当成普通单牌。
            let stacked = below.filter { $0.h > 0.62 * m.h && $0.h < 1.55 * m.h && $0.y - m.y < 3.35 * m.h }
            if stacked.count >= 2 {
                // 小尺寸直播图中 J 的弯钩容易缺失，此时再核对纵向排列的 O 和 K。
                let tail = stacked.sorted { $0.y < $1.y }.prefix(2)
                let names = tail.map { mark in
                    Glyph(mark.box) { page.ink[$1 * page.w + $0] != 0 }.match().0
                }
                if name == "J" || names == ["0", "K"] {
                    let glyphBox = tail.reduce(m.box) { $0.union($1.box) }
                    jokers.append(
                        Candidate(
                            rect: glyphBox, name: m.red ? "大王" : "小王", red: m.red, score: score,
                            suit: false))
                }
            } else if name == "J" && score > 0.78 {
                if let stack = page.verticalJoker(m, dimmed: dimmed) {
                    jokers.append(
                        Candidate(rect: stack, name: m.red ? "大王" : "小王", red: m.red, score: score, suit: false)
                    )
                    continue
                }
                // 牌角被回放控制条遮挡，仅看见一个小 J 时保留待确认位置。
                partials.append(Candidate(rect: m.box, name: "?", red: m.red, score: 0, suit: false))
            }
            guard m.h >= CGFloat(small), m.w >= m.h * 0.38, m.w < m.h * 1.15 else { continue }
            let suit = below.contains {
                $0.y - m.y < 1.55 * m.h && $0.y - m.y > 0.66 * m.h && $0.h <= 1.05 * m.h && $0.h >= 0.29 * m.h
            }
            var rank = name
            var box = m.box
            // “10”经常被分成细长的 1 与中空的 0。仅合并同色、等高且相邻的一对。
            if name == "0",
                let one = marks.last(where: {
                    $0.x < m.x && m.box.minX - $0.box.maxX >= -0.15 * m.h
                        && m.box.minX - $0.box.maxX < m.h * 0.18 && abs($0.h - m.h) < 0.17 * m.h
                        && abs($0.y - m.y) < 0.12 * m.h && $0.red == m.red && $0.w < 0.5 * m.h
                })
            {
                rank = "10"
                box = one.box.union(m.box)
            } else if name == "0" {
                rank = "10"
            }
            if score < 0.55 || (score < 0.67 && !suit && region == nil) { continue }
            candidates.append(Candidate(rect: box, name: rank, red: m.red, score: score, suit: suit))
        }

        // 只剩王与一张普通牌时，竖排王的 K 和旁边的黑桃花色容易被错误组合成一行。
        // 只排除位于已识别竖排王内部的字母，小图、原图和手动框选采用同一约束。
        if !jokers.isEmpty {
            candidates.removeAll { c in
                jokers.contains { j in
                    abs(c.x - j.x) < 0.25 * j.h && c.h < 0.62 * j.h && c.y > j.rect.minY
                        && c.y < j.rect.maxY + (region != nil || dimmed ? 0.8 * j.h : 0)
                }
            }
        }

        // 在整幅图上寻找近似等高、等距的牌列。下方大牌和有花色支撑的行优先。
        var best = [Candidate]()
        var bestScore: CGFloat = 0
        for seed in candidates {
            // JJ 的选牌动画会将一部分手牌抬高。只把带同色花色且字高相近的牌归入第二条基线。
            let row = candidates.filter {
                let delta = abs($0.y - seed.y) / seed.h
                return abs($0.h - seed.h) < seed.h * 0.24
                    && (delta < 0.31 || (delta < 1.05 && $0.suit && seed.suit))
            }
            var run = [Candidate]()
            func evaluate() {
                guard !run.isEmpty else { return }
                let support = run.filter(\.suit).count
                // 直播回放有时只保留数字，花色在画面外。此时要求牌列等距、贴近下边缘且字形清晰。
                let cropped =
                    seed.y + seed.h * 1.6 >= rect.height && run.count >= 2
                    && run.allSatisfy { $0.score >= 0.76 }
                    && zip(run, run.dropFirst()).allSatisfy { (0.72...2.0).contains(($1.x - $0.x) / seed.h) }
                guard
                    region != nil
                        || (seed.y > full.height * 0.57 && run.count >= 2
                            && (support * 3 >= run.count || cropped))
                else { return }
                let weight = CGFloat(run.count + support) * seed.h * (1 + seed.y / rect.height)
                if weight > bestScore {
                    best = run
                    bestScore = weight
                }
            }
            for c in row {
                if let prev = run.last {
                    if prev.rect.intersects(c.rect) {
                        if prev.rect.width < c.rect.width { run[run.count - 1] = c }
                        continue
                    }
                    if c.x - prev.x > seed.h * 2.8 {
                        evaluate()
                        run.removeAll()
                    }
                }
                run.append(c)
            }
            evaluate()
        }
        // 最后几张牌会在底部居中。允许单牌抬起后靠近按钮栏，仍须满足牌角、花色、
        // 位置及尺寸约束。记牌器提供的张数只调整检测门槛，不能用来补牌。
        if region == nil {
            let shortHand = (1...3).contains(expectedCount ?? 0)
            let minimum = min(full.height, full.width) * (shortHand ? 0.042 : 0.048)
            let bottomY = full.height * (shortHand ? 0.639 : 0.671)
            let lastRow = best.map(\.y).max() ?? 0
            func atBottom(_ card: Candidate, size: CGFloat) -> Bool {
                card.y > bottomY && size >= minimum && abs(card.x - full.midX) < full.width * 0.21
                    && card.y > lastRow + 1.5 * size && size > (best.first?.h ?? 0) * 1.22
            }
            let singles = candidates.filter {
                let masked =
                    dimmed && $0.h >= full.height * 0.052 && $0.score >= 0.82
                    && $0.rect.minY > 0.64 * full.height
                return ($0.suit || masked) && $0.score >= 0.80 && atBottom($0, size: $0.h)
            }
            let onlyJokers = jokers.filter {
                $0.score >= 0.72 && atBottom($0, size: $0.h * 0.56)
            }
            if let last = singles.max(by: { $0.h < $1.h }) {
                best = [last]
            } else if (1...2).contains(onlyJokers.count), Set(onlyJokers.map(\.name)).count == onlyJokers.count
            {
                best = onlyJokers
            }
        } else if (1...2).contains(jokers.count), Set(jokers.map(\.name)).count == jokers.count,
            jokers.allSatisfy({ $0.score >= 0.72 }),
            best.allSatisfy({ $0.h < 0.45 * jokers[0].h })
        {
            best = jokers
        }
        guard let first = best.first, best.count <= 20 else { return [] }
        let spacing = best.count > 1 ? (best.last!.x - first.x) / CGFloat(best.count - 1) : 1.45 * first.h
        // 检查左端最多两张王，优先使用垂直字形证据，允许已选牌略微抬高。
        for _ in 0..<2 {
            if first.name.hasSuffix("王") { break }
            let target = best[0].x - spacing
            if let j = jokers.filter({
                guard abs($0.rect.minY - first.rect.minY) < first.h * 1.4 else { return false }
                if abs($0.x - target) < 0.43 * spacing { return true }
                // 从三张中甩出中间一张，左右两张会短暂停在原位。必须同时看清王的完整
                // 竖排字形及同高普通牌，才允许中间留一张的空位，不能用历史直接补出王。
                return region == nil && expectedCount == 3 && best.count == 1 && $0.score >= 0.8
                    && (1.36...2.18).contains($0.h / first.h)
                    && (2.04...2.67).contains((first.x - $0.x) / first.h)
                    && abs($0.rect.minY - first.rect.minY) < first.h * 0.26
            })
            .min(by: { abs($0.x - target) < abs($1.x - target) }) {
                best.insert(j, at: 0)
            } else if let partial = partials.first(where: {
                abs($0.x - target) < 0.33 * spacing && abs($0.rect.minY - first.rect.minY) < first.h * 0.24
                    && (0.4...0.7).contains($0.h / first.h)
            }) {
                best.insert(partial, at: 0)
            } else {
                break
            }
        }
        guard best.count <= 20 else { return [] }
        return best.map { c in
            let box = c.rect.offsetBy(dx: rect.minX, dy: rect.minY)
                .applying(CGAffineTransform(scaleX: 1 / full.width, y: 1 / full.height))
            // 用完整牌角匹配已确认的样本，防止把竖排王的 J 记成普通 J 或把 10 记为 0。
            let sample = Glyph(c.rect) { page.ink[$1 * page.w + $0] != 0 }
            let (label, similarity) = sample.match(learned: custom)
            let corrected = similarity > 0.92 && (!label.hasSuffix("王") || c.red == (label == "大王"))
            let rank = corrected ? label : (c.score < 0.62 ? "?" : c.name)
            return RankHit(
                rank: rank, box: box, red: c.red, sample: sample, score: corrected ? similarity : c.score)
        }
    }
}
