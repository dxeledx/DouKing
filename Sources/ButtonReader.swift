import CoreGraphics
import CoreText
import Foundation
import Vision

enum ButtonReader {
    // 中文依赖 accurate 模型。首次加载可能比一手牌的时限还长，提前用本地绘制的文字预热。
    static func warmup() {
        guard
            let ctx = CGContext(
                data: nil, width: 480, height: 256, bitsPerComponent: 8, bytesPerRow: 480,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        else { return }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 256))
        let font = CTFontCreateWithName("PingFangSC-Medium" as CFString, 40, nil)
        let text = NSAttributedString(
            string: "出牌  不叫  2 分", attributes: [.init(kCTFontAttributeName as String): font])
        ctx.textPosition = CGPoint(x: 52, y: 100)
        CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
        if let image = ctx.makeImage() { _ = words(image) }
    }

    // 全图只走一次中文 OCR，保留未被识别为按钮的文字，供三家头像、倒计时和余牌判定。
    private static func words(_ image: CGImage, region: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1))
        -> [Word]
    {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["zh-Hans", "en-US"]
        req.usesLanguageCorrection = false
        req.minimumTextHeight = 0.012
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
        } catch {
            return []
        }
        return (req.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let b = observation.boundingBox
            let box = CGRect(
                x: region.minX + b.minX * region.width, y: region.minY + (1 - b.maxY) * region.height,
                width: b.width * region.width, height: b.height * region.height)
            return Word(text: candidate.string, box: box, score: candidate.confidence)
        }
    }

    private static func clean(_ value: String) -> String {
        value.applyingTransform(.fullwidthToHalfwidth, reverse: false)?
            .filter { !$0.isWhitespace } ?? value
    }

    // 完整匹配词条，禁止在“加倍领奖”“充值送 3 分”等长文本里截取动作。
    private static func command(_ text: String) -> Command? {
        switch text {
        case "不叫", "不叫分", "0分": return .bid(0)
        case "叫地主", "叫牌", "叫": return .choice(.call, 1)
        case "不叫地主": return .choice(.call, 0)
        case "抢地主", "抢": return .choice(.rob, 1)
        case "不抢地主", "不抢": return .choice(.rob, 0)
        case "1分", "一分": return .bid(1)
        case "2分", "二分": return .bid(2)
        case "3分", "三分": return .bid(3)
        case "不加倍": return .double(0)
        case "加倍", "加倍×2", "加倍x2", "加倍X2": return .double(1)
        case "出牌": return .play
        case "不出", "不要", "要不起", "过牌", "不跟", "过", "不要牌", "大不过": return .pass
        default: return nil
        }
    }

    private struct Label {
        let word: Word
        let text: String
        var action: Command?
        var x: CGFloat { word.box.midX }
        var y: CGFloat { word.box.midY }
        var h: CGFloat { word.box.height }
        var isHint: Bool { text == "提示" || text == "重选" || text == "取消选择" }
        var isOptionalDouble: Bool { ["加倍×2", "加倍x2", "加倍X2"].contains(text) }
        var inBand: Bool {
            (0.355...0.765).contains(y) && (0.085...0.935).contains(x)
                && (0.021...0.126).contains(h) && (0.015...0.255).contains(word.box.width)
        }
        init?(_ word: Word) {
            let text = clean(word.text)
            self.action = command(text)
            self.word = word
            self.text = text
            if action == nil && !isHint { return nil }
        }
    }

    private static func settlement(_ words: [Word]) -> Bool {
        var scoreLabels = 0
        for word in words {
            let value = clean(word.text)
            if [
                "再来一局", "再來一局", "下一局", "继续游戏", "重新开局", "本局结算", "结算", "比赛结束", "牌局结束", "本局结束", "游戏结束", "胜利", "失败",
                "你赢了", "你输了",
            ].contains(value) {
                return true
            }
            // 缩放后的黑桃花色和牌面数字会被 OCR 合并成“+6”“+9”。底部手牌区的
            // 文字不能作为三家结算分数，低置信度的符号也不参与投票。
            if word.score >= 0.5, word.box.midY < 0.72, word.box.height >= 0.04,
                value.first == "+" || value.first == "-",
                Int(value.dropFirst()) != nil
            {
                scoreLabels += 1
            }
        }
        return scoreLabels >= 3
    }

    private static func hasBlockingPrompt(
        _ words: [Word], checkingManaged: Bool = false, allowOptionalBoost: Bool = false
    ) -> Bool {
        // 遮罩上可能还看得到原牌桌按钮。中部出现消费、广告或托管提示时整组操作无效。
        // 角落常驻的商城入口和领金币标记不用于判断这一手。
        let terms = [
            "充值", "购买", "支付", "付费", "报名费", "立即报名", "观看广告", "看广告",
            "加倍领奖", "领取奖励", "下载", "取消托管", "托管中", "超级加倍", "加倍卡",
        ]
        return words.contains { word in
            guard (0.12...0.88).contains(word.box.midX),
                (0.20...(checkingManaged ? 0.96 : 0.79)).contains(word.box.midY)
            else {
                return false
            }
            let value = clean(word.text)
            // 普通加倍和不加倍之间可能另有消耗道具的按钮。只有精确命中的选项
            // 才能从遮挡判断中排除，该选项本身永远不进入点击目标。
            if allowOptionalBoost && value == "超级加倍" { return false }
            if checkingManaged && ["取消托管", "托管中"].contains(value) { return false }
            return terms.contains(where: value.contains)
        }
    }

    // 托管按钮位于手牌区。文字必须完整、蓝色背景必须存在，不能把气泡或弹窗当成解除按钮。
    private static func managedButton(_ frame: CGImage, words: [Word]) -> CGRect? {
        guard !hasBlockingPrompt(words, checkingManaged: true) else { return nil }
        let labels = words.filter {
            clean($0.text) == "取消托管" && $0.score >= 0.5 && (0.40...0.60).contains($0.box.midX)
                && (0.75...0.94).contains($0.box.midY) && (0.058...0.20).contains($0.box.width)
                && (0.022...0.09).contains($0.box.height)
        }
        guard labels.count == 1, let box = labels.first?.box else { return nil }
        let roi = box.insetBy(dx: -0.012, dy: -0.011).applying(
            CGAffineTransform(scaleX: CGFloat(frame.width), y: CGFloat(frame.height))
        ).integral
        guard let crop = frame.cropping(to: roi),
            let ctx = CGContext(
                data: nil, width: 40, height: 16, bitsPerComponent: 8, bytesPerRow: 160,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let p = ctx.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        defer { withExtendedLifetime(ctx) {} }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 40, height: 16))
        var blue = 0
        for i in 0..<640 {
            let r = Int(p[4 * i])
            let g = Int(p[4 * i + 1])
            let b = Int(p[4 * i + 2])
            if b > 146 && b > r + 40 && b > g + 18 { blue += 1 }
        }
        return blue > 225 ? box : nil
    }

    // 使用文字周围的饱和度而非某个固定颜色。灰色操作只能作为阶段线索，不能成为点击目标。
    private struct Strip {
        let width: Int
        let height: Int
        let top: Int
        let rows: Int
        let canvas: CGContext

        init?(_ image: CGImage) {
            width = image.width
            height = image.height
            top = Int(CGFloat(height) * 0.32)
            rows = Int(CGFloat(height) * 0.46)
            guard let section = image.cropping(to: CGRect(x: 0, y: top, width: width, height: rows)),
                let ctx = CGContext(
                    data: nil, width: width, height: rows, bitsPerComponent: 8,
                    bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            ctx.draw(section, in: CGRect(x: 0, y: 0, width: width, height: rows))
            canvas = ctx
        }

        func active(_ label: Label) -> Bool {
            guard let px = canvas.data?.assumingMemoryBound(to: UInt8.self) else { return false }
            let cx = label.x * CGFloat(width)
            let cy = label.y * CGFloat(height) - CGFloat(top)
            let dx = label.word.box.width * CGFloat(width)
            let dy = label.h * CGFloat(height)
            // 跳过文字中心，取字框上下两侧。白底的历史气泡与置灰按钮都不能点。
            var vivid = 0
            var total = 0
            for i in -9...9 {
                let x = Int(cx + CGFloat(i) * dx / 17)
                guard x >= 0 && x < width else { continue }
                for j in [-6, -5, -4, -3, 3, 4, 5, 6] {
                    let y = Int(cy + CGFloat(j) * dy / 10)
                    guard y >= 0 && y < rows else { continue }
                    let k = (y * width + x) * 4
                    let r = Int(px[k])
                    let g = Int(px[k + 1])
                    let b = Int(px[k + 2])
                    let peak = max(r, g, b)
                    if peak >= 130 && peak - min(r, g, b) >= 48 { vivid += 1 }
                    total += 1
                }
            }
            return total > 60 && vivid * 100 >= total * 46
        }

        // 在操作行的两个控件之间核实倒计时：外圈为黄/红，外侧应落在桌布上。
        // 只有这种带计时器的置灰操作行，才允许先选牌再等“出牌”转为可用。
        func clock(x: CGFloat, y: CGFloat, radius: CGFloat) -> Bool {
            guard let p = canvas.data?.assumingMemoryBound(to: UInt8.self),
                (0.02...0.095).contains(radius / CGFloat(height))
            else { return false }
            let cx = x * CGFloat(width)
            let cy = y * CGFloat(height) - CGFloat(top)
            func ring(_ factor: CGFloat) -> Int {
                var n = 0
                for i in 0..<32 {
                    let a = CGFloat(i) * .pi / 16
                    let u = Int(cx + cos(a) * radius * factor)
                    let v = Int(cy + sin(a) * radius * factor)
                    guard u >= 0, u < width, v >= 0, v < rows else { continue }
                    let q = (v * width + u) * 4
                    let r = Int(p[q])
                    let g = Int(p[q + 1])
                    let b = Int(p[q + 2])
                    if r > 158 && r - b > 73 && r - g > 12 && g - b > 6 { n += 1 }
                }
                return n
            }
            guard ring(0.72) >= 18 && ring(1.40) <= 13 else { return false }
            // 橙色“提示”键的圆角也能通过内外圈检查。表盘中心必须有纵向连续分布的亮字，
            // 不能把按钮的纯色留白当成红灯，抢在引擎返回前过牌。
            var strokes = 0
            for row in -5...5 {
                let v = Int(cy + CGFloat(row) * radius / 10)
                guard (0..<rows).contains(v) else { continue }
                for col in -8...8 {
                    let u = Int(cx + CGFloat(col) * radius / 16)
                    guard (0..<width).contains(u) else { continue }
                    let k = (v * width + u) * 4
                    if p[k] > 198 && p[k + 1] > 174 && p[k + 2] > 119 {
                        strokes += 1
                        break
                    }
                }
            }
            return strokes >= 3
        }

        // 最后几秒中心变红，白色倒计时数字常被描边遮住。只检查已通过轮廓
        // 验证的本家闹钟，不能把对家计时器、红色牌角或旁边的广告当作催促。
        func redClock(x: CGFloat, y: CGFloat, radius: CGFloat) -> Bool {
            guard let p = canvas.data?.assumingMemoryBound(to: UInt8.self) else { return false }
            var red = 0
            for row in -4...4 {
                for col in -4...4 {
                    let u = Int(x * CGFloat(width) + radius * CGFloat(col) / 8)
                    let v = Int(y * CGFloat(height) - CGFloat(top) + radius * CGFloat(row) / 8)
                    guard u >= 0, u < width, v >= 0, v < rows else { continue }
                    let k = (v * width + u) * 4
                    let r = Int(p[k])
                    let g = Int(p[k + 1])
                    let b = Int(p[k + 2])
                    // 二次投屏会把红色抬亮成橙红。用通道差分开红灯和正常的金色表盘。
                    if r > 165 && r - g > 91 && g < 136 && b < 111 { red += 1 }
                }
            }
            return red > 25
        }

        // Vision 容易把孤立的 7、2 与表盘边缘合并。只在已验证的闹钟中心读白字，
        // 按列切分一至两位数字，校验完整字高与居中位置，避免把 15 的个位单独当作 5。
        func clockNumber(x: CGFloat, y: CGFloat, radius: CGFloat) -> Int? {
            guard let p = canvas.data?.assumingMemoryBound(to: UInt8.self), radius >= 10 else { return nil }
            let u = Int(CGFloat(width) * x)
            let v = Int(CGFloat(height) * y) - top
            let dx = Int(radius * 0.70)
            let dy = Int(radius * 0.56)
            guard u - dx > 0, u + dx < width, v - dy > 0, v + dy < rows else { return nil }
            for threshold: UInt8 in [155, 135, 167] {
                func white(_ col: Int, _ row: Int) -> Bool {
                    let k = (row * width + col) * 4
                    return p[k] > 202 && p[k + 1] > 186 && p[k + 2] > threshold
                }
                var rect = CGRect.null
                var parts = [CGRect]()
                for col in (u - dx)...(u + dx) {
                    var line = CGRect.null
                    for row in (v - dy)...(v + dy) where white(col, row) {
                        line = line.union(CGRect(x: col, y: row, width: 1, height: 1))
                    }
                    if !line.isNull {
                        rect = rect.union(line)
                    } else if !rect.isNull {
                        parts.append(rect)
                        rect = .null
                    }
                }
                if !rect.isNull { parts.append(rect) }
                parts.removeAll { $0.height < radius * 0.33 }
                guard (1...2).contains(parts.count),
                    abs(parts.reduce(CGRect.null) { $0.union($1) }.midX - CGFloat(u)) < radius * 0.21,
                    parts.allSatisfy({
                        (0.58...0.97).contains($0.height / radius)
                            && (0.16...0.68).contains($0.width / radius)
                            && abs($0.midY - CGFloat(v)) < radius * 0.21
                    })
                else { continue }
                let hits = parts.map { Glyph($0, pixel: white).match(learned: Glyph.numerals) }
                guard hits.allSatisfy({ $0.1 >= 0.74 }), let number = Int(hits.map(\.0).joined()),
                    (1...30).contains(number), String(number).count == parts.count
                else { continue }
                return number
            }
            return nil
        }

        func reversedWords() -> [Word] {
            // 白字的描边和渐变会使 Vision 漏字。只在常规识别缺少关键按钮时再读一遍二值化窄带。
            guard let src = canvas.data?.assumingMemoryBound(to: UInt8.self),
                let mask = CGContext(
                    data: nil, width: width, height: rows, bitsPerComponent: 8,
                    bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
                let dst = mask.data?.assumingMemoryBound(to: UInt8.self)
            else { return [] }
            for i in 0..<(width * rows) {
                dst[i] = min(src[4 * i], src[4 * i + 1], src[4 * i + 2]) > 211 ? 0 : 255
            }
            guard let result = mask.makeImage() else { return [] }
            let region = CGRect(
                x: 0, y: CGFloat(top) / CGFloat(height), width: 1, height: CGFloat(rows) / CGFloat(height))
            return ButtonReader.words(result, region: region)
        }
    }

    private static func needRetry(_ all: [Label], layout: TableLayout) -> Bool {
        let labels = all.filter { layout != .compact || $0.y >= 0.45 }
        if labels.contains(where: {
            if case .choice = $0.action { return $0.inBand }
            return false
        }) && labels.filter(\.inBand).count >= 2 {
            return false
        }
        if labels.contains(where: { $0.inBand && ($0.isOptionalDouble || $0.text == "要不起") }) {
            return false
        }
        let offered = Set(labels.filter(\.inBand).compactMap(\.action))
        if offered.contains(.play) && (offered.contains(.pass) || labels.contains { $0.inBand && $0.isHint }) {
            return false
        }
        if offered.contains(.double(0)) && offered.contains(.double(1)) { return false }
        return !(0...3).allSatisfy { offered.contains(.bid($0)) }
    }

    // 取同一水平带内的操作，不把上下家宣告与本人这一轮的操作混在一起。
    private static func actions(_ labels: [Label], strip: Strip, output: inout Buttons, band: CGRect?) -> Set<
        Int
    > {
        let slots = labels.indices.filter {
            let label = labels[$0]
            return label.inBand && (output.layout != .compact || label.y >= 0.45)
                && (band?.contains(CGPoint(x: label.x, y: label.y)) ?? true)
        }
        var best: [Int] = []
        for i in slots {
            let seed = labels[i]
            let row = slots.filter { abs(labels[$0].y - seed.y) < min(seed.h, labels[$0].h) * 0.65 }
            let commands = row.compactMap { labels[$0].action }
            guard !commands.isEmpty else { continue }
            let unique = Set(commands)
            guard unique.count == commands.count else { continue }
            let family = Set(
                commands.map { action -> Int in
                    switch action {
                    case .choice: return 3
                    case .bid: return 0
                    case .double: return 1
                    case .pass, .play: return 2
                    }
                })
            guard family.count == 1 else { continue }
            if family.contains(3) {
                guard case .choice(let kind, _) = commands.first,
                    unique == [.choice(kind, 0), .choice(kind, 1)],
                    row.allSatisfy({ strip.active(labels[$0]) && labels[$0].y >= 0.40 })
                else { continue }
            } else if family.contains(0) {
                guard unique.contains(.bid(0)), commands.count >= 2 else { continue }
            } else if family.contains(1) {
                if row.count == 1 {
                    // 小程序新手场在亮底前只显示“加倍×2”，不加倍由计时自然结束。
                    guard seed.isOptionalDouble, strip.active(seed), (0.42...0.67).contains(seed.x),
                        strip.clock(x: seed.x - 0.14, y: seed.y, radius: CGFloat(strip.width) * 0.027)
                    else { continue }
                } else if unique != [.double(0), .double(1)] {
                    continue
                }
            } else if row.count == 1 {
                // 无牌可压牌时可能仅有一个“要不起”，自由出牌时也可能只显示“出牌”。
                guard strip.active(seed), seed.text == "要不起" || seed.action == .play else { continue }
            }
            if row.count > best.count { best = row }
        }
        output.rowEnabled = best.contains { strip.active(labels[$0]) }
        for index in best {
            let label = labels[index]
            guard let action = label.action else { continue }
            output.offered.insert(action)
            if strip.active(label) { output.targets[action] = label.word.box }
        }
        if !output.rowEnabled, output.offered == [.pass, .play],
            let left = best.map({ labels[$0] }).first(where: { $0.action == .pass }),
            let right = best.map({ labels[$0] }).first(where: { $0.action == .play }),
            left.x < right.x
        {
            // “提示”被手指或动画遮挡也可按两端按钮估计闹钟位置，不用估计值生成点击目标。
            let hintX =
                best.map({ labels[$0] }).first(where: { $0.isHint })?.x ?? (left.x + (right.x - left.x) * 0.57)
            if left.x < hintX, hintX < right.x,
                strip.clock(
                    x: (left.x + hintX) / 2, y: (left.y + right.y) / 2,
                    radius: (hintX - left.x) * CGFloat(strip.width) * 0.1)
            {
                output.rowEnabled = true
            }
        }
        let row = best.map { labels[$0] }
        output.rowWords = row.map { $0.word }
        if output.layout == .compact && !row.isEmpty {
            compactClock(row, strip: strip, output: &output)
        } else if let pass = row.first(where: { $0.action == .pass }) {
            output.forcedPass = pass.text == "要不起" && output.offered == [.pass] && output.targets[.pass] != nil
            let hint = row.first(where: { $0.isHint })
            let distance = row.first(where: { $0.action == .play }).map { ($0.x - pass.x) * 0.57 }
            let cx =
                output.forcedPass ? pass.x - 0.14 : (pass.x + (hint?.x ?? pass.x + (distance ?? 0.266))) / 2
            let radius = CGFloat(strip.width) * 0.027
            if (0.32...0.49).contains(cx), output.rowEnabled, (0.47...0.73).contains(pass.y) {
                // 仅取闹钟中心的一至两位数字。闹钟外圈有时会被 Vision 读成括号。
                let seconds = output.words.compactMap { word -> Int? in
                    guard abs(word.box.midX - cx) < 0.019, abs(word.box.midY - pass.y) < 0.027,
                        word.box.width < 0.07, word.score >= 0.30
                    else { return nil }
                    let digits = clean(word.text).trimmingCharacters(in: CharacterSet(charactersIn: "()"))
                    guard (1...2).contains(digits.count), digits.allSatisfy(\.isNumber),
                        let value = Int(digits), (1...30).contains(value)
                    else { return nil }
                    return value
                }
                // 缩放、裁切会让两个按钮的文字中点略有偏移。搜索范围不到半个
                // 闹钟半径，只校正表盘中心，实际点击仍使用原始识别出的按钮。
                for offset in [
                    CGPoint.zero, CGPoint(x: -0.22, y: 0), CGPoint(x: 0.22, y: 0),
                    CGPoint(x: 0, y: 0.18), CGPoint(x: 0, y: -0.18),
                ] {
                    let x = cx + offset.x * radius / CGFloat(strip.width)
                    let y = pass.y + offset.y * radius / CGFloat(strip.height)
                    guard strip.clock(x: x, y: y, radius: radius) else { continue }
                    output.clockVisible = true
                    output.clockUrgent = output.clockUrgent || strip.redClock(x: x, y: y, radius: radius)
                    if let value = seconds.count == 1
                        ? seconds[0] : strip.clockNumber(x: x, y: y, radius: radius)
                    {
                        output.secondsLeft = value
                        break
                    }
                }
            }
        }
        return Set(best)
    }

    // 紧凑牌桌的闹钟可能在“明牌”右侧、跟牌按钮中间或单个出牌键左侧。
    // 以文字定位再核对白字和黄红色表盘。推算坐标只用于读时间，绝不用于点击。
    private static func compactClock(_ row: [Label], strip: Strip, output: inout Buttons) {
        guard output.rowEnabled, let seed = row.first else { return }
        let pass = row.first { $0.action == .pass }
        output.forcedPass = pass?.text == "要不起" && output.offered == [.pass] && output.targets[.pass] != nil
        var centers = [CGFloat]()
        if let factor = row.first(where: { $0.action == .choice(.stake, 1) }) {
            centers.append(factor.x + 0.112)
        }
        if let pass { centers.append(pass.x + (output.forcedPass ? -0.11 : 0.11)) }
        if let play = row.first(where: { $0.action == .play }) {
            centers.append(play.x - (play.x > 0.645 ? 0.24 : 0.11))
        }
        if let low = row.map(\.x).min(), let high = row.map(\.x).max(), high > low {
            centers.append((low + high) / 2)
        }
        let radius = CGFloat(strip.width) * 0.035
        let hasStake = output.offered.contains(.choice(.stake, 1))
        for cx in centers where (0.32...0.62).contains(cx) {
            // 加倍阶段的闹钟从上方落下，中心可能比按钮低约半个半径。
            for dy: CGFloat in hasStake ? [0.5, 0.1, -0.15] : [0.1, 0, -0.13, 0.25] {
                let cy = seed.y + dy * radius / CGFloat(strip.height)
                guard strip.clock(x: cx, y: cy, radius: radius) else { continue }
                output.clockVisible = true
                output.clockBox = CGRect(x: cx, y: cy, width: 0, height: 0)
                    .insetBy(dx: -radius / CGFloat(strip.width), dy: -radius / CGFloat(strip.height))
                output.clockUrgent = output.clockUrgent || strip.redClock(x: cx, y: cy, radius: radius)
                let seconds = output.words.compactMap { w -> Int? in
                    guard abs(w.box.midX - cx) < 0.021, abs(w.box.midY - cy) < 0.035, w.box.width < 0.085,
                        let n = Int(clean(w.text)), (1...30).contains(n)
                    else { return nil }
                    return n
                }
                // 紧凑桌的“10”常被全屏 OCR 截成左边的“1”。先保留可验证的两位数，
                // 否则会在“要不起”刚出现时误报最后一秒。
                let digits = strip.clockNumber(x: cx, y: cy, radius: radius)
                let word = seconds.count == 1 ? seconds[0] : nil
                if let digits, digits >= 10, let word, word < 10 {
                    output.secondsLeft = digits
                } else {
                    output.secondsLeft = word ?? digits
                }
                if output.secondsLeft != nil { return }
            }
        }
    }

    // 这里的字框已在本帧逐块匹配。重新读取当前画面的按钮颜色与表盘，
    // 不沿用上一秒的数字、可点击标记或选牌状态。任何一个目标变化都退回全面识别。
    static func recheck(_ frame: CGImage, prior: Buttons, clock: CGRect) -> Buttons? {
        guard let strip = Strip(frame) else { return nil }
        var fresh = prior
        fresh.words.removeAll { word in
            clock.contains(CGPoint(x: word.box.midX, y: word.box.midY)) || word.box.midY > 0.615
        }
        fresh.offered.removeAll()
        fresh.targets.removeAll()
        fresh.rowEnabled = false
        fresh.clockBox = nil
        fresh.clockVisible = false
        fresh.clockUrgent = false
        fresh.secondsLeft = nil
        fresh.forcedPass = false
        fresh.score = TableScore()
        _ = actions(prior.rowWords.compactMap(Label.init), strip: strip, output: &fresh, band: nil)
        guard fresh.rowEnabled, fresh.clockVisible, !fresh.clockUrgent, fresh.offered == prior.offered,
            fresh.targets == prior.targets, fresh.forcedPass == prior.forcedPass,
            let now = fresh.clockBox, abs(now.midX - clock.midX) < 0.007,
            abs(now.midY - clock.midY) < 0.022,
            let seconds = fresh.secondsLeft, seconds >= 5, let last = prior.secondsLeft,
            seconds <= last, last - seconds <= 3
        else { return nil }
        fresh.reviewed = true
        return fresh
    }

    private static func speaker(_ label: Label, layout: TableLayout) -> Seat? {
        if layout == .compact && (0.26...0.445).contains(label.y) {
            if (0.11...0.42).contains(label.x) { return .left }
            if (0.58...0.9).contains(label.x) { return .right }
        }
        if (0.05...0.395).contains(label.y) {
            if (0.095...0.46).contains(label.x) { return .left }
            if (0.54...0.905).contains(label.x) { return .right }
        }
        // 微信小游戏把本家叫分气泡放在左下头像旁，远离中央按钮。
        // 这里只接收已被排除出按钮行的叫分结果，不能把同位置的“不出”键认作过牌。
        if case .bid = label.action, (0.485...0.70).contains(label.y),
            (0.115...0.36).contains(label.x), label.word.box.width < 0.135
        {
            return .me
        }
        if (0.365...0.685).contains(label.y), (0.36...0.64).contains(label.x) { return .me }
        return nil
    }

    private static func scaledWords(_ image: CGImage, region: CGRect, reference: CGFloat) -> [Word] {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let box = region.applying(CGAffineTransform(scaleX: w, y: h)).integral
        let width = Int(reference * region.width)
        let height = max(1, Int((box.height / box.width * CGFloat(width)).rounded()))
        guard let section = image.cropping(to: box),
            let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return [] }
        ctx.interpolationQuality = .high
        ctx.draw(section, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = ctx.makeImage() else { return [] }
        return words(scaled, region: box.applying(CGAffineTransform(scaleX: 1 / w, y: 1 / h)))
    }

    // 无标题栏投屏在结算时没有手牌和头像余量。用三列同高表头或成组的专有
    // 弹窗文案继续定位欢乐场，不能只因为出现“继续游戏”就切换到这套界面。
    private static func refineSettlement(_ image: CGImage, result: inout Buttons, profile: TableProfile) {
        let ratio = CGFloat(image.width) * 9 / (16 * CGFloat(image.height))
        guard (0.78...1.035).contains(ratio), profile.layout != .classic,
            !result.words.contains(where: { $0.box.midY < 0.12 && $0.text.uppercased().contains("JJ斗地主") })
        else { return }
        let content = min(1, ratio)
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: x, y: 1 - content + y * content, width: w, height: content * h)
        }
        let texts = result.words.map { clean($0.text) }
        func has(_ term: String) -> Bool { texts.contains { $0.contains(term) } }
        let video = has("观看视频") && has("欢乐豆") && has("暴击领豆")
        let offer = has("欢乐豆补助") && (has("领豆") || has("加赠"))
        if video { result.settlementDialog = "video" }
        else if offer { result.settlementDialog = "offer" }
        else if has("新手奖励") && has("完成再来一局") { result.settlementDialog = "task" }
        else if has("恭喜获得") && has("奖励已直接到账") { result.settlementDialog = "received" }
        guard result.score.hasColumns || result.settlementDialog != nil else { return }
        result.layout = .compact
        // 无标题栏的小窗偶尔把补助数字前的金币识别成货币符号。只复读标题下方
        // 那行低置信度的大字。保留原文，复读结果只能用于核对关闭叉号。
        if offer && has("新手特权") {
            let uncertain = result.words.filter { word in
                let rect = word.box
                return word.score < 0.40 && clean(word.text).hasPrefix("¥")
                    && (0.34...0.54).contains(rect.width) && rect.height > content * 0.14
                    && box(0.46, 0.49, 0.08, 0.13).contains(CGPoint(x: rect.midX, y: rect.midY))
            }
            if uncertain.count == 1, let word = uncertain.first {
                let text = clean(word.text)
                let digits = String(text.dropFirst())
                let region = box(0.225, 0.38, 0.55, 0.28)
                if (3...7).contains(digits.count), digits.utf8.allSatisfy({ (48...57).contains($0) }),
                    [1200, 1580].allSatisfy({ scale in
                        let line = scaledWords(image, region: region, reference: CGFloat(scale))
                        return line.count == 1 && clean(line[0].text) == digits
                    })
                {
                    result.reviewedBeanNumeral = text
                }
            }
        }
        // 弹窗本身不能证明牌局已结束。后续仍须经过结算状态和目标区域复核。
        func retry(_ expected: String, near region: CGRect) {
            let seen = result.words.filter { clean($0.text) == expected }
            guard seen.count <= 1, (seen.first?.score ?? 0) < 0.45 else { return }
            for size: CGFloat in [1720, 2150] {
                let words = scaledWords(image, region: region, reference: size)
                let valid = words.filter { clean($0.text) == expected && $0.score >= 0.45 }
                if valid.count == 1, let word = valid.first {
                    result.words.removeAll { clean($0.text) == expected && $0.box.intersects(region) }
                    result.words.append(word)
                    return
                }
            }
        }
        if video { retry("放弃", near: box(0.272, 0.64, 0.134, 0.139)) }
        if result.score.hasColumns && has("玩热门") {
            retry("继续游戏", near: box(0.50, 0.795, 0.25, 0.18))
        }
        // 小窗常把倍数旁的问号合进数字，标题栏高度也会改变各行间隔。保留原始
        // 表头与胜负文字，单独放大三行数字。两次读数经同一套收支核对且一致才采信。
        let field = box(0.35, 0.53, 0.475, 0.254)
        let own = box(0.648, 0.53, 0.106, 0.084)
        if result.score.hasColumns, result.score.change == nil, result.settlementDialog == nil,
            result.words.contains(where: { own.contains(CGPoint(x: $0.box.midX, y: $0.box.midY))
                && $0.text.contains(where: \.isNumber) })
        {
            let outer = result.words.filter { !field.contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) }
            func reread(_ scale: CGFloat) -> TableScore {
                let numbers = scaledWords(image, region: field, reference: scale)
                return TableScore.read(outer + numbers, layout: .compact)
            }
            let value = reread(1840)
            if value.change != nil, value == reread(2220) { result.score = value }
        }
    }

    static func read(
        _ image: CGImage, profile: TableProfile = TableProfile(), originalWords: [Word]? = nil,
        band: CGRect? = nil
    ) -> Buttons {
        var result = Buttons()
        guard image.width >= 200, image.height >= 120, image.width <= 4096, image.height <= 4096 else {
            return result
        }
        result.words = originalWords ?? words(image)
        result.layout = profile.layout == .auto ? TableProfile.detect(words: result.words) : profile.layout
        result.rules = profile.rules
        result.score = TableScore.read(result.words, layout: result.layout)
        result.settlement = result.score.hasColumns || settlement(result.words)
        if result.settlement || result.words.contains(where: {
            $0.text.contains("领豆") || $0.text.contains("奖励") || $0.text.contains("欢乐豆补助")
        }) {
            refineSettlement(image, result: &result, profile: profile)
        }
        let isCompact = result.layout == .compact
        // 消耗道具的选项必须唯一且与两个普通选项同排。弹窗里的“超级加倍”仍阻止输入。
        let boost = result.words.filter { clean($0.text) == "超级加倍" && (0.20...0.79).contains($0.box.midY) }
        if isCompact, boost.count == 1, let item = boost.first, item.box.width < 0.23,
            result.words.contains(where: { clean($0.text) == "不加倍" && abs($0.box.midY - item.box.midY) < 0.027 }
            ),
            !result.words.contains(where: { clean($0.text) == "加倍" && abs($0.box.midY - item.box.midY) < 0.027 }
            )
        {
            // 飞入的地主帽可能被并到“加倍”后面。缩放重读整行，绝不截取长文本的前两个字。
            let region = CGRect(x: 0.165, y: 0.448, width: 0.68, height: 0.19)
            let reread = scaledWords(image, region: region, reference: 1280)
            if !hasBlockingPrompt(reread, allowOptionalBoost: true),
                reread.contains(where: { clean($0.text) == "超级加倍" && abs($0.box.midX - item.box.midX) < 0.025 }
                ),
                reread.contains(where: { clean($0.text) == "不加倍" && abs($0.box.midY - item.box.midY) < 0.027 })
            {
                result.words += reread.filter { clean($0.text) == "加倍" && $0.score >= 0.5 }
            }
        }
        let allowBoost =
            isCompact && boost.count == 1
            && boost.allSatisfy { item in
                let box = item.box
                guard (0.45...0.73).contains(box.midY) else { return false }
                let adjacent = result.words.filter { abs($0.box.midY - box.midY) < 0.027 }
                let regular = adjacent.filter { clean($0.text) == "加倍" && !$0.box.intersects(box) }
                let negative = adjacent.filter { clean($0.text) == "不加倍" && !$0.box.intersects(box) }
                return regular.count == 1 && negative.count == 1 && !regular[0].box.intersects(negative[0].box)
            }
        let modal = hasBlockingPrompt(result.words, allowOptionalBoost: allowBoost)
        result.blocked = modal && !result.managed
        if result.managed && !result.settlement {
            result.cancelManaged = managedButton(image, words: result.words)
        }
        guard !result.settlement, !modal, let strip = Strip(image) else {
            return result
        }
        var labels = result.words.compactMap(Label.init)
        func addLabels(_ local: [Word]) {
            for label in local.compactMap(Label.init) where label.inBand {
                guard
                    !labels.contains(where: {
                        abs($0.x - label.x) < 0.044 && abs($0.y - label.y) < 0.025
                    })
                else { continue }
                labels.append(label)
            }
        }
        if let band, band.width > 0.12, band.height > 0.04 {
            let row = scaledWords(image, region: band, reference: 1660)
            if hasBlockingPrompt(row, allowOptionalBoost: allowBoost) {
                result.blocked = true
                return result
            }
            addLabels(row)
        }
        // 紧凑桌首出会把“明牌”和“出牌”放在闹钟两侧，也可能只有右侧的出牌。
        // 已在领出位置读到完整文字和实体闹钟时，不必因为没有“不出”额外做三次 OCR。
        let hasLead = isCompact && labels.contains { label in
            label.inBand && label.action == .play && (0.515...0.635).contains(label.x)
                && (0.45...0.63).contains(label.y) && strip.active(label)
                && strip.clock(x: label.x - 0.11, y: label.y + 0.006, radius: CGFloat(strip.width) * 0.035)
        }
        if !hasLead && needRetry(labels, layout: result.layout) {
            // 动画文字、牌面和按钮连成一行时，全图 OCR 容易漏掉绿色出牌键。
            // 仅在出现同组文字或本家倒计时时，单独按统一尺度读取操作带。
            if labels.contains(where: { $0.inBand })
                || strip.clock(x: 0.40, y: 0.62, radius: CGFloat(strip.width) * 0.027)
            {
                if isCompact {
                    let region = CGRect(x: 0.165, y: 0.448, width: 0.68, height: 0.19)
                    let group = scaledWords(image, region: region, reference: 1670)
                    if hasBlockingPrompt(group, allowOptionalBoost: allowBoost) {
                        result.blocked = true
                        return result
                    }
                    addLabels(group)
                }
                if needRetry(labels, layout: result.layout) {
                    let local = scaledWords(
                        image, region: CGRect(x: 0.08, y: 0.36, width: 0.84, height: 0.38), reference: 1600)
                    if hasBlockingPrompt(local, allowOptionalBoost: allowBoost) {
                        result.blocked = true
                        return result
                    }
                    addLabels(local)
                }
                // 单个汉字的检测率不稳定。保留同一行的按钮作为上下文，再按较紧的区域重读。
                if labels.contains(where: { $0.inBand && ($0.action == .pass || $0.isHint) }),
                    !labels.contains(where: { $0.inBand && $0.action == .play })
                {
                    let band = CGRect(x: 0.12, y: 0.43, width: 0.76, height: 0.29)
                    let narrow = scaledWords(image, region: band, reference: 1280)
                    if hasBlockingPrompt(narrow) { return result }
                    addLabels(narrow)
                    // 小窗的绿色描边有时与白字粘连。只在“不出”和“提示”同排时换尺度复读，
                    // 仍须读出完整的“出牌”，不能直接根据另两个按钮推算点击位置。
                    if !labels.contains(where: { $0.inBand && $0.action == .play }),
                        let hint = labels.first(where: { $0.inBand && $0.isHint }),
                        labels.contains(where: {
                            $0.inBand && $0.action == .pass && $0.x < hint.x && abs($0.y - hint.y) < 0.025
                        })
                    {
                        let retry = scaledWords(image, region: band, reference: 1180)
                        if hasBlockingPrompt(retry) { return result }
                        addLabels(
                            retry.filter {
                                clean($0.text) == "出牌" && $0.box.midX > hint.x
                                    && abs($0.box.midY - hint.y) < 0.025
                            })
                    }
                }
            }
            if needRetry(labels, layout: result.layout) { addLabels(strip.reversedWords()) }
        }
        // 跟牌行的“提示”和“出牌”可能先被看见，“不出”却粘在倒计时上。
        // 只用右侧按钮和真实表盘缩小复读区域，点击位置必须来自本帧实读的独立文字。
        if isCompact,
            let play = labels.first(where: { $0.inBand && $0.action == .play &&
                (0.645...0.784).contains($0.x) && (0.455...0.675).contains($0.y) }),
            !labels.contains(where: { $0.action == .pass && $0.inBand && abs($0.y - play.y) < 0.034 }),
            strip.clock(x: play.x - 0.24, y: play.y + 0.006, radius: CGFloat(strip.width) * 0.035)
        {
            // 字框位置的小数抖动会改变缩放后的描边。先把搜索窗对齐到半个百分点，
            // 如果置信度低，须有第二种缩放读出同一位置的同一文字。
            let region = CGRect(x: ((play.x - 0.43) * 200).rounded() / 200,
                                y: ((play.y - 0.084) * 200).rounded() / 200, width: 0.17, height: 0.17)
            var weak: Label?
            for scale: CGFloat in [1640, 2180, 1360] {
                let buttons = scaledWords(image, region: region, reference: scale)
                if hasBlockingPrompt(buttons) { result.blocked = true; return result }
                let candidates = buttons.compactMap(Label.init).filter {
                    $0.inBand && $0.action == .pass && $0.text != "要不起" && $0.word.score >= 0.29
                        && abs(play.x - $0.x - 0.347) < 0.03 && abs($0.y - play.y) < play.h * 0.55
                        && strip.active($0)
                }
                guard candidates.count == 1, let item = candidates.first else { continue }
                if item.word.score >= 0.45 || (weak?.text == item.text &&
                    abs((weak?.x ?? 0) - item.x) < 0.007 && abs((weak?.y ?? 0) - item.y) < 0.009)
                {
                    labels.append(item)
                    break
                }
                weak = item
            }
        }
        let callRow = labels.first { $0.action == .choice(.call, 1) && $0.inBand && $0.y >= 0.40 }
        let parallel = isCompact || profile.rules == .contest
        let scores =
            profile.rules == .score
            || labels.contains { label in
                if case .bid(let n) = label.action { return n > 0 }
                return false
            }
        for i in labels.indices {
            let l = labels[i]
            if l.action == .bid(0), let callRow, abs(l.y - callRow.y) < 0.036 {
                labels[i].action = .choice(.call, 0)
            }
            if case .double(let n) = l.action, parallel && !l.isOptionalDouble {
                labels[i].action = .choice(.stake, n)
            }
        }
        let buttons = actions(labels, strip: strip, output: &result, band: band)
        // 宣告跟按钮分开，特别是出牌以后长期停留在角落的超级加倍徽章。
        if isCompact
            && result.words.contains(where: {
                clean($0.text) == "超级加倍" && $0.box.midY > 0.83 && $0.box.midX < 0.35
            })
        {
            result.declarations.append(Declaration(seat: .me, choice: .stake, value: 2))
        }
        for (index, label) in labels.enumerated() where !buttons.contains(index) {
            // JJ 会在没有跟牌时由客户端直接过牌，气泡短暂出现在左下头像旁。
            // 只接收没有操作行、没有提示/出牌文字且尺寸小的气泡，避免把灰色按钮记成主动过牌。
            if label.action == .pass, label.word.score >= 0.5, (0.49...0.69).contains(label.y),
                (0.12...0.33).contains(label.x), label.word.box.width < 0.095,
                result.offered.isEmpty, !result.rowEnabled, !strip.active(label),
                !labels.contains(where: { $0.inBand && ($0.action == .play || $0.isHint) })
            {
                result.passes.insert(.me)
                continue
            }
            guard let action = label.action, let seat = speaker(label, layout: result.layout) else { continue }
            if seat == .me && label.inBand && strip.active(label) {
                // 蓝色桌布也有高饱和度，只有中央独立宣告并且没有其他操作行才算动作。
                guard isCompact, result.offered.isEmpty, abs(label.x - 0.5) < 0.086,
                    (0.48...0.67).contains(label.y)
                else { continue }
            }
            switch action {
            case .choice(let kind, let v):
                result.declarations.append(Declaration(seat: seat, choice: kind, value: v))
            case .bid(let value):
                if value == 0 && !scores && (profile.rules == .contest || isCompact) {
                    result.declarations.append(Declaration(seat: seat, choice: .call, value: 0))
                } else {
                    result.bids[seat] = value
                }
            case .double(let value): result.doubles[seat] = value
            case .pass: result.passes.insert(seat)
            case .play: break
            }
        }
        return result
    }
}
