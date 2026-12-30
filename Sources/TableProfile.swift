import CoreGraphics
import Foundation

// 牌桌布局与叫牌规则独立。客户端名称只作线索，布局还能从操作行、余牌框和手牌高度辨认。
enum TableLayout: String, Codable, CaseIterable, Identifiable {
    case auto, classic, compact
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "自动识别"
        case .classic: return "上方余牌 · JJ 风格"
        case .compact: return "头像侧余牌 · 欢乐风格"
        }
    }
}

enum RuleChoice: String, Codable, CaseIterable, Identifiable {
    case auto, score, contest, play, unshuffled, singleWild
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "按牌桌识别"
        case .score: return "三人叫分"
        case .contest: return "三人叫抢"
        case .play: return "只接管出牌"
        case .unshuffled: return "三人不洗牌"
        case .singleWild: return "三人单癞子 · 牌型参考"
        }
    }
}

struct TableProfile: Codable, Equatable {
    var layout = TableLayout.auto
    var rules = RuleChoice.auto

    // 带框的两个白字余量通常在左右头像内侧。按镜像、字高、同时出现的操作行定位。
    static func detect(words: [Word]) -> TableLayout {
        let names = words.filter { $0.box.midY < 0.12 }.map { compact($0.text) }
        if names.contains(where: { $0.contains("欢乐斗地主") }) { return .compact }
        if names.contains(where: { $0.uppercased().contains("JJ斗地主") }) { return .classic }
        let numbers = words.filter { w in
            guard let n = Int(compact(w.text)), (0...20).contains(n) else { return false }
            return (0.39...0.55).contains(w.box.midY) && abs(w.box.midX - 0.5) > 0.31 && w.box.height < 0.063
        }
        if numbers.contains(where: { l in
            l.box.midX < 0.2
                && numbers.contains { r in
                    abs(r.box.midX + l.box.midX - 1) < 0.018 && abs(r.box.midY - l.box.midY) < 0.017
                }
        }) {
            return .compact
        }
        if words.contains(where: { w in
            let label = compact(w.text)
            return label.contains("经典新手场") || (w.box.midY > 0.45 && label == "超级加倍")
                || (w.box.midY < 0.67 && ["叫地主", "抢地主", "不抢", "明牌"].contains(label))
        }) {
            return .compact
        }
        return .classic
    }

    static func compact(_ text: String) -> String {
        text.applyingTransform(.fullwidthToHalfwidth, reverse: false)?.filter { !$0.isWhitespace } ?? text
    }

    static func unsupported(_ words: [Word]) -> String? {
        let modes = [
            ("天地癞", "天地癞子"), ("癞子", "癞子"), ("赖子", "赖子"), ("二人斗地主", "二人斗地主"), ("两人斗地主", "二人斗地主"),
            ("四人斗地主", "四人斗地主"), ("双副牌", "双副牌"), ("两副牌", "双副牌"), ("多副牌", "多副牌"), ("残局", "残局"), ("二人场", "二人场"),
            ("四人场", "四人场"),
        ]
        for w in words {
            let t = compact(w.text)
            // 头像旁的昵称有时含“残局”等字样。只让场次标题和桌面提示锁定整局。
            if (0.22...0.83).contains(w.box.midY), abs(w.box.midX - 0.5) > 0.345,
                !t.contains("斗地主"), !t.hasSuffix("场"), !t.hasSuffix("模式")
            {
                continue
            }
            if let pair = modes.first(where: { t.contains($0.0) }) { return pair.1 }
            if t.hasPrefix("第") && t.hasSuffix("关") { return "闯关" }
        }
        return nil
    }
}

// 叫抢每次只有两个选择，不将“抢地主”入账为三分。同步加倍与按座次加倍也单独处理。
enum TableChoice: String, Codable, Equatable, Hashable {
    case call, rob, stake
    var title: String {
        switch self {
        case .call: return "叫地主"
        case .rob: return "抢地主"
        case .stake: return "同时加倍"
        }
    }
    func label(_ value: Int) -> String {
        switch self {
        case .call: return value == 0 ? "不叫" : "叫地主"
        case .rob: return value == 0 ? "不抢" : "抢地主"
        case .stake: return value == 0 ? "不加倍" : value == 1 ? "加倍" : "超级加倍"
        }
    }
}
struct Declaration: Codable, Equatable {
    let seat: Seat
    let choice: TableChoice
    let value: Int
    var text: String { choice.label(value) }
}

// 所有识别器在牌桌内使用归一化坐标。展示、采样、投递时统一映射回原始共享窗口。
// 黑边裁切不会修改屏幕授权范围，也不会将原始图像替换成可供点击的缓存截图。
struct TableSpace: Equatable {
    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    var frame = unit
    func image(_ source: CGImage) -> CGImage? {
        guard frame != Self.unit else { return source }
        let box = frame.applying(CGAffineTransform(scaleX: CGFloat(source.width), y: CGFloat(source.height)))
        return source.cropping(
            to: CGRect(
                x: box.minX.rounded(), y: box.minY.rounded(), width: box.width.rounded(),
                height: box.height.rounded()))
    }
    func outside(_ rect: CGRect) -> CGRect {
        CGRect(
            x: frame.minX + rect.minX * frame.width, y: frame.minY + rect.minY * frame.height,
            width: rect.width * frame.width, height: rect.height * frame.height)
    }
    func inside(_ rect: CGRect) -> CGRect {
        CGRect(
            x: (rect.minX - frame.minX) / frame.width, y: (rect.minY - frame.minY) / frame.height,
            width: rect.width / frame.width, height: rect.height / frame.height)
    }
    func outside(_ p: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + p.x * frame.width, y: frame.minY + p.y * frame.height)
    }

    static func find(_ frame: CGImage, manual: CGRect?) -> TableSpace {
        let width = CGFloat(frame.width)
        let height = CGFloat(frame.height)
        guard width >= 200, height >= 120 else { return TableSpace() }
        func rect(_ roi: CGRect) -> TableSpace {
            let box = roi.intersection(unit).applying(CGAffineTransform(scaleX: width, y: height)).integral
                .intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard !box.isEmpty, box.width >= 200, box.height >= 120 else { return TableSpace() }
            return TableSpace(frame: box.applying(CGAffineTransform(scaleX: 1 / width, y: 1 / height)))
        }
        if let manual { return rect(manual) }
        let w = 288
        let h = 180
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let data = ctx.data?.assumingMemoryBound(to: UInt8.self)
        else { return TableSpace() }
        defer { withExtendedLifetime(ctx) {} }
        ctx.interpolationQuality = .low
        ctx.draw(frame, in: CGRect(x: 0, y: 0, width: w, height: h))
        func black(_ x: Int, _ y: Int) -> Bool {
            let k = 4 * (y * w + x)
            let a = max(data[k], data[k + 1], data[k + 2])
            let b = min(data[k], data[k + 1], data[k + 2])
            return a < 36 && a - b < 18
        }
        // 同一条边至少 97% 为深灰或黑色才可能是投屏留边。彩色场景及单边遮挡不自动裁。
        func edge(_ length: Int, _ forward: Bool, _ stripe: (Int) -> Bool) -> Int {
            for n in 0..<(length * 2 / 5) where !stripe(forward ? n : length - 1 - n) { return n }
            return 0
        }
        func column(_ x: Int) -> Bool {
            var misses = 0
            for y in (h / 9)..<(h - h / 13) where !black(x, y) {
                misses += 1
                if misses > 3 { return false }
            }
            return true
        }
        var l = edge(w, true, column)
        var r = edge(w, false, column)
        if min(l, r) < w / 45 || abs(l - r) > max(4, (l + r) / 5) {
            l = 0
            r = 0
        }
        func row(_ y: Int) -> Bool {
            var misses = 0
            for x in l..<(w - r) where !black(x, y) {
                misses += 1
                if misses > max(2, (w - l - r) / 40) { return false }
            }
            return true
        }
        var t = edge(h, true, row)
        var b = edge(h, false, row)
        if min(t, b) < h / 45 || abs(t - b) > max(4, (t + b) / 5) {
            t = 0
            b = 0
        }
        guard l + r + t + b > 0 else { return TableSpace() }
        let region = CGRect(
            x: CGFloat(l) / CGFloat(w), y: CGFloat(t) / CGFloat(h),
            width: CGFloat(w - l - r) / CGFloat(w), height: CGFloat(h - t - b) / CGFloat(h))
        guard (1.21...2.42).contains(region.width * width / (region.height * height)) else {
            return TableSpace()
        }
        return rect(region)
    }
}

extension RankHit {
    func positioned(_ rect: CGRect) -> RankHit {
        RankHit(rank: rank, box: rect, red: red, sample: sample, score: score, verifiedJoker: verifiedJoker)
    }
}

// 布局只保留用户命名的规则和相对区域，不保存游戏画面、进程名、窗口编号或点击权限。
struct TablePreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var profile: TableProfile
    var areas: [String: CGRect]
    var valid: Bool {
        guard !name.isEmpty, name.count <= 32, areas.count <= 9 else { return false }
        return areas.allSatisfy { key, rect in
            ["board", "hand", "left", "right", "me", "bottom", "leftCount", "rightCount", "controls"].contains(
                key) && !rect.isNull && !rect.isEmpty
                && TableSpace.unit.insetBy(dx: -0.00001, dy: -0.00001).contains(rect)
        }
    }
}
