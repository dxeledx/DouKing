import Foundation
import CoreGraphics

// 入口和可选弹窗步骤都属于保存的方案。文字规则、截图目标或欢乐步骤被移除后，
// 不从其他方案临时补回。一个结算周期最多选一个进入下局的入口。
enum HappyAction: String, CaseIterable, Codable, Identifiable {
    case swap, again, skipVideo, closeOffer, beginner, received
    var id: String { rawValue }
    var entry: Bool { self == .swap || self == .again }
    var name: String {
        switch self {
        case .swap: return "换桌"
        case .again: return "继续游戏"
        case .skipVideo: return "放弃视频返豆"
        case .closeOffer: return "关闭欢乐豆补助"
        case .beginner: return "领取「再来一局」新手奖励"
        case .received: return "关闭奖励到账提示"
        }
    }
    var note: String {
        switch self {
        case .swap: return "核对结算表和顶部换桌图案。"
        case .again: return "只点清晰可用的“继续游戏”，避开热门玩法。"
        case .skipVideo: return "仅点视频返豆弹窗中的“放弃”，不播放视频。"
        case .closeOffer: return "只点已确认的补助弹窗右上角白色叉号。"
        case .beginner: return "仅匹配完成“再来一局”任务的免费奖励，不处理充值、广告或加倍领奖。"
        case .received: return "只在已看到奖励直接到账说明时点“确定”。"
        }
    }
}

struct RematchScan {
    var hits: [RematchHit] = []
    var message: String?
}

enum HappyRematch {
    // 取 16:9 内容区，排除 Mac 顶栏。用读出的文字中心或图标特征核对每个点，
    // 宽高比不符合时不沿用固定坐标。所有返回点都还要经过窗口级复检。
    private struct Board {
        let image: CGImage
        let space: TableSpace
        let words: [Word]
        let top: CGFloat
        let fraction: CGFloat
        init?(_ image: CGImage, scene: Scene) {
            let area = scene.space.frame
            let h = CGFloat(image.width) * area.width * 9 / 16 / (CGFloat(image.height) * area.height)
            guard (0.78...1.035).contains(h) else { return nil }
            self.image = image
            self.space = scene.space
            self.words = scene.buttons.words
            fraction = min(1, h)
            top = 1 - fraction
        }
        func absolute(_ box: CGRect) -> CGRect {
            space.outside(CGRect(x: box.minX, y: top + box.minY * fraction,
                                 width: box.width, height: box.height * fraction))
        }
        func inside(_ box: CGRect) -> CGRect {
            let local = space.inside(box)
            return CGRect(x: local.minX, y: (local.minY - top) / fraction,
                          width: local.width, height: local.height / fraction)
        }
        func find(_ x: ClosedRange<CGFloat>, _ y: ClosedRange<CGFloat>,
                  matching: (String) -> Bool) -> Word? {
            let found = words.filter { item in
                let rect = inside(item.box)
                return x.contains(rect.midX) && y.contains(rect.midY)
                    && matching(TableProfile.compact(item.text))
            }
            return found.count == 1 ? found[0] : nil
        }
        func color(_ box: CGRect, test: (Int, Int, Int) -> Bool) -> Double {
            let rect = absolute(box).applying(
                CGAffineTransform(scaleX: CGFloat(image.width), y: CGFloat(image.height))).integral
            let w = min(80, Int(rect.width)), h = min(48, Int(rect.height))
            guard w >= 3, h >= 3, let region = image.cropping(to: rect),
                let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                let a = ctx.data?.assumingMemoryBound(to: UInt8.self)
            else { return 0 }
            ctx.interpolationQuality = .medium
            ctx.draw(region, in: CGRect(x: 0, y: 0, width: w, height: h))
            var count = 0
            for i in 0..<(w*h) where test(Int(a[i*4]), Int(a[i*4+1]), Int(a[i*4+2])) { count += 1 }
            return Double(count) / Double(w*h)
        }
        func white(_ area: CGRect) -> Double {
            color(area) { $0 > 177 && $1 > 186 && $2 > 197 && max($0,$1,$2) - min($0,$1,$2) < 56 }
        }
        func gold(_ word: Word) -> Bool {
            color(inside(word.box).insetBy(dx: -0.02, dy: -0.006)) { r,g,b in
                r >= 209 && g > 130 && r-b > 90 && g-b > 50
            } > 0.35
        }
        func swapIcon() -> CGRect? {
            // 顶部换桌的白色图案和文字在两条不同高度的带内。对局中同一带
            // 有托管、福利、背包等图标，必须同时核实结算表、两侧邻居和未变暗的色块。
            guard white(CGRect(x: 0.692, y: 0.011, width: 0.028, height: 0.036)) > 0.34,
                white(CGRect(x: 0.69, y: 0.061, width: 0.032, height: 0.029)) > 0.16,
                white(CGRect(x: 0.752, y: 0.01, width: 0.03, height: 0.05)) > 0.20,
                color(CGRect(x: 0.614, y: 0.009, width: 0.052, height: 0.08),
                      test: { r,g,b in r > 190 && g > 132 && r-b > 50 }) > 0.11
            else { return nil }
            let footprint = CGRect(x: 0.686, y: 0.008, width: 0.040, height: 0.084)
            guard color(footprint, test: { r,g,b in b-r > 25 && r < 120 && g < 130 }) > 0.27 else { return nil }
            return absolute(footprint)
        }
        func closeIcon() -> CGRect? {
            // 在补助标题右侧寻找两条相交的白色斜线，拒绝白色数字或整块高亮。
            for x in [0.775, 0.773, 0.777] as [CGFloat] {
                let y: CGFloat = 0.186
                let rect = CGRect(x: x - 0.015, y: y - 0.026, width: 0.030, height: 0.052)
                let proportion = white(rect)
                guard (0.14...0.58).contains(proportion) else { continue }
                func dot(_ dx: CGFloat, _ dy: CGFloat) -> Bool {
                    white(CGRect(x: x + dx - 0.0028, y: y + dy - 0.005, width: 0.0056, height: 0.010)) > 0.45
                }
                if dot(0, 0) && dot(-0.008, -0.014) && dot(0.008, -0.014)
                    && dot(-0.008, 0.014) && dot(0.008, 0.014) && !dot(0, 0.019) && !dot(0.011, 0)
                { return absolute(rect) }
            }
            return nil
        }
    }

    static func scan(_ plan: RematchPlan, image: CGImage, scene: Scene) -> RematchScan? {
        guard !plan.happy.isEmpty, scene.facts.layout == .compact, !scene.facts.myControls,
            !scene.facts.managed, !scene.buttons.clockVisible, let b = Board(image, scene: scene)
        else { return nil }
        let words = b.words.filter {
            let rect = b.inside($0.box)
            return (0.18...0.82).contains(rect.midX) && (0.11...0.87).contains(rect.midY)
        }.map { TableProfile.compact($0.text) }
        func contains(_ keys: [String]) -> Bool {
            words.contains { word in keys.contains(where: word.contains) }
        }
        func hit(_ kind: HappyAction, _ rect: CGRect?) -> RematchScan {
            guard let n = plan.happy.firstIndex(of: kind), let rect else {
                return RematchScan(message: "等待处理「" + kind.name + "」")
            }
            return RematchScan(hits: [RematchHit(index: plan.happyOffset + n, name: kind.name,
                point: CGPoint(x: rect.midX, y: rect.midY), rect: rect, step: kind)])
        }
        if contains(["购买", "支付", "付费", "充值", "首充", "报名", "消费", "消耗", "扣除", "开通",
                     "订阅", "立即使用", "兑换", "钻石", "现金", "花费", "复活", "下载"]) {
            return RematchScan(message: "有购买或消费提示，续盘等待中")
        }
        let prices = words.filter { $0.contains("￥") || $0.contains("¥") }
        if !prices.isEmpty {
            // 任何未消除的价格信号都阻止操作。仅在专用补助页两次独立读到纯数字、
            // 只有这行数字有歧义，且叉号形状吻合时，允许已启用的关闭操作。
            guard let reviewed = scene.buttons.reviewedBeanNumeral, prices == [reviewed],
                contains(["欢乐豆补助"]), contains(["新手特权"]), contains(["领豆", "加赠"])
            else { return RematchScan(message: "有购买或消费提示，续盘等待中") }
            return hit(.closeOffer, b.closeIcon())
        }
        if contains(["返豆", "暴击领豆", "观看视频"]) {
            let decline = b.find(0.27...0.42, 0.65...0.79) { $0 == "放弃" }
            guard let decline, decline.score >= 0.45, contains(["暴击领豆", "返豆"]),
                contains(["欢乐豆×", "欢乐豆x", "观看视频"]),
                b.white(CGRect(x: 0.29, y: 0.6, width: 0.09, height: 0.065)) > 0.6
            else { return RematchScan(message: "返豆弹窗未核实，不进入视频") }
            return hit(.skipVideo, decline.box)
        }
        if contains(["欢乐豆补助", "立即领豆", "加赠"]) {
            guard contains(["欢乐豆补助"]), contains(["领豆", "加赠"]) else {
                return RematchScan(message: "补助弹窗未核实，等待处理")
            }
            return hit(.closeOffer, b.closeIcon())
        }
        if contains(["广告", "视频", "观看", "翻倍", "领双倍", "加倍领", "领取后"]) {
            return RematchScan(message: "有广告或加倍提示，续盘等待中")
        }
        // 免费任务和到账页都要有标题、专用正文及按钮共同佐证。“确定”不能单独成为目标。
        if contains(["新手奖励", "领取奖励"]) {
            let action = b.find(0.40...0.60, 0.72...0.83) { $0 == "领取奖励" }
            guard let action, action.score >= 0.45, contains(["完成再来一局"]),
                contains(["新手奖励"]), contains(["欢乐豆"]), b.gold(action)
            else { return RematchScan(message: "非指定任务奖励，等待手动处理") }
            return hit(.beginner, action.box)
        }
        if contains(["奖励已直接到账", "恭喜获得"]) {
            let action = b.find(0.42...0.58, 0.75...0.86) { $0 == "确定" }
            guard let action, action.score >= 0.45, contains(["恭喜获得"]), contains(["奖励已直接到账"]),
                b.gold(action) else { return RematchScan(message: "未核实到账提示，等待手动处理") }
            return hit(.received, action.box)
        }
        guard scene.facts.settlement, scene.buttons.score.hasColumns, !scene.buttons.blocked,
            !contains(["领取", "礼包", "奖励", "补助", "领豆", "邀请", "下载", "去完成"])
        else { return nil }
        for kind in plan.happy where kind.entry {
            switch kind {
            case .swap:
                if let icon = b.swapIcon() { return hit(kind, icon) }
            case .again:
                if let word = b.find(0.31...0.74, 0.77...0.96, matching: { $0 == "继续游戏" }),
                    word.score >= 0.45, b.gold(word) { return hit(kind, word.box) }
            default: break
            }
        }
        return nil
    }
}
