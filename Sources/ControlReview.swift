import Foundation
import CoreGraphics

// 本家选牌后，闹钟数字、广告角标和牌的抬落会改变。短时间内若桌面、双方余量、
// 按钮文字逐块都与刚做过的中文 OCR 一致，可跳过重复 OCR。手牌和轮次仍从新图重读。
final class ControlReview {
    private let source: Scene
    private let pixels: [UInt8]
    private let clock: CGRect
    private let epoch: Int
    private let start: TimeInterval
    private var count = 0
    private static let w = 480
    private static let h = 300

    init?(_ image: CGImage, scene: Scene, revision: Int) {
        let e = scene.facts
        guard e.layout == .compact, e.turn == .me, e.playing, e.rowEnabled, e.issue.isEmpty,
            !scene.previewOnly, !e.managed, !e.dragging, !e.settlement, !scene.buttons.blocked,
            scene.buttons.clockVisible, let clock = scene.buttons.clockBox,
            clock.midY < 0.595, !scene.buttons.rowWords.isEmpty, !e.hand.isEmpty,
            e.remaining.count == 3, e.remaining[.me] == e.hand.count,
            e.offered.isSubset(of: [.pass, .play]), !e.offered.isEmpty,
            e.offered != [.play] || (scene.buttons.targets[.play]?.midX ?? 1) < 0.645,
            scene.hand.allSatisfy({ $0.usable && $0.box.minY > 0.595 }),
            let grid = Self.grid(image)
        else { return nil }
        self.start = ProcessInfo.processInfo.systemUptime
        self.source = scene
        self.clock = clock
        self.epoch = revision
        self.pixels = grid
    }

    private static func grid(_ image: CGImage) -> [UInt8]? {
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let buf = ctx.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return Array(UnsafeBufferPointer(start: buf, count: 4 * w * h))
    }

    private func unchanged(_ other: [UInt8]) -> Bool {
        let w = Self.w, h = Self.h
        let timer = clock.applying(CGAffineTransform(scaleX: CGFloat(w), y: CGFloat(h)))
        var changed = 0
        // 昵称头像外缘的装饰可能一直闪烁。中央牌桌和计数区域的局部变化同样作废缓存，
        // 不用整图平均误差掩盖一个数字的变化。表盘仅略过数字区域，外圈仍需核验。
        for top in stride(from: 30, to: 182, by: 8) {
            for left in stride(from: 40, to: 440, by: 8) {
                var block = 0
                for y in top..<(top + 8) {
                    for x in left..<(left + 8) {
                        // 报单闪灯与头像装饰在两个余量框上方。保留下方数字和内侧
                        // 计时区；角色仍须由本帧重新读取，与完整识别结果一致。
                        if (x < 70 || x >= 410) && (83..<130).contains(y) { continue }
                        if abs(CGFloat(x) - timer.midX) < timer.width * 0.42 &&
                            abs(CGFloat(y) - timer.midY) < timer.height * 0.42 { continue }
                        let i = (y * w + x) * 4
                        let delta = max(abs(Int(pixels[i]) - Int(other[i])),
                                        abs(Int(pixels[i+1]) - Int(other[i+1])),
                                        abs(Int(pixels[i+2]) - Int(other[i+2])))
                        if delta > 23 { block += 1 }
                        if block > 3 || delta > 65 { return false }
                    }
                }
                changed += block
                if changed > 35 { return false }
            }
        }
        return true
    }

    func read(_ image: CGImage, revision: Int, hand: [String]) -> Buttons? {
        guard count < 5, ProcessInfo.processInfo.systemUptime - start < 2.0,
            revision == epoch, hand == source.facts.hand,
            image.width == Int(source.dimensions.width), image.height == Int(source.dimensions.height),
            let now = Self.grid(image), unchanged(now),
            let buttons = ButtonReader.recheck(image, prior: source.buttons, clock: clock)
        else { return nil }
        count += 1
        return buttons
    }

    func agrees(_ scene: Scene) -> Bool {
        let e = scene.facts
        return e == source.facts && !e.dragging && !e.managed && e.issue.isEmpty
            && scene.hand.count == source.hand.count && zip(scene.hand, source.hand).allSatisfy {
                $0.usable && $0.rank == $1.rank && $0.red == $1.red && abs($0.box.midX - $1.box.midX) < 0.006
            }
    }
}
