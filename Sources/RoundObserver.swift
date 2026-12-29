import Foundation

// 排除动画坐标、计时器数值等与动作无关的像素，使同一手牌可跨帧核对。
struct Evidence: Equatable {
    var hand = [String]()
    var bottom = [String]()
    var landlord: Seat?
    var turn: Seat?
    var remaining = [Seat: Int]()
    var bids = [Seat: Int]()
    var doubles = [Seat: Int]()
    var played = [Seat: [String]]()
    var offered = Set<Command>()
    var enabled = Set<Command>()
    var rowEnabled = false
    var managed = false
    var dragging = false
    var coveredDouble = false
    var settlement = false
    var issue = ""
    var bidding: Bool {
        offered.contains {
            if case .bid = $0 { return true }
            return false
        }
    }
    var doubling: Bool {
        offered.contains {
            if case .double = $0 { return true }
            return false
        }
    }
    var playing: Bool { offered.contains(.play) || offered.contains(.pass) }
    var myControls: Bool { !offered.isEmpty }

    init() {}
    init(hand hits: [RankHit], table: TableRead, buttons: Buttons) {
        hand = Pack.ordered(hits.map(\.rank))
        bottom = Pack.ordered(table.bottom.map(\.rank))
        landlord = table.landlord
        remaining = table.remaining
        turn = table.turn
        bids = buttons.bids
        doubles = buttons.doubles
        enabled = Set(buttons.targets.keys)
        rowEnabled = buttons.rowEnabled || !enabled.isEmpty
        managed = buttons.managed
        coveredDouble = buttons.coveredDouble
        offered = buttons.offered.union(enabled)
        settlement = buttons.settlement
        for (s, row) in table.played where !row.isEmpty {
            if row.contains(where: { $0.rank == "?" || $0.score < 0.64 }) {
                issue = s.label + "出牌未读清"
            }
            played[s] = Pack.ordered(row.map(\.rank))
        }
        for s in buttons.passes.union(table.passes) {
            if played[s] != nil { issue = s.label + "的牌面与不出同时出现" } else { played[s] = [] }
        }
        let words = buttons.words.map { $0.text.replacingOccurrences(of: " ", with: "") }
        if words.contains(where: { text in
            ["超级加倍", "明牌加倍", "癞子", "二人斗地主", "四人斗地主", "残局", "冠军杯", "再看一次"].contains(
                where: text.contains)
                || (text.hasPrefix("第") && text.hasSuffix("关"))
        }) {
            issue = "检测到特殊玩法或其他弹窗"
        }
        if [bidding, doubling, playing].filter({ $0 }).count > 1 { issue = "操作阶段不明确" }
        if hits.contains(where: { !$0.usable }) || !Pack.valid(hand) {
            issue = "手牌点数未确认，请核对"
        }
        if !bottom.isEmpty
            && (bottom.count != 3 || !Pack.valid(bottom) || table.bottom.contains(where: { $0.score < 0.65 }))
        {
            bottom = []
        }
    }
}

struct BurstMove {
    let before: RoundState
    let seat: Seat
    let cards: [String]

}

struct SentMove {
    var command: Command
    var cards: [String]
    var before: RoundState
    func confirmed(by after: RoundState) -> Bool {
        guard before.initial == after.initial else { return false }
        switch command {
        case .bid(let n): return after.bids.dropFirst(before.bids.count).first == n
        case .double(let n): return after.doubles.dropFirst(before.doubles.count).first == n
        case .play, .pass: return after.plays.dropFirst(before.plays.count).first == cards
        }
    }
}

struct RoundObserver {
    var round = RoundState()
    private var consumed = [Seat: [String]]()
    private var leadChecks = 0

    mutating func replace(_ state: RoundState, visible: Evidence? = nil) {
        self = RoundObserver()
        round = state
        if let lord = state.leadSeat {
            for (idx, p) in state.plays.enumerated() {
                let s = lord.next(idx)
                if visible?.played[s] == p { consumed[s] = p }
            }
        }
    }

    // 视觉气泡同时存在时，从当前行动者往回找连续的先手，左右家相同的“不叫”仍各记一次。
    private func firstBid(_ e: Evidence) -> Seat? {
        if let last = e.bids.first(where: { $0.value == 3 })?.key {
            return last.next(1 - e.bids.count)
        }
        if let current = e.bidding ? Seat.me : e.turn {
            if e.bids[current.next(-1)] != nil {
                return e.bids[current.next(-2)] == nil ? current.next(-1) : current.next(-2)
            }
            if e.bids.isEmpty && e.bidding && e.enabled.contains(.bid(1)) { return .me }
            return nil
        }
        if e.bids.count < 3 {
            return Seat.allCases.first { e.bids[$0] != nil && e.bids[$0.next(-1)] == nil }
        }
        return nil
    }

    // 按照已知座位和首手还原发牌张数。支持地主刚领出时底牌缩略图仍在动画中的情况。
    private func openingCounts(_ e: Evidence) -> Seat? {
        guard let l = e.remaining[.left], let r = e.remaining[.right], !e.hand.isEmpty else { return nil }
        let left = l + (e.played[.left]?.count ?? 0)
        let right = r + (e.played[.right]?.count ?? 0)
        let mine = e.hand.count + (e.played[.me]?.count ?? 0)
        if [left, right, mine].sorted() != [17, 17, 20] { return nil }
        return left == 20 ? .left : (right == 20 ? .right : .me)
    }

    private func canStartWithoutKitty(_ e: Evidence, lord: Seat) -> Bool {
        guard !e.doubling, e.doubles.isEmpty, e.bottom.isEmpty, openingCounts(e) == lord,
            e.landlord == nil || e.landlord == lord
        else { return false }
        // 防止在发牌动画中把暂时出现的一排牌当成开局。必须有明确的出牌信号。
        return (e.playing && e.rowEnabled) || !(e.played[lord] ?? []).isEmpty
    }

    // 只允许在确知本家仍为起手时接入固定地主局。中途接入且动作已消失时应手动补齐历史。
    private mutating func beginPlay(_ e: Evidence) throws {
        guard !e.doubling, e.doubles.isEmpty else { return }
        let lord = e.landlord ?? (e.hand.count == 20 ? .me : openingCounts(e))
        guard let lord else { return }
        let held = e.hand + (e.played[.me] ?? [])
        if canStartWithoutKitty(e, lord: lord) {
            round = RoundState(first: lord, mode: "pure")
            try round.beginWithoutBottom(held)
            return
        }
        guard e.bottom.count == 3 else { return }
        let own: [String]
        if lord == .me {
            guard held.count == 20, let pre = Pack.removing(e.bottom, from: held) else { return }
            own = pre
        } else {
            guard held.count == 17 else { return }
            for s in [Seat.left, .right] {
                guard let n = e.remaining[s], n + (e.played[s]?.count ?? 0) == (s == lord ? 20 : 17) else {
                    return
                }
            }
            own = held
        }
        try round.start(lord, hand: own, mode: "pure")
        try round.reveal(e.bottom)
    }

    // 仅在新画面证实按钮已消失、阶段已推进或手牌已减少时，才能将刚点击的动作记入历史。
    private mutating func confirm(_ e: Evidence, _ sent: SentMove) throws {
        guard sent.before == round, round.next == .me else { return }
        let progressed =
            !e.myControls && e.turn != .me
            && (e.turn != nil || e.played.contains { $0.key != .me && consumed[$0.key] != $0.value })
        switch sent.command {
        case .bid(let v):
            if let b = e.bids[.me], b != v { throw RoundError("实际叫分与点击不符") }
            if !e.bidding
                && (progressed || e.doubling || e.playing || e.bids[.me] == v
                    || (e.bottom.count == 3 && e.landlord != nil)
                    || (round.bids.count < 2 && e.bids[.right] != nil))
            {
                try round.bid(v)
            }
        case .double(let v):
            if sent.before.blindOffer { return }
            if let d = e.doubles[.me], d != v { throw RoundError("实际加倍与点击不符") }
            if !e.doubling && (progressed || e.playing || e.doubles[.me] == v) { try round.double(v) }
        case .pass:
            if !e.myControls && e.turn != .me && e.hand == round.hand
                && ((e.played[.me] == [] && consumed[.me] != []) || progressed)
            {
                try round.play([])
                consumed[.me] = []
            }
        case .play:
            if let actual = e.played[.me], actual != sent.cards, actual != consumed[.me] {
                throw RoundError("实际出牌与选牌不符")
            }
            if let left = Pack.removing(sent.cards, from: round.hand),
                left == e.hand && (!left.isEmpty || e.settlement || e.played[.me] == sent.cards)
            {
                try round.play(sent.cards)
                consumed[.me] = sent.cards
            }
        }
    }

    mutating func read(_ e: Evidence, sent: SentMove? = nil) throws {
        // 事务式校验，一幅图中有两手动作时不能只记下前一半、漏掉后一半。
        var candidate = self
        try candidate.advance(e, sent: sent)
        self = candidate
    }

    // 关键帧可以先推进局面并启动推理。若出牌同时有独立的余量变化佐证，
    // 不必等下一幅完全一样的桌面；没有余量时仍需该座位的牌面在相邻帧重复。
    mutating func ingest(
        _ e: Evidence, previous: Evidence?, sent: SentMove?, live: Bool, recovered: BurstMove? = nil
    ) throws -> Bool {
        let before = round
        var candidate = self
        // 一手顺子飞向桌面时，第一张会先落到出牌区。若它恰是手牌差集的一部分，
        // 等下一帧再确认整手，不把动画中的单张当作一手，也不报牌史冲突。
        if live, !e.settlement, !e.dragging, !e.myControls, before.phase == .play,
            let visible = e.played[.me], !visible.isEmpty, !e.hand.isEmpty,
            let diff = Pack.removing(e.hand, from: before.hand), visible.count < diff.count,
            Pack.removing(visible, from: diff) != nil, PlayRules.legal(diff, beating: []),
            previous?.hand != e.hand
        {
            return false
        }
        if live, sent == nil, let recovered, recovered.before == before, before.next == recovered.seat {
            // 旧帧只能修复尚未记账的一手。后续现场牌面继续按本帧规则校验，整段一起提交。
            try candidate.round.play(recovered.cards)
            candidate.round.replayedPlays.insert(before.plays.count)
            candidate.consumed[recovered.seat] = recovered.cards
            if let shown = e.played[recovered.seat], !shown.isEmpty {
                try candidate.recoverNextLead(e, after: e)
            }
        } else if live, sent == nil, let previous {
            try candidate.recoverNextLead(e, after: previous)
            try candidate.recoverReply(e, after: previous)
        }
        try candidate.advance(e, sent: sent)
        candidate.leadChecks = 0
        if live, sent == nil, let previous {
            if candidate.round.phase == .waiting {
                candidate.followFromLead(e, previous: previous)
            } else if candidate.round == before, before.phase == .play,
                e.turn == .me, e.playing, e.offered.contains(.pass), !e.enabled.contains(.pass),
                e.hand == previous.hand, e.bottom == before.bottom, e.bottom == previous.bottom,
                e.remaining == previous.remaining, e.played.isEmpty, previous.played.isEmpty,
                Pack.removing(e.hand, from: before.hand) != nil,
                Seat.allCases.allSatisfy({ (e.remaining[$0] ?? 99) <= (before.remaining[$0] ?? -1) }),
                [Seat.left, .right].contains(where: { e.remaining[$0] != before.remaining[$0] })
            {
                // 多手点数都丢失时无法再精确补齐；四帧一致且桌面已清空，才把当前自由
                // 领出作为新起点。保留之前的公开记录，同时停用依赖完整历史的自动操作。
                candidate.leadChecks = leadChecks + 1
                if candidate.leadChecks >= 3 { candidate.followFromLead(e, previous: previous) }
            }
        }
        let after = candidate.round
        if live && before != after {
            if before.initial != after.initial && previous?.hand != e.hand && !before.missingBottom {
                guard !after.initial.isEmpty,
                    e.hand.count
                        == (after.landlord == .me && (!after.bottom.isEmpty || after.missingBottom) ? 20 : 17)
                        || openingCounts(e) == after.landlord,
                    e.remaining[.left] != nil, e.remaining[.right] != nil,
                    !e.bids.isEmpty || e.rowEnabled || e.bottom.count == 3 || after.missingBottom
                else { return false }
            }
            if after.plays.count > before.plays.count, let lord = after.leadSeat {
                for index in before.plays.count..<after.plays.count {
                    let s = lord.next(index)
                    let cards = after.plays[index]
                    if cards.isEmpty || e.settlement { continue }
                    if s == .me {
                        guard e.hand == after.hand else { return false }
                        // 一张牌刚飞起时可能短暂漏检。可见的实际出牌、明确的下一家、
                        // 两帧相同差集、或已提交的动作至少需要一项相互印证。
                        guard
                            e.played[s] == cards || sent?.cards == cards || previous?.hand == e.hand
                                || (e.turn != nil && e.turn != .me)
                        else { return false }
                    } else if e.remaining[s] != after.remaining[s] && previous?.played[s] != cards {
                        return false
                    }
                }
            }
        }
        self = candidate
        return true
    }

    // 断开窗口后接入中盘，不再停在“等待开局”。两张新画面需同时证实自由领出、
    // 完整底牌、本家手牌及三家余量。只从此处开始记牌，开局前缀未知时不触发自动点击。
    private mutating func followFromLead(_ e: Evidence, previous: Evidence) {
        guard e.hand == previous.hand, e.bottom == previous.bottom, e.bottom.count == 3,
            e.remaining == previous.remaining, e.remaining[.me] == e.hand.count,
            (1...16).contains(e.hand.count), Pack.valid(e.hand),
            let left = e.remaining[.left], let right = e.remaining[.right],
            (1...20).contains(left), (1...20).contains(right), left + right + e.hand.count < 50
        else { return }
        for f in [previous, e] {
            guard f.issue.isEmpty, !f.managed, !f.dragging, !f.settlement, f.turn == .me,
                f.rowEnabled, f.offered.contains(.play), !f.enabled.contains(.pass),
                f.played.values.allSatisfy({ $0.isEmpty }), !f.bidding, !f.doubling
            else { return }
        }
        let saved = round.history
        round = RoundState(initial: e.hand, mode: "segment", bottom: e.bottom, segmentCounts: e.remaining)
        round.savedHistory = Array(saved.suffix(162))
        leadChecks = 0
        consumed.removeAll()
    }

    // 同一席在两次识别之间再次领出时，倒计时可能已经回到原来的下家。
    // 只有上次出牌人确实又减了牌，且其余两家均未变动，才能判定中间的过牌。
    private mutating func recoverNextLead(_ e: Evidence, after previous: Evidence) throws {
        guard round.phase == .play, !round.rival.isEmpty, !e.bidding, !e.doubling, !e.dragging, !e.settlement,
            e.issue.isEmpty, let base = round.leadSeat,
            let last = round.plays.lastIndex(where: { !$0.isEmpty }),
            let next = round.next, e.turn == next || e.played[next] == nil,
            e.bottom.isEmpty || e.bottom == round.bottom
        else { return }
        let actor = base.next(last)
        guard actor != next, let before = round.remaining[actor], let n = e.remaining[actor], n < before else {
            return
        }
        for other in Seat.allCases where other != actor {
            guard e.remaining[other] == round.remaining[other] else { return }
            if let seen = e.played[other], !seen.isEmpty, seen != consumed[other] { return }
        }
        let move: [String]
        if actor == .me {
            guard !e.myControls, e.turn != .me, !e.hand.isEmpty,
                let diff = Pack.removing(e.hand, from: round.hand),
                e.played[.me] == diff || (previous.hand == e.hand && e.turn != nil)
            else { return }
            move = diff
        } else {
            guard e.hand == round.hand, let row = e.played[actor], !row.isEmpty,
                row != consumed[actor] || previous.remaining[actor] == n
            else { return }
            move = row
        }
        guard move.count == before - n, PlayRules.legal(move, beating: []) else { return }
        var copy = round
        var passed = [Seat]()
        for _ in 0..<2 where copy.next != actor {
            guard let seat = copy.next else { return }
            passed.append(seat)
            if e.played[seat] != [] { copy.inferredPasses.insert(copy.plays.count) }
            try copy.play([])
        }
        guard copy.next == actor else { return }
        try copy.play(move)
        round = copy
        for s in passed { consumed[s] = [] }
        consumed[actor] = move
    }

    // 结合出牌顺序、公开底牌和已打的牌过滤，不查看暗牌。图片和规则能唯一确定
    // 点数才入账，不能只凭余量变化选一手“看起来可能”的牌。
    private func uniqueReply(_ count: Int) -> [String]? {
        var only: [String]?
        for move in PlayRules.replies(beating: round.rival, count: count) {
            var trial = round
            do { try trial.play(move) } catch { continue }
            if only != nil { return nil }
            only = move
        }
        return only
    }

    private mutating func recoverReply(_ e: Evidence, after previous: Evidence) throws {
        guard round.phase == .play, let actor = round.next, actor != .me,
            let priorCount = round.remaining[actor], let count = e.remaining[actor],
            count > 0, count < priorCount, !round.rival.isEmpty
        else { return }
        let next = actor.next(1)
        for frame in [previous, e] {
            guard frame.issue.isEmpty, !frame.dragging, !frame.settlement, !frame.bidding, !frame.doubling,
                frame.hand == round.hand, frame.bottom.isEmpty || frame.bottom == round.bottom,
                frame.landlord == nil || frame.landlord == round.landlord
            else { return }
            for seat in Seat.allCases where seat != actor {
                guard frame.remaining[seat] == round.remaining[seat] else { return }
                if let shown = frame.played[seat], !shown.isEmpty, shown != consumed[seat] {
                    guard let last = round.plays.lastIndex(where: { !$0.isEmpty }),
                        round.landlord?.next(last) == seat,
                        shown == round.plays[last]
                    else { return }
                }
            }
        }
        if let shown = e.played[actor], !shown.isEmpty {
            // 对手刚接完单张，两家没少牌便再次领出。两次出牌恰好多出一张，
            // 且减牌中间值或当前新牌已跨帧复核时，才允许接回“单张、过、过、本次领出”。
            guard priorCount - count == shown.count + 1, round.rival.count == 1,
                (previous.remaining[actor] == count && previous.played[actor] == shown)
                    || (previous.remaining[actor] == priorCount - 1 && previous.played[actor] == nil),
                let omitted = uniqueReply(1), PlayRules.legal(shown, beating: []),
                !PlayRules.legal(shown, beating: round.rival) || previous.remaining[actor] == priorCount - 1
            else { return }
            var restored = round
            try restored.play(omitted)
            restored.inferredPlays.insert(restored.plays.count - 1)
            for _ in 0..<2 {
                restored.inferredPasses.insert(restored.plays.count)
                try restored.play([])
            }
            try restored.play(shown)
            round = restored
            consumed[actor] = shown
            consumed[next] = []
            consumed[actor.next(2)] = []
            return
        }
        // 刚减牌、点数被动效挡住时，至少要两帧相同余量和独立轮转证据。
        guard previous.remaining[actor] == count, previous.played[actor] == nil, e.played[actor] == nil,
            previous.turn == next || e.turn == next || previous.played[next] == [] || e.played[next] == [],
            let cards = uniqueReply(priorCount - count)
        else { return }
        try round.play(cards)
        round.inferredPlays.insert(round.plays.count - 1)
        consumed[actor] = cards
    }

    // 气泡可能在两帧之间消失。只有该家确实没少牌、仍需跟牌，且后面的座位
    // 已经开始行动，才可跨过这一手。单凭桌面清空、计时器消失或超时不补过。
    private func passedBetweenFrames(_ s: Seat, _ e: Evidence) -> Bool {
        guard !round.rival.isEmpty, e.turn != s, let count = round.remaining[s],
            e.remaining[s] == count, s != .me || e.hand == round.hand,
            e.played[s] == nil || e.played[s] == consumed[s]
        else { return false }
        for shift in 1...2 {
            let later = s.next(shift)
            guard let n = e.remaining[later], let expected = round.remaining[later] else { return false }
            if n == expected, e.turn == later,
                later != .me || (e.playing && e.rowEnabled && e.hand == round.hand)
            {
                return true
            }
            if let shown = e.played[later], !shown.isEmpty, n + shown.count == expected,
                later != .me || Pack.removing(shown, from: round.hand) == e.hand
            {
                return true
            }
            if later == .me, n < expected, !e.myControls, e.turn != .me,
                let diff = Pack.removing(e.hand, from: round.hand),
                PlayRules.legal(diff, beating: [])
            {
                return true
            }
            if n != expected { return false }
        }
        return false
    }

    private mutating func advance(_ e: Evidence, sent: SentMove?) throws {
        if e.settlement {
            // 王炸后两家都不能跟。JJ 有时直接跳到末张胜利动画，不会显示两个“不出”气泡。
            // 只在剩余手牌与最后公开的出牌完全吻合时补齐这段强制轮转。
            if round.phase == .play, e.hand.isEmpty, !round.hand.isEmpty, e.played[.me] == round.hand,
                round.rival == ["大王", "小王"], let lord = round.landlord,
                let last = round.plays.lastIndex(where: { !$0.isEmpty }), lord.next(last) == .me
            {
                for _ in 0..<2 where round.next != .me {
                    round.inferredPasses.insert(round.plays.count)
                    try round.play([])
                }
            }
            if let sent, sent.command == .play, round.hand == sent.cards {
                try confirm(e, sent)
            } else if round.phase == .play, let actor = round.next, let move = e.played[actor],
                !move.isEmpty, move.count == round.remaining[actor],
                actor == .me ? e.hand.isEmpty : e.remaining[actor] == 0
            {
                try? round.play(move)
            }
            round.ended = true
            return
        }
        if !e.issue.isEmpty { throw RoundError(e.issue) }
        if (e.bidding || !e.bids.isEmpty) && e.hand.count == 17
            && (round.phase == .end
                || (round.phase == .play && !round.plays.isEmpty && round.initial != e.hand))
        {
            replace(RoundState())
        }
        guard round.phase != .end else { return }
        if e.hand.isEmpty {
            if round.phase == .play, round.next == .me, !e.myControls, e.played[.me] == round.hand {
                try round.play(round.hand)
            }
            return
        }
        guard Pack.valid(e.hand) else { throw RoundError("手牌超出一副牌") }
        if round.phase == .waiting {
            if e.hand.count == 17, e.bidding || !e.bids.isEmpty {
                if let seat = firstBid(e) {
                    try round.start(seat, hand: e.hand, mode: "bid123")
                }
            }
            if round.first == nil && !e.bidding { try beginPlay(e) }
        }
        // 超时后客户端可能替本家出了别的牌。只按屏幕上的实际变化记账。
        if let sent, !e.managed { try confirm(e, sent) }
        while round.phase == .bid, let s = round.next, let v = e.bids[s] {
            try round.bid(v)
        }
        // 本家手动叫分或气泡被跳过时，按公开底牌重新锚定地主。只使用已经核实的
        // 17 + 3 张和两家余量，不把模型上次建议的分数当作发生过的叫分。
        if round.phase == .bid, !e.bidding, !e.doubling, e.hand.count == 20,
            e.bottom.count == 3, Pack.ordered(round.initial + e.bottom) == e.hand,
            e.remaining[.left] == 17, e.remaining[.right] == 17,
            e.landlord == nil || e.landlord == .me
        {
            try round.start(.me, hand: round.initial, mode: "pure")
        }
        // 取底动画可能先更新手牌，再翻出三张底牌。二者都出现时必须逐张相符。
        if round.phase == .reveal {
            if e.coveredDouble && e.bottom.isEmpty && e.hand == round.initial {
                round.blindOffer = true
                return
            }
            if !e.doubling && (e.remaining[round.landlord ?? .me] == 20 || !e.bottom.isEmpty) {
                round.blindOffer = false
            }
            var bottom = e.bottom
            if round.landlord == .me && e.hand.count == 20,
                let plus = Pack.removing(round.initial, from: e.hand)
            {
                if bottom.isEmpty { bottom = plus } else if plus != bottom { throw RoundError("新增的三张牌与底牌不符") }
            }
            if bottom.count == 3 {
                try round.reveal(bottom)
            } else if let lord = round.landlord, round.mode != "full", canStartWithoutKitty(e, lord: lord) {
                try round.beginWithoutBottom(e.hand + (e.played[.me] ?? []))
            }
        }
        // 已发送动作仍在等回读时，先确认手牌变化，避免补底牌本身被当成一次成功提交。
        if round.missingBottom && e.bottom.count == 3 && sent == nil {
            try round.recoverBottom(e.bottom)
        }
        if let s = round.landlord, let seen = e.landlord, seen != s {
            throw RoundError("地主标记与叫分记录不符")
        }
        if round.mode == "bid123" && round.plays.isEmpty && !e.coveredDouble
            && (e.doubling || !e.doubles.isEmpty)
        {
            round.mode = "full"
        }
        while round.phase == .double, let s = round.next, let v = e.doubles[s] { try round.double(v) }
        guard round.phase == .play, !e.doubling, !e.bidding else { return }

        for s in Seat.allCases where e.played[s] == nil { consumed.removeValue(forKey: s) }
        // 每个座位在同一幅图里最多产生一手。连续不出按座位和轮次分开记，
        // 同一座位再出相同点数，需有清空过牌区或余量再次减少的证据。
        for _ in 0..<3 {
            guard round.phase == .play, let s = round.next, let before = round.remaining[s] else { break }
            if passedBetweenFrames(s, e) {
                round.inferredPasses.insert(round.plays.count)
                try round.play([])
                consumed[s] = []
                continue
            }
            var move = e.played[s]
            if s == .me {
                if e.playing || e.turn == .me { break }
                if e.hand.count < before, let diff = Pack.removing(e.hand, from: round.hand) {
                    if let visible = move, visible != diff, consumed[s] != visible {
                        // 托管飞牌动画会先显示顺子的第一张，等完整的一手或可核对的手牌差集。
                        if e.managed { break }
                        throw RoundError("本家出牌与手牌变化不符")
                    }
                    move = diff
                } else if move != [] || e.playing {
                    break
                }
            }
            guard let cards = move else { break }
            if consumed[s] == cards {
                guard !cards.isEmpty, (s == .me ? e.hand.count : e.remaining[s]) == before - cards.count else {
                    break
                }
            }
            if let n = e.remaining[s], n != before - cards.count { break }
            if s == e.turn && !e.playing { break }
            try round.play(cards)
            consumed[s] = cards
        }
    }

    func block(_ e: Evidence) -> String? {
        if !e.issue.isEmpty { return e.issue }
        if round.phase == .end { return "本局结束，等待新一轮叫分" }
        if e.dragging { return "检测到手动拖选，松开后继续" }
        if e.managed { return "游戏正在托管，继续记牌；取消托管后恢复操作" }
        if round.phase == .waiting { return "正在确认牌局，检测到自由领出后会自动接续记牌" }
        if round.segmentCounts != nil { return "从本次领出继续记牌 · 缺少前序牌史，下一局恢复 Max" }
        if round.phase == .reveal {
            if e.coveredDouble && round.blindOffer && round.hand == e.hand { return nil }
            if e.playing || !e.played.isEmpty {
                if let lord = round.landlord, e.remaining[lord] == 20, !e.playing { return "等待底牌翻开" }
                return "正在核对底牌与三家余量"
            }
            return "等待翻开三张底牌"
        }
        guard e.hand == round.hand else {
            return "手牌读到 \(e.hand.count) 张，记录 \(round.hand.count) 张；请检查是否在拖牌"
        }
        if !e.bottom.isEmpty && !round.bottom.isEmpty && e.bottom != round.bottom { return "底牌与记录不一致" }
        // 多席余量同时变化时按行牌顺序指出第一个缺口，避免字典遍历顺序导致提示来回切换。
        for offset in 0..<3 {
            let s = (round.next ?? .me).next(offset)
            guard let n = e.remaining[s], n != round.remaining[s] else { continue }
            if let prior = round.remaining[s], n < prior, e.played[s] == nil {
                return s.label + "少了 \(prior-n) 张，正在读取桌面牌"
            }
            if let prior = round.remaining[s], let shown = e.played[s], prior > n + shown.count {
                return s.label + "少了 \(prior-n) 张，桌面显示 \(shown.count) 张。正在回查前后出牌"
            }
            return s.label + "余量变化，正在等待牌面和轮次同步"
        }
        guard round.next == .me else {
            if e.myControls { return "轮次与按钮不符，可能漏记了动作" }
            return "等待" + (round.next?.label ?? "其他玩家") + "行动"
        }
        if let turn = e.turn, turn != .me { return "等待本家倒计时" }
        switch round.phase {
        case .bid:
            guard e.bidding && !e.enabled.isEmpty else { return "等待本家叫分按钮" }
        case .double:
            guard e.doubling && !e.enabled.isEmpty else { return "等待本家加倍按钮" }
        case .play:
            guard e.playing && (e.rowEnabled || !e.enabled.isEmpty) else { return "等待本家出牌按钮" }
            if e.offered.contains(.pass) && round.rival.isEmpty && e.enabled.contains(.pass) {
                return "跟牌目标缺失，请检查上一手"
            }
        default: return "等待牌局"
        }
        return nil
    }
}
