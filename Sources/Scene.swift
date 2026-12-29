import CoreGraphics
import Foundation

// 一条连线的识别队列独占一份缓存。只比较下半屏像素，不因倒计时跳字而重算手牌。
// 牌局状态、按钮、余量和窗口输入权限始终从新帧获取，不能复用点击授权。
final class HandCache {
    private var previous: Data?
    private var lastSize = CGSize.zero
    private var epoch = -1
    private var count: Int?
    private var dimmed = false
    private var cards = [RankHit]()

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

    static func read(
        _ frame: CGImage, regions: [String: CGRect] = [:], custom: [Glyph] = [], expected: Int? = nil,
        cache: HandCache? = nil, revision: Int = 0, knownHand: [String] = [], previewOnly: Bool = false
    ) -> Scene {
        // Vision 首次准备中文模型时，先用独立的像素和字形通路显示牌面。
        // 此时尚未检查操作按钮和遮挡，预览帧不能确认轮次或参与点击。
        let buttons = previewOnly ? Buttons() : ButtonReader.read(frame)
        var hand =
            cache?.read(
                frame, region: regions["hand"], custom: custom, expected: expected, managed: buttons.managed,
                revision: revision)
            ?? RankReader.read(
                frame, region: regions["hand"], custom: custom, expectedCount: expected, dimmed: buttons.managed
            )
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
            dimensions: CGSize(width: frame.width, height: frame.height), previewOnly: previewOnly)
    }

    // 出牌按钮、每张牌的位置都需稳定。动画中即便点数没变，也不使用旧坐标点击。
    func matches(_ other: Scene) -> Bool {
        guard previewOnly == other.previewOnly, dimensions == other.dimensions, facts == other.facts,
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

    var marks: [CGRect] {
        table.bottom.map(\.box) + Seat.allCases.flatMap { table.played[$0, default: []].map(\.box) }
    }
}

// OCR 比采集慢时，短暂的桌面牌可能只出现在两次完整识别之间。回查只保留点数，
// 不回传旧坐标、点击许可或按钮状态。相邻画面有冲突则继续等待。
extension BurstMove {
    static func find(
        in images: [CGImage], before: RoundState, current: Scene,
        regions: [String: CGRect], custom: [Glyph]
    ) -> BurstMove? {
        let now = current.facts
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
                    knownHand: before.hand, previewOnly: true)
            }
            let f = report.facts
            guard f.issue.isEmpty, f.hand == before.hand, f.bottom.isEmpty || f.bottom == before.bottom,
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
    private var redFrames = 0
    private(set) var elapsed: TimeInterval = 0
    var alreadyPassed: Bool { key != nil && key == passed }
    var urgent: Bool { key != nil && (redFrames >= 2 || elapsed >= 7) }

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
        }
        elapsed = max(0, captured - started)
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
            !state.missingBottom, e.turn == .me, prior.facts.turn == .me
        else { return nil }
        let move: [String]
        let selected = e.enabled.contains(.play) ? HandSelection.preselected(frame, hand: scene.hand) : []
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
        if state.missingBottom && reply.consensus != true {
            return .wait("底牌候选有分歧，仅显示建议；请框选三张底牌")
        }
        switch cmd {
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
                switch selection.step(
                    image: frame, hand: scene.hand, wanted: cards, playEnabled: e.enabled.contains(.play))
                {
                case .click(let p): return .select(p)
                case .stop(let reason): return .stop(reason)
                case .wait(let reason): return .wait(reason)
                case .ready: break
                }
            }
        }
        guard let box = scene.buttons.targets[cmd] else { return .wait("等待对应按钮可用") }
        let p = CGPoint(x: box.midX, y: box.midY)
        guard p.x > 0.06, p.x < 0.94, p.y > 0.34, p.y < 0.78,
            p.y < (scene.hand.map(\.box.minY).min() ?? 0)
        else { return .stop("操作按钮位置异常") }
        return .commit(p, SentMove(command: cmd, cards: cards, before: state))
    }
}
