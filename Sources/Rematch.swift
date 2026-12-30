import Foundation
import CoreGraphics

// 续盘只保存用户圈选的小图和相对位置。捕获帧、窗口号、开关不跨连线保存。
struct RematchTarget: Codable, Equatable, Identifiable {
    let id: UUID
    let rect: CGRect
    var point: CGPoint
    let aspect: CGFloat
    let sample: Data
    let label: String?
    static let width = 48, height = 20

    static func allowed(_ point: CGPoint) -> Bool {
        (0.02...0.98).contains(point.x) && (0.06...0.97).contains(point.y)
    }
    var valid: Bool {
        TableSpace.unit.contains(rect) && (0.015...0.55).contains(rect.width)
            && (0.012...0.32).contains(rect.height) && (0.3...4.5).contains(aspect)
            && Self.allowed(point) && sample.count == Self.width * Self.height * 4
            && Self.distinct(sample)
    }

    private static func patch(_ frame: CGImage, rect: CGRect) -> Data? {
        let box = rect.applying(CGAffineTransform(scaleX: CGFloat(frame.width), y: CGFloat(frame.height)))
        guard TableSpace.unit.contains(rect), box.width >= 12, box.height >= 9,
            let image = frame.cropping(to: box.integral),
            let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let buf = ctx.data else { return nil }
        return Data(bytes: buf, count: width * height * 4)
    }

    private static func distinct(_ data: Data) -> Bool {
        // 纯色按钮边缘、空白牌桌和加载背景没有可区分的笔画。
        let raw = [UInt8](data)
        var edges = 0, rows = 0
        for y in 0..<height {
            var changes = 0
            for x in 1..<width {
                let k = (y * width + x) * 4
                if abs(Int(raw[k + 1]) - Int(raw[k - 3])) > 22 { changes += 1 }
            }
            edges += changes
            if changes >= 3 { rows += 1 }
        }
        return edges >= 38 && rows >= 5
    }

    static func record(image: CGImage, rect: CGRect, words: [Word]) -> RematchTarget? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        guard allowed(center), let data = patch(image, rect: rect),
            !RematchReader.unsafe(words, near: rect)
        else { return nil }
        let labels = words.filter { rect.contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) }
        let title = labels.compactMap { item -> String? in
            let text = TableProfile.compact(item.text)
            return RematchReader.names.contains(text) ? text : nil
        }.first
        let target = RematchTarget(id: UUID(), rect: rect, point: center,
            aspect: CGFloat(image.width) / CGFloat(image.height), sample: data, label: title)
        return target.valid ? target : nil
    }

    private func similarity(_ data: Data) -> Double {
        // 颜色接近只能作为初筛。逐块检查差异，避免把同色同尺寸的其他入口当成续盘。
        let a = [UInt8](sample), b = [UInt8](data)
        guard a.count == b.count else { return 0 }
        var block = [Int](repeating: 0, count: 8 * 4)
        var total = 0, changed = 0, sum = 0, square = 0
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                let i = (y * Self.width + x) * 4
                let r = abs(Int(a[i]) - Int(b[i]))
                let g = abs(Int(a[i+1]) - Int(b[i+1]))
                let z = abs(Int(a[i+2]) - Int(b[i+2]))
                let diff = max(r, g, z)
                if diff > 46 { changed += 1 }
                block[(y / 5) * 8 + x / 6] += diff
                total += r + g + z
                let v = Int(b[i+1])
                sum += v; square += v * v
            }
        }
        let n = Self.width * Self.height
        guard total < n * 30, changed <= n / 14, (block.max() ?? 0) < 1260,
            square * n - sum * sum > n * n * 60
        else { return 0 }
        return 1 - Double(total) / Double(n * 3 * 255)
    }

    func find(_ image: CGImage, words: [Word], index: Int) -> RematchHit? {
        let ratio = CGFloat(image.width) / CGFloat(image.height)
        guard valid, abs(log(ratio / aspect)) < 0.13 else { return nil }
        let titles = words.filter { label != nil && TableProfile.compact($0.text) == label }
        if titles.count > 1 { return nil }
        var positions = [CGPoint(x: rect.midX, y: rect.midY)]
        if let anchor = titles.first {
            positions.append(CGPoint(x: anchor.box.midX, y: anchor.box.midY))
        }
        var best: (Double, RematchHit)?
        for p in positions {
            for dx in [0, -0.006, 0.006, -0.017, 0.017] as [CGFloat] {
                for dy in [0, -0.009, 0.009, -0.024, 0.024] as [CGFloat] {
                    let moveX = p.x - rect.midX + dx, moveY = p.y - rect.midY + dy
                    let area = rect.offsetBy(dx: moveX, dy: moveY)
                    let click = CGPoint(x: point.x + moveX, y: point.y + moveY)
                    guard Self.allowed(click), let piece = Self.patch(image, rect: area) else { continue }
                    let score = similarity(piece)
                    guard score > (best?.0 ?? 0), !RematchReader.unsafe(words, near: area),
                        !RematchReader.unsafe(words, near: CGRect(origin: click, size: .zero).insetBy(dx: -0.025, dy: -0.022))
                    else { continue }
                    let match = RematchHit(index: index, name: label ?? "目标 \(index + 1)", point: click, rect: area)
                    if score > 0.995 { return match }
                    best = (score, match)
                }
            }
        }
        return best?.1
    }
}

struct RematchPlan: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = "自动识别"
    var targets = [RematchTarget]()
    var ordered = false
    var delivery: InputRoute?
    var limit = 0
    var delayMS = 850
    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 30
            && (0...50).contains(limit) && (350...3000).contains(delayMS)
            && targets.count <= 6 && targets.allSatisfy(\.valid)
            && Set(targets.map(\.id)).count == targets.count
    }
}

struct RematchHit: Equatable {
    let index: Int
    let name: String
    let point: CGPoint
    let rect: CGRect
}

enum RematchReader {
    static let names: Set<String> = ["继续游戏", "再来一局", "再來一局", "再玩一局", "下一局", "再来一盘", "下一盘", "继续对局"]
    private static let danger = [
        "超级加倍", "加倍卡", "充值", "购买", "支付", "开通", "付费", "报名", "广告", "观看视频", "确认消费", "确认扣除", "消费",
        "领取", "加倍领奖", "换桌", "首充", "礼包", "道具", "复活", "下载", "换场", "升级场", "挑战更高", "闯关",
        "托管", "确认兑换", "钻石", "¥", "￥", "元购买", "玩热门", "立即使用", "免费使用", "分享", "去商城"
    ]
    static func unsafe(_ words: [Word], near region: CGRect) -> Bool {
        words.contains { word in
            guard region.intersects(word.box) else { return false }
            let title = TableProfile.compact(word.text)
            return danger.contains(where: title.contains)
        }
    }

    static func hits(plan: RematchPlan, frame: CGImage, scene: Scene) -> [RematchHit] {
        let e = scene.facts, words = scene.buttons.words, space = scene.space
        guard !scene.previewOnly, !scene.buttons.blocked, !e.managed, !e.myControls, !e.dragging,
            e.unsupportedMode == nil, !scene.buttons.clockVisible,
            !unsafe(words, near: space.outside(CGRect(x: 0.21, y: 0.23, width: 0.58, height: 0.60)))
        else { return [] }
        if !plan.targets.isEmpty {
            return plan.targets.enumerated().compactMap { i, target in target.find(frame, words: words, index: i) }
        }
        // 自动模式只接受结算区内单个完整文字；不能点击相邻的热门玩法或由坐标推测按钮。
        guard e.settlement else { return [] }
        let found = words.compactMap { word -> RematchHit? in
            let rect = space.inside(word.box)
            let title = TableProfile.compact(word.text)
            guard names.contains(title), word.score >= 0.45, (0.16...0.84).contains(rect.midX),
                (0.52...0.95).contains(rect.midY), (0.042...0.27).contains(rect.width),
                (0.017...0.105).contains(rect.height),
                !unsafe(words, near: word.box.insetBy(dx: -0.032, dy: -0.018))
            else { return nil }
            return RematchHit(index: 0, name: title, point: CGPoint(x: word.box.midX, y: word.box.midY), rect: word.box)
        }
        return found.count == 1 ? found : []
    }
}

// 识别出目标、投递点击、进入下一局是三件事。只有最后一步占用续盘次数。
struct RematchSession {
    private(set) var enabled = false
    private(set) var started = 0
    private(set) var message = ""
    private(set) var pending = false
    private var fired = Set<Int>()
    private var lastFrame: TimeInterval = 0
    private var lastClick: TimeInterval?
    private var eligibleAfter: TimeInterval = 0
    private var began: TimeInterval?
    private var proof: RematchHit?
    private var proofSince: TimeInterval = 0
    private var proofTime: TimeInterval = 0
    private var blockedRound = false

    mutating func arm(at time: TimeInterval) {
        guard !enabled else { return }
        enabled = true
        started = 0
        eligibleAfter = time
        discardEvidence()
        message = blockedRound ? "本轮已点过，等待新局" : "已开启，等待结算"
    }
    mutating func stop(_ reason: String = "") {
        if pending || !fired.isEmpty { blockedRound = true }
        enabled = false
        pending = false
        discardEvidence()
        message = reason
    }
    mutating func discardEvidence() {
        proof = nil
        proofTime = 0
    }
    mutating func newDeal(plan: RematchPlan, at time: TimeInterval) -> Bool {
        let accepted = enabled && pending && time > (lastClick ?? time) && time - (began ?? time) <= 30
        discardEvidence()
        blockedRound = false
        fired.removeAll()
        pending = false
        began = nil
        lastClick = nil
        if accepted {
            started += 1
            if plan.limit > 0 && started >= plan.limit {
                stop("已续 \(started) 局，达到上限")
            } else {
                message = "已续 \(started) 局，等待本局结算"
            }
        } else if enabled {
            message = "已识别新局，等待结算"
        }
        return accepted
    }

    mutating func candidate(_ hits: [RematchHit], plan: RematchPlan,
                            captured: TimeInterval, now: TimeInterval) -> RematchHit? {
        guard enabled, !blockedRound, plan.valid else { return nil }
        guard captured > lastFrame, captured > eligibleAfter, captured <= now, now - captured < 1.1 else {
            discardEvidence()
            return nil
        }
        lastFrame = captured
        if let began, now - began > 30 {
            // 只停止本轮后续操作。迟迟未见新发牌，不算一次成功续盘。
            blockedRound = true
            pending = false
            message = "未确认新局，本轮不再点击"
            return nil
        }
        guard fired.count < max(1, plan.targets.count) else { return nil }
        // 步骤切换必须看到上一个目标消失。按钮不动时不能因另一个编号命中而连点。
        if hits.contains(where: { fired.contains($0.index) }) {
            discardEvidence()
            return nil
        }
        let matches = hits.filter { hit in
            !fired.contains(hit.index) && (!plan.ordered || hit.index == fired.count)
        }
        guard let hit = matches.first, matches.count == 1 || plan.ordered else {
            discardEvidence()
            if !pending { message = matches.isEmpty ? "等待识别续盘按钮" : "多个目标同时出现，已等待" }
            return nil
        }
        let same = proof.map {
            $0.name == hit.name && $0.index == hit.index
                && abs($0.point.x - hit.point.x) < 0.009 && abs($0.point.y - hit.point.y) < 0.012
                && abs($0.rect.width - hit.rect.width) < 0.02
        } ?? false
        if !same || captured - proofTime > 1.8 {
            proof = hit
            proofTime = captured
            proofSince = captured
            message = "正在复核「\(hit.name)」"
            return nil
        }
        proofTime = captured
        let delay = Double(plan.delayMS) / 1000
        guard captured - proofSince >= 0.12, now - proofSince >= delay,
            captured - (lastClick ?? 0) >= delay
        else { return nil }
        return hit
    }
    mutating func posted(_ hit: RematchHit, at time: TimeInterval) {
        if began == nil { began = time }
        pending = true
        fired.insert(hit.index)
        lastClick = time
        eligibleAfter = time
        message = "已点「\(hit.name)」，等待新局"
        discardEvidence()
    }
}
