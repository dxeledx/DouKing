import Foundation

// 排除动画坐标、计时器数值等与动作无关的像素，使同一手牌可跨帧核对。
struct Evidence: Equatable {
    var layout = TableLayout.classic
    var rules = RuleChoice.auto
    var unsupportedMode: String?
    var declarations = [Declaration]()
    var offer: TableChoice? {
        for item in offered { if case .choice(let k, _) = item { return k } }
        return nil
    }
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
    var forcedPass = false
    var soloLead = false
    var managed = false
    var dragging = false
    var coveredDouble = false
    var settlement = false
    var personalWin = false
    var finisher: Seat?
    var issue = ""
    var bidding: Bool {
        if let offer { return offer != .stake }
        return offered.contains {
            if case .bid = $0 { return true }
            return false
        }
    }
    var doubling: Bool {
        if let offer { return offer == .stake }
        return offered.contains {
            if case .double = $0 { return true }
            return false
        }
    }
    var playing: Bool { offered.contains(.play) || offered.contains(.pass) }
    var myControls: Bool { !offered.isEmpty }

    init() {}
    init(hand hits: [RankHit], table: TableRead, buttons: Buttons) {
        layout = buttons.layout
        rules = buttons.rules
        // 中途接入可能同时看到两份宣告。OCR 从左到右的顺序不能代表轮转，
        // 应先记叫地主再记抢地主，同一阶段则从当前行动者向前追溯。
        func sequence(_ event: Declaration) -> Int {
            let offset = table.turn.map { (event.seat.rawValue - $0.rawValue + 2) % 3 } ?? 0
            switch event.choice {
            case .call: return (event.value == 0 ? 0 : 3) + offset
            case .rob: return 6 + offset
            case .stake: return 9
            }
        }
        declarations = buttons.declarations.sorted { sequence($0) < sequence($1) }
        hand = Pack.ordered(hits.map(\.rank))
        bottom = Pack.ordered(table.bottom.map(\.rank))
        landlord = table.landlord
        remaining = table.remaining
        turn = table.turn
        bids = buttons.bids
        doubles = buttons.doubles
        enabled = Set(buttons.targets.keys)
        rowEnabled = buttons.rowEnabled || !enabled.isEmpty
        forcedPass = buttons.forcedPass
        soloLead = buttons.offered == [.play] && buttons.rowEnabled && buttons.clockVisible
            && (buttons.layout != .compact || (buttons.targets[.play]?.midX ?? 1) < 0.645)
        managed = buttons.managed
        coveredDouble = buttons.coveredDouble
        offered = buttons.offered.union(enabled)
        settlement = buttons.settlement
        personalWin =
            settlement && layout == .compact && hand.isEmpty
            && buttons.words.contains {
                $0.text == "胜利" && (0.30...0.70).contains($0.box.midX) && $0.box.midY < 0.45
            }
            && buttons.words.contains { ["继续游戏", "再来一局", "本局结算"].contains($0.text) }
        // 末手的旋转动画有时遮住牌角。只有角标确实落在对应出牌区，
        // 且该席余量归零或本家手牌消失时才记录谁出完。能否还原末手另按轮次和整手牌型判断。
        if settlement {
            var sides = Set<Seat>()
            for word in buttons.words where word.text == "胜利" && word.score >= 0.70 {
                let x = word.box.midX
                let y = word.box.midY
                if (0.18...0.44).contains(y) {
                    if (0.18...0.43).contains(x), remaining[.left] == 0 { sides.insert(.left) }
                    if (0.57...0.84).contains(x), remaining[.right] == 0 { sides.insert(.right) }
                } else if (0.44...0.70).contains(y), (0.39...0.68).contains(x), hand.isEmpty,
                    (remaining[.left] ?? 0) > 0, (remaining[.right] ?? 0) > 0
                {
                    sides.insert(.me)
                }
            }
            if sides.count == 1 { finisher = sides.first }
        }
        for (s, row) in table.played where !row.isEmpty {
            if row.contains(where: { $0.rank == "?" || $0.score < 0.64 }) {
                issue = s.label + "出牌未读清"
            }
            played[s] = Pack.ordered(row.map(\.rank))
        }
        for s in buttons.passes.union(table.passes) {
            if played[s] != nil { issue = s.label + "的牌面与不出同时出现" } else { played[s] = [] }
        }
        unsupportedMode = TableProfile.unsupported(buttons.words) ?? (rules == .singleWild ? "单癞子" : nil)
        if let name = unsupportedMode {
            issue = "识别到" + name + "，当前按专用规则隔离，暂停普通局操作"
        } else if buttons.blocked
            && buttons.words.contains(where: {
                $0.text == "超级加倍" && $0.box.width > 0.25 && abs($0.box.midX - 0.5) < 0.09
            })
        {
            issue = "等待加倍动画结束"
        } else if buttons.blocked || buttons.words.contains(where: { $0.text.contains("再看一次") }) {
            issue = "牌桌有遮挡，等待操作行恢复"
        }
        if rules == .score && (offer == .call || offer == .rob) {
            issue = "牌桌使用叫抢，请选择自动识别或三人叫抢"
        } else if rules == .contest && bidding && offer == nil {
            issue = "牌桌使用叫分，请选择自动识别或三人叫分"
        }
        if [bidding, doubling, playing].filter({ $0 }).count > 1 { issue = "操作阶段不明确" }
        if issue.isEmpty && (hits.contains(where: { !$0.usable }) || !Pack.valid(hand)) {
            if offer == .stake && ![17, 20].contains(hand.count) {
                issue = "正在取底，等待手牌落位"
            } else if !myControls,
                buttons.words.contains(where: {
                    $0.text.uppercased().contains("JOKER") && (0.41...0.65).contains($0.box.midY)
                })
            {
                issue = "正在核对王的出牌动画"
            } else {
                issue = "手牌点数未确认，正在重读"
            }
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
    var closesGame = false

    // 上一手的领出者此时还在倒计时，结算一到，轮转中间至多缺另一名对手的一次过牌。
    // 不可越过本家操作，也不能凭胜负标题猜末手点数。
    func finishedRound() -> RoundState? {
        guard closesGame, before.phase == .play, before.next != .me, seat != .me,
            !cards.isEmpty, cards.count == before.remaining[seat] else { return nil }
        var state = before
        if state.next != seat {
            guard state.next?.next() == seat, !state.rival.isEmpty else { return nil }
            state.inferredPasses.insert(state.plays.count)
            guard (try? state.play([])) != nil else { return nil }
        }
        let index = state.plays.count
        guard (try? state.play(cards)) != nil, state.finisher == seat else { return nil }
        state.replayedPlays.insert(index)
        state.ended = true
        return state
    }
}

struct SentMove {
    var command: Command
    var cards: [String]
    var before: RoundState
    func confirmed(by after: RoundState) -> Bool {
        // 跨整轮续接的快照只证明局面已推进，不能把新快照的首张牌当作之前点击的回执。
        guard before.initial == after.initial, before.snapshot == after.snapshot else { return false }
        switch command {
        case .choice(let k, let n):
            let item = Declaration(seat: .me, choice: k, value: n)
            return !before.declarations.contains(item) && after.declarations.contains(item)
        case .bid(let n): return after.bids.dropFirst(before.bids.count).first == n
        case .double(let n): return after.doubles.dropFirst(before.doubles.count).first == n
        case .play, .pass: return after.plays.dropFirst(before.plays.count).first == cards
        }
    }
}

struct RoundObserver {
    var round = RoundState()
    private var consumed = [Seat: [String]]()
    private var pendingStakes = [Declaration]()

    // 画面的行动者仅用于界面提示。模型座位、过牌推断和点击资格始终由完整牌史独立核验。
    func visibleTurn(_ e: Evidence?) -> Seat? {
        guard round.phase == .play, let e, e.layout == .compact, !e.settlement, !e.managed,
            !e.dragging, e.issue.isEmpty, let actor = e.turn
        else { return round.next }
        if actor == .me { return e.playing && e.rowEnabled ? .me : round.next }
        return e.myControls ? round.next : actor
    }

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

    // 只允许在确知本家仍为起手时接入固定地主局。中途接入另走双帧核对的快照流程。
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
        case .choice: return  // 叫抢和同时加倍在 advanceContest 中按座位核对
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

    func waitingReason(_ e: Evidence) -> String {
        if round.phase == .play, round.next == .me, !e.myControls, e.hand.count < round.hand.count {
            return "正在核对出牌动画"
        }
        return "等待同一手牌或余量确认"
    }

    // 关键帧可以先推进局面并启动推理。若出牌同时有独立的余量变化佐证，
    // 不必等下一幅完全一样的桌面；没有余量时仍需该座位的牌面在相邻帧重复。
    mutating func ingest(
        _ e: Evidence, previous: Evidence?, sent: SentMove?, live: Bool, recovered: BurstMove? = nil
    ) throws -> Bool {
        let before = round
        var candidate = self
        if live, sent == nil, e.settlement, let recovered, recovered.before == before,
            let finished = recovered.finishedRound(),
            e.finisher == nil || e.finisher == recovered.seat
        {
            replace(finished)
            return true
        }
        // 飞出的牌会暂时压住仍在手里的牌角。第一幅非法差集既不能扣牌，也无需请用户校正。
        if live, before.phase == .play, before.next == .me, !e.myControls, e.turn == nil,
            !e.dragging, !e.settlement, !e.hand.isEmpty, e.hand.count < before.hand.count,
            e.played[.me] == nil, previous?.hand != e.hand, e.issue.isEmpty,
            let diff = Pack.removing(e.hand, from: before.hand), !before.safePlay(diff)
        {
            return false
        }
        if live, before.phase == .end, let previous, e.playing, previous.playing,
            !e.settlement, !e.hand.isEmpty, previous.hand == e.hand, previous.remaining == e.remaining,
            e.hand != before.hand || e.bottom != before.bottom
        {
            // 固定地主场可能跳过整个叫牌阶段。结算后再次出现稳定的本家操作行才换局。
            var fresh = RoundObserver()
            if try fresh.ingest(e, previous: previous, sent: nil, live: true), fresh.round.phase == .play {
                self = fresh
                return true
            }
            return false
        }
        // 若两帧都已回到本家、桌面张数真的减少且当前目标可验证，旧提交已经不能重发。
        // 优先按完整一轮追补，跨过多轮时保留公开牌面，不让上一手的回执占用新的倒计时。
        if live, let sent, sent.before == before, let previous,
            sent.command == .play || sent.command == .pass, before.phase == .play,
            before.next == .me, e.remaining != before.remaining,
            candidate.resumeFromTable(e, previous: previous)
        {
            if let actual = Pack.removing(e.hand, from: before.hand), actual == sent.cards,
                before.safePlay(actual)
            {
                var exact = self
                if (try? exact.round.play(actual)) != nil {
                    exact.consumed[.me] = actual
                    if actual.isEmpty { exact.round.inferredPasses.insert(before.plays.count) }
                    if (try? exact.advance(e, sent: nil)) != nil, exact.round.hand == e.hand,
                        exact.round.remaining == e.remaining, exact.round.next == .me,
                        exact.round.rival == candidate.round.rival, exact.block(e) == nil
                    {
                        candidate = exact
                        candidate.consumed = e.played
                    }
                }
            }
            self = candidate
            return true
        }
        // 一手顺子飞向桌面时，第一张会先落到出牌区。若它恰是手牌差集的一部分，
        // 等下一帧再确认整手，不把动画中的单张当作一手，也不报牌史冲突。
        if live, !e.settlement, !e.dragging, !e.myControls, before.phase == .play,
            let visible = e.played[.me], !visible.isEmpty, !e.hand.isEmpty,
            let diff = Pack.removing(e.hand, from: before.hand), visible.count < diff.count,
            Pack.removing(visible, from: diff) != nil,
            previous?.hand != e.hand
        {
            return false
        }
        do {
            if live, sent == nil {
                candidate.repairInferredPass(e)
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
                if e.issue.isEmpty, !e.dragging, !e.managed, previous.played == e.played,
                    previous.remaining == e.remaining
                {
                    candidate.round.resolveVisible(e)
                }
                try candidate.recoverNextLead(e, after: previous)
                try candidate.recoverReply(e, after: previous)
                if candidate.round == before { candidate.bridgeSingle(e, after: previous) }
            }
            try candidate.advance(e, sent: sent, previous: previous)
        } catch {
            // 一帧中的旧动作和新动作有冲突时，先回滚事务，再尝试用两张一致的新画面重建。
            guard live, sent == nil, let previous, before.phase == .play else { throw error }
            candidate = self
            guard candidate.resumeFromTable(e, previous: previous) else { throw error }
        }
        // 本家已经少牌，操作行又回到本家，说明中间至少跨过了一次本人出牌。
        // 此时单独记下对家的新牌会重复扣减，下一帧就无法再按原余量续接。
        // 先保留旧状态，等同一回合再次出现，整段一起恢复。
        if live, sent == nil, before.phase == .play, e.playing, e.turn == .me,
            !e.dragging, !e.managed, !e.settlement, !e.hand.isEmpty,
            e.hand.count < before.hand.count, candidate.round.hand != e.hand,
            Pack.removing(e.hand, from: before.hand) != nil
        {
            guard let previous else { return false }
            candidate = self
            guard candidate.resumeFromTable(e, previous: previous) else { return false }
        } else if live, sent == nil, let previous {
            if candidate.round.phase == .waiting
                || (candidate.round.phase != .play && candidate.round.phase != .end && e.playing)
            {
                _ = candidate.resumeFromTable(e, previous: previous)
            } else if candidate.round == before, before.phase == .play, e.turn == .me, e.playing,
                e.hand == previous.hand, e.remaining == previous.remaining,
                e.played == previous.played, e.bottom == previous.bottom,
                e.remaining != before.remaining || before.next != .me
            {
                // 连续两帧的牌列、余量与本家操作行一致后即可恢复，倒计时闪烁不必重新计时。
                _ = candidate.resumeFromTable(e, previous: previous)
            }
        }
        if live, sent == nil, let previous {
            candidate.checkBottom(e, after: previous)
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
        // 从中盘接入时，当前操作行上方的“不出”可能来自上一轮。把已和余量
        // 对齐的可见气泡标记为已消费，出牌回执里的残影不能再替下家过一次。
        if after.phase == .play, after.next == .me, e.playing, e.turn == .me, after.hand == e.hand {
            for seat in [Seat.left, .right] where e.remaining[seat] == after.remaining[seat] {
                if let action = e.played[seat] { candidate.consumed[seat] = action }
            }
        }
        // 上一圈的“不出”可能短暂消失，又在下一家出牌前重新出现。只要此时仍是
        // 别人的倒计时，这个气泡就是旧动作，尤其不能等对方新牌落下后替自己过牌。
        if e.layout == .compact, after.phase == .play, let actor = e.turn, actor == after.next,
            e.issue.isEmpty, e.hand == after.hand
        {
            for seat in Seat.allCases
            where seat != actor && e.played[seat] == []
                && e.remaining[seat] == after.remaining[seat]
            {
                candidate.consumed[seat] = []
            }
        }
        self = candidate
        return true
    }

    // 已进入出牌阶段后底牌不会变。只允许在同一局的两张本家操作画面中，
    // 当前手牌、余量、跟牌目标都确定时，将单个冲突的底牌降为未知；整组变动仍拦截。
    private mutating func checkBottom(_ e: Evidence, after previous: Evidence) {
        guard round.mode == "pure", round.next == .me, round.phase == .play, !round.plays.isEmpty,
            !round.missingBottom, round.bottom.count == 3, e.bottom.count == 3,
            e.bottom != round.bottom, e.played == previous.played, e.bottom == previous.bottom
        else { return }
        for frame in [previous, e] {
            guard frame.layout == .compact, frame.issue.isEmpty, !frame.managed, !frame.dragging,
                !frame.settlement, frame.turn == .me, frame.playing, frame.rowEnabled,
                frame.hand == round.hand, frame.remaining == round.remaining,
                frame.landlord == nil || frame.landlord == round.landlord
            else { return }
        }
        let seen = Pack.counts(e.bottom)
        let saved = Pack.counts(round.bottom)
        guard Pack.ranks.reduce(0, { $0 + min(seen[$1, default: 0], saved[$1, default: 0]) }) == 2 else {
            return
        }
        if round.rival.isEmpty {
            guard e.soloLead, previous.soloLead else { return }
        } else {
            guard e.enabled.contains(.pass), previous.enabled.contains(.pass),
                let last = round.plays.lastIndex(where: { !$0.isEmpty }),
                let seat = round.leadSeat?.next(last), e.played[seat] == round.rival
            else { return }
        }
        round.suspendBottom(alternate: e.bottom)
    }

    // 计时器可能在牌落桌之前跳到下一家。若前两手里存在误推断的过牌，且当前
    // 牌列能精确解释对应余量，则从该手回滚并重放。不能越过本人已经做出的动作，
    // 也不能用回查改动已实读的牌或覆盖一次真实的再领出。
    private mutating func repairInferredPass(_ e: Evidence) {
        guard round.phase == .play, !round.inferredPasses.isEmpty, let lead = round.leadSeat,
            !e.dragging, !e.managed, !e.settlement, !e.bidding, !e.doubling, e.issue.isEmpty,
            e.hand == round.hand, e.bottom.isEmpty || e.bottom == round.bottom,
            e.landlord == nil || round.landlord == nil || e.landlord == round.landlord,
            round.possibleHistories.isEmpty
        else { return }
        for index in round.plays.indices.suffix(2) where round.inferredPasses.contains(index) {
            let seat = lead.next(index)
            guard seat != .me, seat != e.turn, round.plays[index].isEmpty,
                let shown = e.played[seat], !shown.isEmpty, let n = e.remaining[seat],
                n + shown.count == round.remaining[seat],
                e.turn == seat.next() || (e.turn == .me && e.playing && e.rowEnabled),
                (index + 1..<round.plays.count).allSatisfy({ i in
                    let following = lead.next(i)
                    return following != .me && e.played[following] == round.plays[i]
                        && e.remaining[following] == round.remaining[following]
                })
            else { continue }
            var verified = round
            while verified.plays.count > index { verified.undo() }
            do {
                try verified.play(shown)
                for later in round.plays.dropFirst(index + 1) { try verified.play(later) }
            } catch { continue }
            guard verified.remaining[seat] == n, verified.hand == e.hand else { continue }
            verified.inferredPasses = round.inferredPasses.subtracting([index])
            verified.inferredPlays = round.inferredPlays
            verified.replayedPlays = round.replayedPlays.union([index])
            round = verified
            consumed[seat] = shown
            return
        }
    }

    // 倒计时已经轮到本家时，检查对手是否有一张牌完全落在采样间隙中。
    // 只接受两帧同样的手牌、余量和跟牌目标，且只有一席少牌的情形。
    // 对手连续领出时，先补齐轮次，再保留所有可能的单张，不把其中之一写成实读点数。
    private mutating func bridgeSingle(_ e: Evidence, after previous: Evidence) {
        guard round.phase == .play, round.segmentCounts == nil, !round.missingBottom,
            e.remaining == previous.remaining, e.hand == previous.hand, e.hand == round.hand,
            e.remaining[.me] == round.hand.count, e.enabled.contains(.pass),
            e.played == previous.played, e.played[.me]?.isEmpty != false
        else { return }
        for f in [previous, e] {
            guard f.issue.isEmpty, !f.settlement, !f.managed, !f.dragging, f.playing, f.rowEnabled,
                f.turn == .me, !f.doubling, !f.bidding,
                f.bottom.isEmpty || f.bottom == round.bottom,
                f.landlord == nil || f.landlord == round.landlord
            else { return }
        }
        for seat in [Seat.left, .right] {
            let other: Seat = seat == .left ? .right : .left
            guard let n = e.remaining[seat], let original = round.remaining[seat], n > 0,
                e.remaining[other] == round.remaining[other], e.played[seat] != [],
                original - n == 1 + (e.played[seat]?.count ?? 0)
            else { continue }
            var restored = round
            let visible = e.played[seat] ?? []
            if let row = e.played[other], !row.isEmpty, consumed[other] != row {
                guard let last = restored.plays.lastIndex(where: { !$0.isEmpty }),
                    restored.leadSeat?.next(last) == other, restored.plays[last] == row
                else { continue }
            }
            do {
                // 如果对方是刚刚领过牌的一家，另两家没有减牌，说明它已经重新拿到牌权。
                for _ in 0..<2 where restored.next != seat {
                    restored.inferredPasses.insert(restored.plays.count)
                    try restored.play([])
                }
                guard restored.next == seat else { continue }
                try restored.missedSingle()
                if !visible.isEmpty {
                    for _ in 0..<2 {
                        restored.inferredPasses.insert(restored.plays.count)
                        try restored.play([])
                    }
                    try restored.play(visible)
                }
                if restored.next == .left && e.played[.left]?.isEmpty != false {
                    if e.played[.left] == nil { restored.inferredPasses.insert(restored.plays.count) }
                    try restored.play([])
                }
                guard restored.next == .me, restored.remaining == e.remaining, restored.hand == e.hand,
                    !restored.rival.isEmpty
                else { continue }
                round = restored
                consumed = e.played
                return
            } catch { continue }
        }
    }

    // 先尝试精确补牌。多手缺失时保留确定的地主、已出点数和每家实际余量，
    // 将当前可见的领出或跟牌作为短历史重放。任何估计的点数都不写回已确认的牌史。
    private mutating func resumeFromTable(_ e: Evidence, previous: Evidence) -> Bool {
        let attached = round.phase == .play
        guard e.hand == previous.hand, e.remaining == previous.remaining, e.remaining[.me] == e.hand.count,
            e.played == previous.played, e.bottom == previous.bottom,
            e.enabled.contains(.pass) == previous.enabled.contains(.pass),
            (1...20).contains(e.hand.count), Pack.valid(e.hand),
            let left = e.remaining[.left], let right = e.remaining[.right],
            (1...20).contains(left), (1...20).contains(right)
        else { return false }
        for f in [previous, e] {
            guard f.issue.isEmpty, !f.managed, !f.dragging, !f.settlement, f.turn == .me,
                f.rowEnabled, f.offered.contains(.play) || f.forcedPass,
                f.offered.contains(.pass) || f.soloLead,
                !f.bidding, !f.doubling
            else { return false }
        }
        let bottom = e.bottom.isEmpty && attached ? round.bottom : e.bottom
        let overSeventeen = Seat.allCases.filter { (e.remaining[$0] ?? 0) > 17 }
        let owner = round.landlord ?? e.landlord ?? (overSeventeen.count == 1 ? overSeventeen.first : nil)
        // 投屏可能看不到底牌栏。此时只在地主身份有依据、三家牌量和当前要压的牌
        // 都已核对时续接。身份和底牌同时缺失时不把两层假设叠加起来操作。
        guard bottom.count == 3 || (bottom.isEmpty && owner != nil),
            !attached || round.bottom.isEmpty || bottom == round.bottom,
            previous.landlord == nil || owner == nil || previous.landlord == owner,
            e.landlord == nil || owner == e.landlord
        else {
            return false
        }
        if attached {
            guard Pack.removing(e.hand, from: round.hand) != nil,
                Seat.allCases.allSatisfy({ (e.remaining[$0] ?? 99) <= (round.remaining[$0] ?? -1) }),
                e.remaining != round.remaining,
                e.landlord == nil || round.landlord == nil || e.landlord == round.landlord
            else { return false }
        } else {
            guard left + right + e.hand.count < 54,
                owner != nil || (e.hand.count <= 16 && left + right + e.hand.count < 50)
            else { return false }
        }
        var counts = e.remaining
        var leader = Seat.me
        var suffix = [[String]]()
        if e.enabled.contains(.pass) {
            if let row = e.played[.left], !row.isEmpty {
                leader = .left
                suffix = [row]
            } else if let row = e.played[.right], !row.isEmpty,
                e.played[.left] == [] || (attached && left == round.remaining[.left])
            {
                leader = .right
                suffix = [row, []]
            } else {
                return false
            }
            guard let row = suffix.first, PlayRules.legal(row, beating: []) else { return false }
            counts[leader, default: 0] += row.count
            // 领出牌若已记过，不能把残留在桌面的同一手再加进新快照。
            if attached, let prior = round.remaining[leader], counts[leader, default: 0] > prior {
                return false
            }
        } else if e.played.values.contains(where: { !$0.isEmpty }) {
            return false
        }
        var spent = round.snapshot?.spent ?? Array(repeating: [String](), count: 3)
        if attached {
            for seat in Seat.allCases {
                spent[seat.rawValue] += round.played(seat).filter { $0 != "?" }
            }
            spent[0] += Pack.removing(e.hand, from: round.hand) ?? []
        }
        let start = Seat.allCases.map { counts[$0] ?? 0 }
        let possibleOwners = owner.map { [$0] } ?? Seat.allCases
        guard
            possibleOwners.contains(where: { lord in
                Seat.allCases.allSatisfy { seat in
                    start[seat.rawValue] + spent[seat.rawValue].count <= (seat == lord ? 20 : 17)
                }
            }), Pack.valid(e.hand + spent.flatMap { $0 } + suffix.flatMap { $0 })
        else { return false }
        let snapshot = ResumeSnapshot(
            counts: start, leader: leader.rawValue, landlord: owner?.rawValue, spent: spent)
        var next = RoundState(
            initial: e.hand, mode: "snapshot", bottom: bottom, segmentCounts: counts, snapshot: snapshot)
        next.savedHistory = Array(round.history.suffix(162))
        do { for move in suffix { try next.play(move) } } catch { return false }
        guard next.next == .me, next.remaining == e.remaining, next.hand == e.hand else { return false }
        round = next
        consumed = e.played
        return true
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
                        round.leadSeat?.next(last) == seat,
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
    private func passedBetweenFrames(_ s: Seat, _ e: Evidence, previous: Evidence?) -> Bool {
        guard !round.rival.isEmpty, e.turn != s, let count = round.remaining[s],
            e.remaining[s] == count, s != .me || e.hand == round.hand,
            e.played[s] == nil || e.played[s] == consumed[s]
        else { return false }
        for shift in 1...2 {
            let later = s.next(shift)
            guard let n = e.remaining[later], let expected = round.remaining[later] else { return false }
            // 真实的本家操作行是独立证据。对手时钟则须在两张连续画面出现在同一席，
            // 且被跳过的玩家张数未变。后方出现了新牌和相应减牌时仍可直接按牌面补齐。
            let confirmedTimer =
                e.layout != .compact || later == .me
                || (previous?.turn == later && previous?.remaining[s] == count && previous?.hand == e.hand
                    && previous?.issue.isEmpty == true)
            if n == expected, e.turn == later, confirmedTimer,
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

    // 同一张画面可能同时保留两家的上一条宣告。仅记录实读动作，不能将抢地主
    // 折算为某一次真实叫分，也不能因未见最后一声“不抢”就永久停在开局。
    private mutating func advanceContest(_ e: Evidence, sent: SentMove?) throws -> Bool {
        let starts = e.offer == .call || e.offer == .rob
        let visible = e.declarations.contains { $0.choice != .stake }
        let opening = e.hand.count == 17 && !e.playing && e.bottom.isEmpty && (starts || visible)
        if opening,
            round.phase == .end
                || ((round.phase == .play || round.mode == "auction") && round.initial != e.hand && starts)
        {
            replace(RoundState())
        }
        if opening, round.phase == .waiting {
            round = RoundState(first: e.declarations.first?.seat ?? .me, initial: e.hand, mode: "auction")
        }
        guard
            round.mode == "auction" || e.offer == .stake || round.offer == .stake
                || (round.isContest && round.plays.isEmpty && !e.declarations.isEmpty)
        else { return false }
        if !round.plays.isEmpty { return false }
        // 对手动画可能在一次采集间隔内结束，直接从“叫”跳到“抢”。
        // 先核实之前一次已投递的选择，再载入当前按钮，避免覆盖上一轮回执。
        if let sent, case .choice(let kind, let v) = sent.command,
            sent.before == round, e.offer != kind,
            e.declarations.contains(where: { $0.seat == .me && $0.choice == kind }) || e.playing
                || (kind != .stake && e.bottom.count == 3) || (kind == .call && e.offer == .rob)
                || e.turn == .right || e.turn == .left
        {
            let actual = e.declarations.first { $0.seat == .me && $0.choice == kind }
            round.record(actual ?? Declaration(seat: .me, choice: kind, value: v))
            round.offer = nil
        }
        if round.mode == "auction", starts, e.hand == round.initial { round.offer = e.offer }
        // 其他两人可在同一倒计时内先后选择加倍。暂存其宣告，不能由此重建本家的
        // 操作机会，更不能清除正在等回执的请求并再点一次。
        if e.offer != .stake {
            for item in pendingStakes { round.record(item) }
            pendingStakes = []
        }
        for event in e.declarations where event.choice != .stake || round.landlord != nil || e.bottom.count == 3
        {
            if event.choice == .stake, e.offer == .stake, event.seat != .me {
                if !pendingStakes.contains(event) { pendingStakes.append(event) }
                continue
            }
            if event.seat == .me && event.choice == e.offer { continue }
            round.record(event)
            if event.seat == .me && event.choice == round.offer { round.offer = nil }
        }
        if round.mode == "auction", !starts, !e.myControls, e.turn == .right || e.turn == .left {
            round.offer = nil
        }
        if round.mode == "auction" || (e.offer == .stake && round.phase != .play && round.offer == nil) {
            var opening = e
            opening.offered = []
            opening.enabled = []
            opening.doubles = [:]
            if e.hand.count == 20, round.initial.count == 17,
                let extra = Pack.removing(round.initial, from: e.hand)
            {
                if !e.bottom.isEmpty && e.bottom != extra { throw RoundError("取底差集与三张底牌不一致") }
                opening.bottom = extra
            }
            // 同时加倍一定发生在取底之后、第一次出牌之前。头像动效可能遮住一侧余量。
            // 仅当亮底、地主与手牌张数相符时补齐缺失项，任何实读冲突都保留。
            if e.offer == .stake, opening.bottom.count == 3, e.played.isEmpty,
                let lord = e.landlord ?? (e.hand.count == 20 ? Seat.me : nil),
                e.hand.count == (lord == .me ? 20 : 17)
            {
                for side in [Seat.left, .right] where opening.remaining[side] == nil {
                    opening.remaining[side] = lord == side ? 20 : 17
                }
            }
            if let lord = openingCounts(opening),
                opening.bottom.count == 3 || (e.playing && canStartWithoutKitty(e, lord: lord))
            {
                guard opening.landlord == nil || opening.landlord == lord else {
                    throw RoundError("地主标记与起手张数不符")
                }
                opening.landlord = lord
                if e.playing {
                    opening.offered = e.offered
                    opening.enabled = e.enabled
                }
                let announced = round.declarations
                let previousHand = round.initial
                if round.mode == "bid123", round.landlord == lord, round.phase == .reveal,
                    opening.bottom.count == 3
                {
                    try round.reveal(opening.bottom)
                } else {
                    try beginPlay(opening)
                }
                if !previousHand.isEmpty && previousHand.count == 17 && round.initial != previousHand {
                    throw RoundError("取底后手牌与起手记录不符")
                }
                round.declarations = announced
            }
        }
        if round.mode == "auction" { return true }
        if e.offer == .stake && round.landlord != nil && round.bottom.count == 3 {
            if !round.declarations.contains(where: { $0.seat == .me && $0.choice == .stake }) {
                round.offer = .stake
            }
            return true
        }
        if round.offer == .stake {
            if e.playing || e.declarations.contains(where: { $0.choice == .stake && $0.seat == .me })
                || e.played.values.contains(where: { !$0.isEmpty }) || e.turn != nil
            {
                round.offer = nil
            } else {
                return true
            }
        }
        return false
    }

    private mutating func advance(_ e: Evidence, sent: SentMove?, previous: Evidence? = nil) throws {
        if e.settlement {
            // 末手有时被“胜利”动效遮住。本人为地主、能整手领出且两对手牌量未变，
            // 或仅剩一张直接进入个人结算时，才能按剩余手牌还原，始终标记为推断。
            let verifiedFinish =
                e.finisher == .me
                && [Seat.left, .right].allSatisfy {
                    e.remaining[$0] != nil && e.remaining[$0] == round.remaining[$0]
                }
            if round.phase == .play, round.landlord == .me, round.next == .me, e.hand.isEmpty,
                verifiedFinish || (e.personalWin && round.hand.count == 1),
                round.rival.isEmpty, e.played[.me] == nil, round.safePlay(round.hand)
            {
                let last = round.hand
                try round.play(last)
                round.inferredPlays.insert(round.plays.count - 1)
                round.ended = true
                return
            }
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
            if round.phase == .play, let finisher = e.finisher, round.finishBadge == nil {
                round.finishBadge = finisher
            }
            round.ended = true
            return
        }
        // 最后一张已确认后，结算动画或奖励图标可能被当成残缺的手牌。旧牌局已封账，
        // 只有新发牌、叫抢或可验证的中途接回才需要再检查手牌点数。
        if round.phase == .end, !e.myControls, !e.bidding, e.bids.isEmpty,
            !e.declarations.contains(where: { $0.choice != .stake }) { return }
        if !e.issue.isEmpty { throw RoundError(e.issue) }
        // 重玩同一副牌时起手点数可能完全相同，结算页也可能被跳过。完整的本家叫牌行、
        // 17 张起手和未亮底共同证明换局，孤立的“不叫”气泡不能清掉正在跟踪的牌史。
        if round.phase == .play, !round.plays.isEmpty || round.snapshot != nil,
            e.bidding, e.rowEnabled, !e.enabled.isEmpty, e.turn == .me, !e.managed, !e.dragging,
            e.hand.count == 17, e.bottom.isEmpty, e.landlord == nil, e.played.isEmpty,
            e.remaining.values.allSatisfy({ $0 == 17 })
        {
            replace(RoundState())
        }
        if try advanceContest(e, sent: sent) { return }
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
            // 取底动画有时先亮底牌，手牌仍为起始的 17 张，不能把三张底牌当作刚出掉的牌。
            if round.landlord == .me && e.hand == round.initial && !e.playing && !e.doubling
                && !e.coveredDouble && e.remaining[.me] == 17 && e.played[.me] == nil
            {
                return
            }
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
            if round.disputedBottom.isEmpty {
                try round.recoverBottom(e.bottom)
            } else if e.bottom == round.disputedBottom, previous?.bottom == e.bottom,
                previous?.issue.isEmpty == true, !e.dragging, !e.managed
            {
                // 未能合法重放原读数时仍保留缺底牌模式，避免在两种错误读数之间抖动。
                try? round.recoverBottom(e.bottom)
            }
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
            if passedBetweenFrames(s, e, previous: previous) {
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
        if round.phase == .end { return "本局结束，等待新一轮叫分" }
        if !e.issue.isEmpty { return e.issue }
        if e.dragging { return "检测到手动拖选，松开后继续" }
        if e.managed { return "客户端托管中，仍在记牌" }
        if round.phase == .waiting { return "等待清晰的手牌、余量和本家操作按钮" }
        // “只接管出牌”也覆盖亮底前出现的单个加倍键。
        if e.rules == .play && (round.phase != .play || e.bidding || e.doubling) {
            return "已选择只接管出牌，继续记录开局"
        }
        if round.mode == "auction" && round.offer == nil { return "等待叫抢结果和三家余量" }
        if round.phase == .reveal {
            if e.coveredDouble && round.blindOffer && round.hand == e.hand { return nil }
            if e.playing || !e.played.isEmpty {
                if let lord = round.landlord, e.remaining[lord] == 20, !e.playing { return "等待底牌翻开" }
                return "正在核对底牌与三家余量"
            }
            return "等待翻开三张底牌"
        }
        if let offer = round.offer {
            guard e.offer == offer, e.hand == round.hand, e.rowEnabled,
                e.offered.contains(.choice(offer, 0)), e.offered.contains(.choice(offer, 1))
            else { return "等待" + offer.title + "按钮" }
        } else if e.offer != nil {
            return "等待叫抢和加倍记录同步"
        }
        guard e.hand == round.hand else {
            if e.hand.count == round.hand.count { return "手牌点数有变化，正在复核" }
            return "手牌 \(round.hand.count) → \(e.hand.count) 张，正在核对本家出牌"
        }
        if !e.bottom.isEmpty && !round.bottom.isEmpty && e.bottom != round.bottom { return "底牌与记录不一致" }
        // 多席余量同时变化时按行牌顺序指出第一个缺口，避免字典遍历顺序导致提示来回切换。
        for offset in 0..<3 {
            let s = (round.next ?? .me).next(offset)
            guard let n = e.remaining[s], n != round.remaining[s] else { continue }
            if let prior = round.remaining[s], n < prior, e.played[s] == nil {
                return s.label + "余量减少 \(prior-n) 张，正在读取桌面牌"
            }
            if let prior = round.remaining[s], let shown = e.played[s], prior > n + shown.count {
                return s.label + "余量减少 \(prior-n) 张，桌面显示 \(shown.count) 张。正在回查前后出牌"
            }
            return s.label + "余量变化，正在等待牌面和轮次同步"
        }
        guard round.next == .me else {
            if e.myControls { return "已看到本家按钮，正在核对上一手" }
            if let actor = visibleTurn(e), actor != round.next {
                return actor.label + "正在计时，正在核对上一手"
            }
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
                return "已看到跟牌按钮，等待读清对手出牌"
            }
        default: return "等待牌局"
        }
        return nil
    }
}
