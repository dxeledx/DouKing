import CoreGraphics
import Foundation

// 一条连线的识别队列独占一份缓存。局部缓存只比较下半屏像素，窗口输入许可始终重新核对。
final class HandCache {
    private var previous: Data?
    private var lastSize = CGSize.zero
    private var epoch = -1
    private var count: Int?
    private var dimmed = false
    private var cards = [RankHit]()

    private struct StaticTable {
        let pixels: Data
        let stride: Int
        let format: CGBitmapInfo
        let colorSpace: CGColorSpace?
        let revision: Int
        let expected: Int?
        let hand: [String]
        let scene: Scene
        let expires: TimeInterval
    }
    private var stationary: StaticTable?
    fileprivate var controls: ControlReview?

    // 模拟器静止时共享流仍在送新帧。连续两次完整识别一致后，短时间内只有整窗
    // 每个像素、配置代次、手牌先验都相同时才复用识别。原图、时间与投递权限从不缓存。
    func readLive(_ frame: CGImage, revision: Int, expected: Int?, hand: [String], scan: () -> Scene) -> Scene {
        guard frame.bitsPerPixel == 32, frame.bitsPerComponent == 8, (1...2400).contains(frame.width),
            (1...2400).contains(frame.height), frame.bytesPerRow >= frame.width * 4,
            let raw = frame.dataProvider?.data, let src = CFDataGetBytePtr(raw),
            CFDataGetLength(raw) >= frame.bytesPerRow * frame.height
        else {
            stationary = nil
            return scan()
        }
        // ScreenCaptureKit 交付的缓冲区可能有行尾对齐和额外整页。复制每行所有可见像素，
        // 不比较未定义的填充字节，也不能持有即将被下一帧覆盖的采集缓冲区。
        let width = frame.width * 4
        var bytes = Data(count: width * frame.height)
        defer { withExtendedLifetime(raw) {} }
        bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            for y in 0..<frame.height {
                base.advanced(by: y * width).copyMemory(
                    from: src.advanced(by: y * frame.bytesPerRow), byteCount: width)
            }
        }
        let prior = stationary
        let identical =
            prior.map {
                $0.revision == revision && $0.expected == expected && $0.hand == hand
                    && $0.stride == frame.bytesPerRow && $0.format == frame.bitmapInfo
                    && $0.colorSpace == frame.colorSpace
                    && $0.scene.dimensions == CGSize(width: frame.width, height: frame.height)
                    && $0.pixels == bytes
            } ?? false
        if identical, let prior, ProcessInfo.processInfo.systemUptime < prior.expires { return prior.scene }
        let scene = scan()
        let e = scene.facts
        guard !scene.previewOnly, e.turn == .me, e.rowEnabled, e.myControls, e.issue.isEmpty,
            !e.settlement, !e.managed, !e.dragging, !e.hand.isEmpty
        else {
            stationary = nil
            return scene
        }
        let stable = identical && prior?.scene.matches(scene) == true
        stationary = StaticTable(
            pixels: bytes, stride: frame.bytesPerRow, format: frame.bitmapInfo, colorSpace: frame.colorSpace,
            revision: revision, expected: expected,
            hand: hand, scene: scene, expires: stable ? ProcessInfo.processInfo.systemUptime + 0.9 : 0)
        return scene
    }

    func read(_ frame: CGImage, region: CGRect?, custom: [Glyph], expected: Int?, managed: Bool, revision: Int)
        -> [RankHit]
    {
        let size = CGSize(width: frame.width, height: frame.height)
        let from = Int(size.height * 0.46)
        let h = frame.height - from
        let rowBytes = frame.width * 4
        if region == nil, let band = frame.cropping(to: CGRect(x: 0, y: from, width: frame.width, height: h)),
            let ctx = CGContext(
                data: nil, width: frame.width, height: h, bitsPerComponent: 8, bytesPerRow: rowBytes,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
            ctx.draw(band, in: CGRect(x: 0, y: 0, width: frame.width, height: h))
            if let data = ctx.data {
                let bytes = Data(bytes: data, count: rowBytes * h)
                if epoch == revision, count == expected, managed == dimmed, size == lastSize, bytes == previous,
                    !cards.isEmpty, cards.allSatisfy({ $0.box.minY > 0.55 && $0.score >= 0.72 })
                {
                    return cards
                }
                previous = bytes
            } else {
                previous = nil
            }
        } else {
            previous = nil
        }
        lastSize = size
        epoch = revision
        count = expected
        dimmed = managed
        cards = RankReader.read(frame, region: region, custom: custom, expectedCount: expected, dimmed: managed)
        return cards
    }
}

struct Scene {
    let hand: [RankHit]
    let table: TableRead
    let buttons: Buttons
    let facts: Evidence
    let dimensions: CGSize
    let previewOnly: Bool
    var space = TableSpace()
    var layoutPreference = TableLayout.auto
    var localHand: [RankHit] {
        space.frame == TableSpace.unit ? hand : hand.map { $0.positioned(space.inside($0.box)) }
    }

    static func read(
        _ frame: CGImage, regions: [String: CGRect] = [:], custom: [Glyph] = [], expected: Int? = nil,
        cache: HandCache? = nil, revision: Int = 0, knownHand: [String] = [], previewOnly: Bool = false,
        profile: TableProfile = TableProfile()
    ) -> Scene {
        let space = TableSpace.find(frame, manual: regions["board"])
        let size = CGSize(width: frame.width, height: frame.height)
        let areas = regions.filter { $0.key != "board" }.mapValues {
            space.inside($0).intersection(TableSpace.unit)
        }
        guard let board = space.image(frame), areas.values.allSatisfy({ !$0.isEmpty }),
            regions["board"] == nil || space.frame != TableSpace.unit || regions["board"] == TableSpace.unit
        else {
            var evidence = Evidence()
            evidence.issue = "框选区域不完整，请复位或框住整张牌桌"
            evidence.rules = profile.rules
            return Scene(
                hand: [], table: TableRead(), buttons: Buttons(), facts: evidence, dimensions: size,
                previewOnly: previewOnly, layoutPreference: profile.layout)
        }
        // 不在手动框选区域、布局变化或暖机预览中复用文字。复核后若牌面证据不一致，
        // 同一帧立即完整重读，不能把旧动作行带入新一轮。
        let canReview = !previewOnly && areas.isEmpty && profile.layout != .classic && cache != nil
        let quick = canReview ? cache?.controls?.read(board, revision: revision, hand: knownHand) : nil
        func scan(_ confirmed: Buttons?) -> Scene {
            recognize(board, regions: areas, custom: custom, expected: expected, cache: cache,
                      revision: revision, knownHand: knownHand, previewOnly: previewOnly, profile: profile,
                      confirmed: confirmed)
        }
        var local = scan(quick)
        if quick != nil && cache?.controls?.agrees(local) != true { local = scan(nil) }
        if canReview && !local.buttons.reviewed {
            cache?.controls = ControlReview(board, scene: local, revision: revision)
        } else if !canReview {
            cache?.controls = nil
        }
        if space.frame == TableSpace.unit { return local }
        func translate(_ hits: [RankHit]) -> [RankHit] { hits.map { $0.positioned(space.outside($0.box)) } }
        var table = local.table
        table.bottom = translate(table.bottom)
        table.played = table.played.mapValues(translate)
        var buttons = local.buttons
        buttons.targets = buttons.targets.mapValues { space.outside($0) }
        buttons.cancelManaged = buttons.cancelManaged.map { space.outside($0) }
        buttons.words = buttons.words.map { Word(text: $0.text, box: space.outside($0.box), score: $0.score) }
        return Scene(
            hand: translate(local.hand), table: table, buttons: buttons, facts: local.facts, dimensions: size,
            previewOnly: previewOnly, space: space, layoutPreference: profile.layout)
    }

    private static func recognize(
        _ frame: CGImage, regions: [String: CGRect], custom: [Glyph], expected: Int?,
        cache: HandCache?, revision: Int, knownHand: [String], previewOnly: Bool, profile: TableProfile, confirmed: Buttons?
    ) -> Scene {
        // Vision 首次准备中文模型时，先用独立的像素和字形通路显示牌面。
        // 此时尚未检查操作按钮和遮挡，预览帧不能确认轮次或参与点击。
        var buttons =
            previewOnly
            ? Buttons(layout: profile.layout == .compact ? .compact : .classic, rules: profile.rules)
            : confirmed ?? ButtonReader.read(frame, profile: profile, band: regions["controls"])
        var hand =
            cache?.read(
                frame, region: regions["hand"], custom: custom, expected: expected, managed: buttons.managed,
                revision: revision)
            ?? RankReader.read(
                frame, region: regions["hand"], custom: custom, expectedCount: expected, dimmed: buttons.managed
            )
        // 无标题投屏也能按牌角基线辅助选择布局。只有手牌较完整、同排位置可靠时才使用。
        if profile.layout == .auto, buttons.layout != .compact, hand.count >= 4,
            hand.allSatisfy({ (0.586...0.709).contains($0.box.minY) }),
            !buttons.words.contains(where: { $0.text.uppercased().contains("JJ斗地主") })
        {
            // 无标题小窗第一次只能看见手牌。沿用全图 OCR 结果，按同一套布局重算按钮和气泡。
            if previewOnly {
                buttons.layout = .compact
            } else {
                buttons = ButtonReader.read(
                    frame, profile: TableProfile(layout: .compact, rules: profile.rules),
                    originalWords: buttons.words, band: regions["controls"])
            }
        }
        var dragging = false
        // 玩家手动拖选时，抬起的牌会单独变暗。只能用从当前帧读出的、能覆盖原牌角的完整行。
        if !buttons.managed, buttons.offered.contains(.play), let count = expected, count > hand.count,
            count <= 20
        {
            let mixed = RankReader.read(
                frame, region: regions["hand"], custom: custom, expectedCount: count, dimmed: true)
            if mixed.count == count, mixed.allSatisfy({ $0.score >= 0.71 }),
                hand.allSatisfy({ item in
                    mixed.contains { $0.rank == item.rank && abs($0.box.midX - item.box.midX) < 0.008 }
                })
            {
                hand = mixed
                dragging = true
            }
        }
        var table = TableReader.read(
            frame, hand: hand, buttons: buttons, regions: regions, custom: custom,
            knownHand: knownHand)
        // 最后一手的胜利动画有时降到手牌区，不能把相同的点数框同时算作已出和仍持有。
        if buttons.settlement || table.remaining[.me] == 0, let winning = table.played[.me], !winning.isEmpty,
            Pack.ordered(winning.map(\.rank)) == Pack.ordered(knownHand), hand.count == winning.count,
            zip(hand, winning).allSatisfy({ $0.rank == $1.rank && $0.box.intersects($1.box) })
        {
            hand = []
            table.remaining[.me] = 0
        }
        hand = RankReader.reconcileJokers(hand, known: knownHand, table: table)
        if hand.contains(where: \.verifiedJoker) { table.remaining[.me] = hand.count }
        var facts = Evidence(hand: hand, table: table, buttons: buttons)
        facts.dragging = dragging
        return Scene(
            hand: hand, table: table, buttons: buttons, facts: facts,
            dimensions: CGSize(width: frame.width, height: frame.height), previewOnly: previewOnly,
            layoutPreference: profile.layout)
    }

    // 出牌按钮、每张牌的位置都需稳定。动画中即便点数没变，也不使用旧坐标点击。
    func matches(_ other: Scene) -> Bool {
        guard previewOnly == other.previewOnly, dimensions == other.dimensions, space == other.space,
            facts == other.facts,
            hand.count == other.hand.count
        else {
            return false
        }
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.midX - b.midX) < 0.006 && abs(a.midY - b.midY) < 0.008
        }
        for (command, box) in buttons.targets {
            guard let prev = other.buttons.targets[command], near(box, prev) else { return false }
        }
        return zip(hand, other.hand).allSatisfy {
            $0.rank == $1.rank && abs($0.box.midX - $1.box.midX) < 0.006 && abs($0.anchorY - $1.anchorY) < 0.008
        }
    }

    // 轮次和合法性由记牌器核对。要实际按键时，只比较本次要用的按钮及手牌。
    // 对手气泡消失或卡通头像切换不应使同一手牌反复从头计算。
    func permits(_ command: Command, after prior: Scene?) -> Bool {
        guard let prior, !previewOnly, !prior.previewOnly, dimensions == prior.dimensions,
            space == prior.space, facts.layout == prior.facts.layout, facts.rules == prior.facts.rules,
            !facts.managed, !prior.facts.managed, !facts.dragging,
            !prior.facts.dragging,
            facts.issue.isEmpty, prior.facts.issue.isEmpty, !facts.settlement, !prior.facts.settlement,
            facts.rowEnabled, prior.facts.rowEnabled,
            facts.offered.contains(command), prior.facts.offered.contains(command),
            facts.coveredDouble == prior.facts.coveredDouble,
            !hand.isEmpty, hand.count == prior.hand.count,
            zip(hand, prior.hand).allSatisfy({
                $0.rank == $1.rank && abs($0.box.midX - $1.box.midX) < 0.007
                    && abs($0.anchorY - $1.anchorY) < 0.009
            })
        else { return false }
        // 灰色出牌按钮不点击。两帧都能看见操作行时，可先让选牌器核对需抬起的牌。
        if command == .play && buttons.targets[.play] == nil { return true }
        guard let a = buttons.targets[command], let b = prior.buttons.targets[command] else { return false }
        return abs(a.midX - b.midX) < 0.009 && abs(a.midY - b.midY) < 0.011
    }

    // 连选多张时，刚点过的一张上下移动是期望的回读。只有它发生一次明确的抬落、
    // 其余牌角和按钮仍在原位，才可继续选另一张。联动多选、重新点同一张及最终
    // 提交仍走常规稳定帧检查。此处的两个点来自各自帧的选牌器，不用旧框生成新坐标。
    func permitsNextSelection(from prior: Scene, last: CGPoint, next: CGPoint) -> Bool {
        guard !previewOnly, !prior.previewOnly, dimensions == prior.dimensions, space == prior.space,
            facts == prior.facts, facts.layout == .compact, facts.turn == .me, facts.playing,
            facts.remaining.count == 3, facts.rowEnabled, facts.issue.isEmpty,
            !facts.settlement, !facts.managed, !facts.dragging, !facts.forcedPass,
            buttons.clockVisible, prior.buttons.clockVisible,
            let now = buttons.targets[.play], let before = prior.buttons.targets[.play],
            abs(now.midX - before.midX) < 0.006 * space.frame.width,
            abs(now.midY - before.midY) < 0.007 * space.frame.height,
            hand.count == prior.hand.count, abs(last.x - next.x) > 0.015 * space.frame.width
        else { return false }
        var acknowledged = false
        var located = false
        for (old, new) in zip(prior.hand, hand) {
            guard new.usable, old.usable, new.rank == old.rank, new.red == old.red,
                abs(old.box.midX - new.box.midX) < 0.004 * space.frame.width
            else { return false }
            let shift = abs(old.anchorY - new.anchorY) / space.frame.height
            if abs(last.x - old.box.midX) < 0.003 * space.frame.width {
                guard !acknowledged, (0.017...0.069).contains(shift) else { return false }
                acknowledged = true
            } else {
                guard shift < 0.006 else { return false }
                if abs(next.x - new.box.midX) < 0.003 * space.frame.width { located = true }
            }
        }
        return acknowledged && located
    }

    var marks: [CGRect] {
        table.bottom.map(\.box) + Seat.allCases.flatMap { table.played[$0, default: []].map(\.box) }
    }
}

// OCR 比采集慢时，短暂的桌面牌可能只出现在两次完整识别之间。回查只保留点数，
// 不回传旧坐标、点击许可或按钮状态。相邻画面有冲突则继续等待。
extension BurstMove {
    private static func recoverFinish(
        in images: [CGImage], before: RoundState, current: Scene, regions: [String: CGRect],
        custom: [Glyph], profile: TableProfile
    ) -> BurstMove? {
        guard before.next != .me, before.landlord != nil, !before.hand.isEmpty,
            !before.plays.isEmpty, current.facts.unsupportedMode == nil
        else { return nil }
        var confirmed: BurstMove?
        for image in images.reversed()
        where image.width == Int(current.dimensions.width) && image.height == Int(current.dimensions.height) {
            let scene = autoreleasepool {
                Scene.read(image, regions: regions, custom: custom, expected: before.hand.count,
                           knownHand: before.hand, previewOnly: true, profile: profile)
            }
            let e = scene.facts
            guard scene.space == current.space, e.issue.isEmpty, e.hand == before.hand,
                e.bottom.isEmpty || e.bottom == before.bottom,
                e.landlord == nil || e.landlord == before.landlord,
                e.remaining[.me] == before.hand.count,
                let seat = [Seat.left, .right].first(where: { e.remaining[$0] == 0 }),
                let cards = e.played[seat], cards.count == before.remaining[seat],
                scene.table.played[seat]?.allSatisfy({ $0.score >= 0.72 }) == true
            else { continue }
            let other: Seat = seat == .left ? .right : .left
            guard e.remaining[other] == before.remaining[other],
                let count = e.remaining[other], count > 0 else { continue }
            let move = BurstMove(before: before, seat: seat, cards: cards, closesGame: true)
            guard let finish = move.finishedRound(),
                current.buttons.score.result == nil || current.buttons.score.result == finish.personalResult
            else { continue }
            if let confirmed, confirmed.seat != seat || confirmed.cards != cards { return nil }
            confirmed = move
        }
        return confirmed
    }

    static func find(
        in images: [CGImage], before: RoundState, current: Scene,
        regions: [String: CGRect], custom: [Glyph], profile: TableProfile = TableProfile()
    ) -> BurstMove? {
        let now = current.facts
        if now.settlement && !current.previewOnly && before.phase == .play {
            return recoverFinish(in: images, before: before, current: current, regions: regions,
                                 custom: custom, profile: profile)
        }
        guard !images.isEmpty, before.phase == .play, !current.previewOnly, !now.settlement,
            !now.dragging, now.issue.isEmpty, !now.bidding, !now.doubling,
            let seat = before.next, seat != .me, let n = now.remaining[seat],
            let prior = before.remaining[seat],
            n < prior, now.hand == before.hand, now.bottom.isEmpty || now.bottom == before.bottom,
            let other = Seat.allCases.first(where: { $0 != .me && $0 != seat }),
            now.remaining[other] == before.remaining[other]
        else { return nil }
        let shown = now.played[seat] ?? []
        let count = prior - n - shown.count
        guard count > 0 else { return nil }
        var unique: [String]?
        for image in images.reversed()
        where image.width == Int(current.dimensions.width) && image.height == Int(current.dimensions.height) {
            let report = autoreleasepool {
                Scene.read(
                    image, regions: regions, custom: custom, expected: before.hand.count,
                    knownHand: before.hand, previewOnly: true, profile: profile)
            }
            let f = report.facts
            guard report.space == current.space, f.issue.isEmpty, f.hand == before.hand,
                f.bottom.isEmpty || f.bottom == before.bottom,
                f.remaining[seat] == prior - count, f.remaining[other] == before.remaining[other],
                let cards = f.played[seat], cards.count == count,
                report.table.played[seat]?.allSatisfy({ $0.score >= 0.72 }) == true,
                PlayRules.legal(cards, beating: before.rival)
            else { continue }
            if let unique, unique != cards { return nil }
            unique = cards
        }
        guard let unique else { return nil }
        return BurstMove(before: before, seat: seat, cards: unique)
    }
}

// 出牌倒计时独立于模型请求、选牌步骤和历史重算。同一回合即使调整了牌史，
// 也不能一次次从头等；新手牌、对手重新减牌或退出牌桌时才重新计时。
struct TurnClock {
    private struct Key: Equatable {
        var hand: [String]
        var left: Int
        var right: Int
    }
    private var key: Key?
    private var passed: Key?
    private var started: TimeInterval = 0
    private var last: TimeInterval = 0
    private var deadline: TimeInterval?
    private var redFrames = 0
    private(set) var elapsed: TimeInterval = 0
    var alreadyPassed: Bool { key != nil && key == passed }
    var urgent: Bool {
        guard key != nil else { return false }
        if redFrames >= 2 { return true }
        // 给选牌和提交留出七秒。长倒计时不应刚等七秒就放弃 Max 的搜索；
        // 计时数字完全未读到时仍允许按本地经过时间保护出牌。
        return elapsed >= 7 && (deadline.map { $0 - last <= 7 } ?? true)
    }

    mutating func read(_ scene: Scene, captured: TimeInterval) {
        let e = scene.facts
        if e.settlement || e.bidding || e.doubling || e.managed
            || (!e.myControls && e.turn != nil && e.turn != .me)
        {
            self = TurnClock()
            return
        }
        guard !scene.previewOnly, e.turn == .me, e.playing, e.rowEnabled, !e.dragging,
            e.issue.isEmpty, !e.hand.isEmpty, e.remaining[.me] == e.hand.count,
            let left = e.remaining[.left], let right = e.remaining[.right], left > 0, right > 0
        else {
            redFrames = 0
            if captured - last > 1.5 { key = nil }
            return
        }
        let current = Key(hand: e.hand, left: left, right: right)
        if key != current {
            started = captured
            key = current
            redFrames = 0
            deadline = nil
        }
        elapsed = max(0, captured - started)
        if scene.buttons.clockVisible, let seconds = scene.buttons.secondsLeft, seconds > 5 {
            // 同手倒计时只能缩短。静止投屏反复送出“25”不能让保护时限一直向后推。
            deadline = min(deadline ?? .infinity, captured + TimeInterval(seconds))
        }
        if captured > last {
            // 截屏压缩会使红色渐变偏橙。数字仍能读清时，剩余五秒也视作预警。
            // 同一张截图重复处理不累计帧数。
            let warning = scene.buttons.clockUrgent || (scene.buttons.secondsLeft ?? 31) <= 5
            redFrames = warning ? redFrames + 1 : 0
            last = captured
        }
    }

    mutating func markPassed() { passed = key }

    // 网络卡顿时相同截图重复送达并不代表客户端还在等。同一手牌、余量、桌面、
    // 选牌位置和按钮全部一致，且两张新图都显示计时确实向前走过，才允许再提交一次。
    static func stillWaiting(_ original: Scene, prior: Scene?, current: Scene, move: SentMove) -> Bool {
        guard let prior, move.command == .play || move.command == .pass,
            move.before.phase == .play, move.before.next == .me,
            original.facts.remaining == move.before.remaining,
            original.facts.hand == move.before.hand, original.facts.turn == .me,
            original.matches(prior), original.matches(current),
            current.permits(move.command, after: prior),
            original.buttons.clockVisible, prior.buttons.clockVisible, current.buttons.clockVisible
        else { return false }
        if let a = prior.buttons.secondsLeft, let b = current.buttons.secondsLeft {
            // 截图变慢时不必每秒都有一帧。即使发送瞬间的秒数没读清，也可用
            // 发送之后两张新图中明确下降的数字证明客户端仍在等待。
            guard a >= b, a - b <= 3 else { return false }
            if let first = original.buttons.secondsLeft {
                return first - a >= 2
            }
            if a - b >= 2 { return true }
        }
        return !original.buttons.clockUrgent && prior.buttons.clockUrgent && current.buttons.clockUrgent
    }

    // 只有客户端明确说“要不起”，或多张漏牌一直未能恢复且本家计时已紧迫，
    // 才允许在缺失牌史下按实际出现的“不出”。不使用坐标猜测，不补写任何点数。
    func permitsPass(_ scene: Scene, prior: Scene?, state: RoundState) -> Bool {
        guard key != nil, !alreadyPassed, let prior, scene.permits(.pass, after: prior),
            state.phase == .play, scene.buttons.clockVisible, prior.buttons.clockVisible
        else { return false }
        let e = scene.facts
        guard e.turn == .me, prior.facts.turn == .me, e.hand == state.hand,
            e.remaining == prior.facts.remaining, e.played == prior.facts.played,
            e.bottom == prior.facts.bottom,
            e.bottom.isEmpty || state.bottom.isEmpty || e.bottom == state.bottom,
            e.landlord == nil || state.landlord == nil || e.landlord == state.landlord,
            let left = e.remaining[.left], let right = e.remaining[.right],
            let l = state.remaining[.left], let r = state.remaining[.right],
            left <= l, right <= r, left < l || right < r, e.enabled.contains(.pass),
            !e.enabled.contains(.play), !prior.facts.enabled.contains(.play)
        else { return false }
        if e.forcedPass && prior.facts.forcedPass { return true }
        return urgent && e.offered.contains(.play) && prior.facts.offered.contains(.play)
    }

    // 公开牌局完整、引擎迟迟未返回时的最后一道保护。优先出完或采用已抬起的
    // 合法牌。主动领出时只能出牌，跟牌时不得提交任何无法被规则核实的组合。
    func lastChance(_ frame: CGImage, scene: Scene, prior: Scene?, state: RoundState) -> MoveReply? {
        let e = scene.facts
        guard urgent, !alreadyPassed, let prior, state.phase == .play, state.next == .me,
            scene.buttons.clockVisible, prior.buttons.clockVisible, e.hand == state.hand,
            e.remaining == state.remaining, e.remaining == prior.facts.remaining,
            e.turn == .me, prior.facts.turn == .me
        else { return nil }
        let move: [String]
        guard let board = scene.space.image(frame) else { return nil }
        let selected = e.enabled.contains(.play) ? HandSelection.preselected(board, hand: scene.localHand) : []
        if !e.forcedPass && state.safePlay(state.hand) {
            move = state.hand
        } else if !selected.isEmpty && state.safePlay(selected) {
            move = selected
        } else if state.rival.isEmpty, let lowest = state.hand.last {
            move = [lowest]
        } else if e.enabled.contains(.pass) && !e.enabled.contains(.play) {
            move = []
        } else {
            return nil
        }
        guard state.safePlay(move), scene.permits(move.isEmpty ? .pass : .play, after: prior) else {
            return nil
        }
        return MoveReply(
            ok: true, kind: "play", value: 0, cards: move,
            text: move.isEmpty ? "不出" : "出牌 " + Pack.display(move))
    }
}

enum Intent {
    case select(CGPoint)
    case commit(CGPoint, SentMove)
    case wait(String)
    case stop(String)
}

// 模型返回、自动选牌、最终提交三处都核对同一局面。出过的动作只能靠后续画面确认。
struct ConfirmedAction {
    let state: RoundState
    let reply: MoveReply
    private var selection = HandSelection()
    var selectionProgress: String { selection.progress }

    init(_ state: RoundState, _ reply: MoveReply) {
        self.state = state
        self.reply = reply
    }

    mutating func step(_ frame: CGImage, scene: Scene, observer: RoundObserver) -> Intent {
        let e = scene.facts
        guard observer.round == state, observer.block(e) == nil, state.next == .me,
            reply.ok, let cmd = reply.command
        else { return .stop("局面已变化，未提交旧建议") }
        let cards = Pack.ordered(reply.cards ?? [])
        switch cmd {
        case .choice(let kind, let value):
            guard (0...1).contains(value), state.offer == kind, e.offer == kind, e.rules != .play,
                e.enabled.contains(cmd), e.offered.contains(.choice(kind, 1 - value))
            else { return .stop("叫抢或加倍按钮与当前阶段不符") }
        case .bid(let b):
            guard state.phase == .bid && (b == 0 || b > (state.bids.max() ?? 0))
            else { return .stop("叫分与轮次不匹配") }
        case .double(let choice):
            if state.blindOffer {
                guard e.coveredDouble && state.phase == .reveal && state.bottom.isEmpty else {
                    return .stop("亮底前加倍已结束")
                }
                if choice == 0 { return .wait("建议不加倍，等待倒计时结束") }
            } else if state.phase != .double {
                return .stop("加倍与轮次不匹配")
            }
        case .play, .pass:
            guard state.phase == .play, state.safePlay(cards),
                Pack.removing(cards, from: e.hand) != nil
            else { return .stop("出牌动作未通过规则校验") }
            if cmd == .play {
                guard e.offered.contains(.play) else { return .wait("等待出牌按钮") }
                guard let board = scene.space.image(frame) else { return .wait("等待确认牌桌范围") }
                switch selection.step(
                    image: board, hand: scene.localHand, wanted: cards, playEnabled: e.enabled.contains(.play))
                {
                case .click(let p): return .select(scene.space.outside(p))
                case .stop(let reason): return .stop(reason)
                case .wait(let reason): return .wait(reason)
                case .ready: break
                }
            }
        }
        guard let box = scene.buttons.targets[cmd] else { return .wait("等待对应按钮可用") }
        let p = CGPoint(x: box.midX, y: box.midY)
        let local = scene.space.inside(box)
        guard local.midX > 0.06, local.midX < 0.94, local.midY > 0.34, local.midY < 0.78,
            p.y < (scene.hand.map(\.box.minY).min() ?? 0)
        else { return .stop("操作按钮位置异常") }
        return .commit(p, SentMove(command: cmd, cards: cards, before: state))
    }
}
