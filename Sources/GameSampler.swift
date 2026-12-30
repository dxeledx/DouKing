import CoreGraphics
import Foundation

// 仅在主线程观察已进入识别管线的画面，不向共享流请求额外帧，不改变模型或输入状态。
final class GameSampler {
    private struct Snapshot {
        let image: CGImage
        let scene: Scene
        let regions: [String: CGRect]
        let stable: Bool
        let automatic: Bool
        let captured: TimeInterval
        let recognized: TimeInterval
        var id: Int?
    }

    var model: PlayModel
    var rematchPlan = RematchPlan()
    private let store: SampleStore
    private let sessionID: String
    private var gameID = ""
    private var seq = 0
    private var frameCount = 0
    private var latest: Snapshot?
    private var lastSaved: Scene?
    private var lastSavedTime = -Double.infinity
    private var lastConflict = ""
    private var lastRequest: (token: Int, frame: Int, time: TimeInterval, state: RoundState)?
    private var lastClick: (seq: Int, move: SentMove, token: Int?)?
    private var state = RoundState()
    private var sawSettlement = false
    private var savedScore = false
    private var savedNext = false
    private var savedDialogs = Set<String>()
    private var endCaptures = 0
    private var firstResultAt: TimeInterval?
    private var currentStable = false
    private var lastErrorTime = -Double.infinity
    var active: Bool { !gameID.isEmpty }
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var wall: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    init(store: SampleStore, sessionID: String = UUID().uuidString, model: PlayModel = .selected) {
        self.model = model
        self.store = store
        self.sessionID = sessionID
    }

    private func row(_ event: String, frame: Int? = nil) -> SampleEvent {
        seq += 1
        return SampleEvent(
            sessionID: sessionID, gameID: gameID, seq: seq, timeMS: wall, event: event, frameID: frame)
    }

    private func start(_ initial: RoundState) {
        gameID = String(wall) + "-" + UUID().uuidString.prefix(10)
        state = initial
        seq = 0
        frameCount = 0
        var event = row("start")
        event.version =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        event.model = model.rawValue
        event.state = SampleRound(initial)
        store.push(event)
    }

    func finish(_ reason: String) {
        if active {
            var end = row("end")
            end.reason = reason
            end.state = SampleRound(state)
            if let lastClick {
                end.linkedClick = lastClick.seq
                end.confirmed = false
            }
            store.push(end)
        }
        gameID = ""
        latest = nil
        lastSaved = nil
        lastRequest = nil
        lastClick = nil
        currentStable = false
        lastConflict = ""
        sawSettlement = false
        savedScore = false
        savedNext = false
        savedDialogs.removeAll()
        endCaptures = 0
        firstResultAt = nil
        lastSavedTime = -Double.infinity
        lastErrorTime = -Double.infinity
    }

    // 不以窗口名称判断是否为牌局。没有识别到牌列或斗地主特征的桌面不自动落盘。
    private func looksLikeTable(_ e: Evidence, _ hits: [RankHit]) -> Bool {
        let row = hits.filter { $0.box.midY > 0.51 && $0.score >= 0.63 }.count
        if row >= 8 && Pack.valid(e.hand) { return true }
        let otherEvidence =
            !e.played.isEmpty || e.remaining.count >= 3 || e.landlord != nil || e.bottom.count == 3
            || e.myControls || !e.bids.isEmpty || !e.doubles.isEmpty
        if row > 0 && otherEvidence { return true }
        return active && (e.settlement || (otherEvidence && (e.remaining.count >= 2 || e.bottom.count == 3)))
    }

    // 一张画面可同时关联识别、请求、点击和纠错。引用同一 frame_id，避免多份标签互相覆盖。
    @discardableResult private func save(_ reasons: [String]) -> Int? {
        guard active, var shot = latest else { return nil }
        if let id = shot.id { return id }
        frameCount += 1
        shot.id = frameCount
        latest = shot
        var event = row("frame", frame: frameCount)
        event.captureMS = wall - Int64(max(0, uptime - shot.captured) * 1000)
        event.recognitionMS = Int64(max(0, shot.recognized - shot.captured) * 1000)
        event.width = shot.image.width
        event.height = shot.image.height
        event.stable = shot.stable
        event.automatic = shot.automatic
        event.reasons = reasons
        event.scene = SampleScene(shot.scene, regions: shot.regions)
        event.state = SampleRound(state)
        store.push(event, frame: shot.image)
        lastSaved = shot.scene
        currentStable = shot.stable
        lastSavedTime = shot.recognized
        return frameCount
    }

    func observe(
        _ scene: Scene, image: CGImage, capture: TimeInterval, stable: Bool,
        regions: [String: CGRect], automatic: Bool, before: RoundState, after: RoundState,
        conflict: String? = nil, sent: SentMove? = nil
    ) {
        let e = scene.facts
        let now = uptime
        // 第一帧可能还处于结算动画，等到新一局的首帧稳定后才切换目录。
        let newDeal = after.startsNewGame(after: before, in: e)
        // 记牌器已经按手牌、牌型与余量核对过换局，不再等待两幅整桌像素一致。
        if newDeal { finish("new_deal") }
        let visible = looksLikeTable(e, scene.localHand)
        let changed = before != after
        if !active && visible && !(before.phase == .end && !newDeal) {
            start(newDeal ? RoundState() : before)
        }
        let previousState = state
        state = after
        latest = Snapshot(
            image: image, scene: scene, regions: regions, stable: stable, automatic: automatic,
            captured: capture, recognized: now, id: nil)
        guard active else { return }
        // 先出结算表、再盖弹窗时，分数和入口可能早已保存。每种弹窗各保留一张，
        // 不依赖是否启用续盘或允许处理该弹窗，也不为采样投递任何输入。
        let dialog = after.phase == .end ? scene.buttons.settlementDialog : nil
        let newDialog = dialog.map { !savedDialogs.contains($0) } ?? false
        let hasNext = e.settlement && !savedNext
            && RematchReader.scan(plan: rematchPlan, frame: image, scene: scene).hits.contains {
                $0.step?.entry != false
            }
        let gotScore = scene.buttons.score.change != nil
        // 先出现胜负动画，随后才有本人分数和继续按钮。保留这三个阶段的第一帧，
        // 并对未出分数的结算页限次补采，不能在停留数分钟时录满磁盘。
        let followup = e.settlement && sawSettlement && firstResultAt != nil
            && endCaptures < 4 && now - lastSavedTime >= 1.0 && now - (firstResultAt ?? now) < 7
            && (!savedScore || !savedNext)
        if before.phase == .end && !newDeal {
            guard newDialog || (e.settlement && (!sawSettlement || hasNext || (gotScore && !savedScore) || followup))
            else { return }
        }
        var reasons = [String]()
        if newDialog, let dialog {
            savedDialogs.insert(dialog)
            reasons += ["settlement_dialog", "dialog_" + dialog]
        }
        if frameCount == 0 { reasons.append("start") }
        if e.settlement && !sawSettlement {
            reasons.append("settlement")
            sawSettlement = true
            firstResultAt = now
        }
        if e.settlement {
            if hasNext && !savedNext { reasons.append("next_button"); savedNext = true }
            if gotScore && !savedScore { reasons.append("settlement_score"); savedScore = true }
            if followup { reasons.append("settlement_followup"); endCaptures += 1 }
        }
        if changed { reasons.append("transition") }
        if stable && (!currentStable || lastSaved.map({ !scene.matches($0) }) == true) {
            reasons.append("change")
        }
        if !stable && !changed, let old = lastSaved, now - lastSavedTime >= 0.22 {
            // 闪现后很快消失的过牌气泡、托管和按钮也要留下证据，便于逐帧复核。
            let prev = old.facts
            if e.played != prev.played || e.offered != prev.offered || e.managed != prev.managed
                || e.turn != prev.turn || e.bids != prev.bids || e.bottom != prev.bottom
                || e.declarations != prev.declarations || e.layout != prev.layout || scene.space != old.space
            {
                reasons.append("signal")
            }
        }
        if frameCount > 0 && now - lastSavedTime >= 5 && !e.settlement { reasons.append("periodic") }
        let weak =
            scene.hand.contains(where: { $0.rank == "?" || $0.score < 0.75 }) || !e.issue.isEmpty
            || (active && scene.hand.isEmpty && !e.settlement)
        if weak && now - lastErrorTime >= 1.5 {
            reasons.append("uncertain")
            lastErrorTime = now
        }
        let problem = conflict ?? e.issue
        let newProblem = stable && !problem.isEmpty && problem != lastConflict
        if newProblem { reasons.append("conflict") }
        if stable { lastConflict = problem }
        if (visible || newDialog) && !reasons.isEmpty {
            if scene.previewOnly { reasons.append("ocr_warmup") }
            save(reasons)
        }
        if newProblem && stable {
            var event = row("conflict", frame: latest?.id)
            event.reason = problem
            store.push(event)
        }
        if changed {
            var event = row("transition", frame: latest?.id)
            event.before = SampleRound(newDeal ? RoundState() : previousState)
            event.state = SampleRound(after)
            // 点击成功仅代表投递。必须在记录里看到对应座位的真实增量才能标成已确认。
            if let req = lastRequest, req.state == previousState && !newDeal { event.decisionID = req.token }
            if let click = lastClick, let sent, click.move.before == sent.before && !newDeal {
                event.linkedClick = click.seq
                event.decisionID = click.token
                event.confirmed = sent.confirmed(by: after)
            }
            lastClick = nil
            store.push(event)
        }
    }

    func request(_ item: MoveRequest, token: Int) {
        guard let id = save(["decision"]) else { return }
        var event = row("request", frame: id)
        event.decisionID = token
        event.request = item
        lastRequest = (token, id, uptime, state)
        store.push(event)
    }

    func reply(_ answer: MoveReply, token: Int, stale: Bool) {
        guard let req = lastRequest, req.token == token, active else { return }
        var event = row("decision", frame: req.frame)
        event.decisionID = token
        event.reply = answer
        event.elapsedMS = Int((uptime - req.time) * 1000)
        if stale { event.reason = "stale" }
        store.push(event)
    }

    func click(_ point: CGPoint, move: SentMove? = nil, token: Int, failure: String? = nil) {
        guard let id = save(["action"]) else { return }
        var event = row(failure == nil ? "click" : "click_failed", frame: id)
        event.decisionID = token
        event.point = [point.x, point.y]
        event.reason = failure
        if let move {
            event.action = move.command.sampleName
            event.cards = move.cards
            if failure == nil { lastClick = (event.seq, move, token) }
        } else {
            event.action = "select"
        }
        store.push(event)
    }

    // 限时过牌时没有可信的完整上手，不把这次投递错误地关联到过期的模型请求。
    func clockPass(_ point: CGPoint, forced: Bool) {
        guard let id = save(["action"]) else { return }
        var event = row("clock_pass", frame: id)
        event.action = "pass"
        event.reason = forced ? "要不起" : "跟牌目标未恢复"
        event.point = [point.x, point.y]
        store.push(event)
    }

    // 续盘点击不使用出牌动作编号，避免错记成上一手的重试或下一局的出牌。
    func nextGame(_ hit: RematchHit) {
        guard let id = save(["rematch"]) else { return }
        let type = hit.step?.entry == false ? "rematch_dialog" : "rematch_click"
        var event = row(type, frame: id)
        event.point = [hit.point.x, hit.point.y]
        event.index = hit.index
        event.action = hit.name
        store.push(event)
    }

    func event(_ name: String, reason: String? = nil) {
        guard active else { return }
        // “余量先变、牌列后到”经常只有一帧。保留触发等待的原图，便于核实是否真的漏牌。
        let diagnostic = name == "hold" && state.phase == .play && latest?.id == nil
            && uptime - lastErrorTime > 0.5
            && ["余量减少", "牌点数未确认", "正在回查", "牌面与不出", "核对上一手"].contains { reason?.contains($0) == true }
        if diagnostic { lastErrorTime = uptime }
        var event = row(name, frame: diagnostic ? save(["recognition_hold"]) : latest?.id)
        event.reason = reason
        if name == "timeout" || name == "retry_submit" {
            event.linkedClick = lastClick?.seq
            event.confirmed = false
            lastClick = nil
        }
        store.push(event)
    }

    func edit(_ value: RoundState, undo: Bool) {
        guard active else { return }
        var event = row(undo ? "undo" : "round_edit", frame: save(["correction"]))
        event.before = SampleRound(state)
        event.state = SampleRound(value)
        state = value
        lastClick = nil
        lastRequest = nil
        store.push(event)
    }

    func mark(
        image: CGImage, scene: Scene, regions: [String: CGRect], round: RoundState,
        index: Int? = nil, to: String? = nil
    ) {
        if !active { start(round) }
        // 暂停时用户仍可明确保存当前定格画面。若刚开启采样，不能引用尚未保存的旧帧。
        if latest?.image !== image {
            latest = Snapshot(
                image: image, scene: scene, regions: regions, stable: false, automatic: false,
                captured: uptime, recognized: uptime, id: nil)
        }
        let id = save([index == nil ? "manual" : "correction"])
        if let index, let to, scene.hand.indices.contains(index) {
            var event = row("correction", frame: id)
            event.index = index
            event.from = scene.hand[index].rank
            event.to = to
            event.box = scene.hand[index].box.sampleBox
            store.push(event)
        } else {
            let event = row("mark", frame: id)
            store.push(event)
        }
    }
}
