import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Photo {
    static func decode(_ url: URL) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2400,
        ]
        return CGImageSourceCreateThumbnailAtIndex(s, 0, options as CFDictionary)
    }
}

final class Desk: ObservableObject {
    @Published var image: CGImage?
    @Published var live = false
    @Published var paused = false
    @Published var status = "未连接"
    @Published var cards = [RankHit]()
    @Published var note = ""
    weak var window: NSWindow?

    private let feed = WindowFeed()
    private var mostRecent: CGImage?
    private let queue = DispatchQueue(label: "local.douking.recognize", qos: .userInitiated)
    private var scanCache = HandCache()
    private var processing = false, pending = false
    private var epoch = 0
    private let memoryKey = "cardGlyphsV1"
    private var samples = [Glyph]()

    @Published var round = RoundState()
    @Published var advice = ""
    @Published var detail = "从叫分或叫抢前连接，自动识别并记牌"
    @Published var automatic = false
    @Published private(set) var model = PlayModel.selected
    var canChangeModel: Bool { !touched && pendingMove == nil && heldTurn == nil }
    // 自动操作往往很快。确认本人确实打出了建议动作后，等对手期间可以查看
    // 上手读数；进入下一次决策、换局、修正或丢失牌史时不把旧估值当作当前估值。
    private var confirmedEstimate: (label: String, turn: Int)?
    var priorEstimate: String? {
        guard let item = confirmedEstimate, live, !paused, round.phase == .play, round.next != .me,
            (1...2).contains(round.plays.count - item.turn), unmatchedCounts.isEmpty,
            round.snapshot == nil, round.unknownCount == 0, lastScene?.facts.myControls != true,
            lastScene?.facts.managed == false, lastScene?.facts.issue.isEmpty == true
        else { return nil }
        return item.label
    }
    var estimate: String? {
        guard !paused, round.phase == .play, round.next == .me, let action, action.state == round,
            !clockMove, pendingMove == nil, key == round.request, unmatchedCounts.isEmpty,
            lastScene?.facts.issue.isEmpty == true, lastScene?.facts.myControls == true,
            lastScene?.facts.hand == round.hand
        else { return nil }
        return action.reply.estimateLabel
    }
    func changeModel(_ next: PlayModel) {
        guard model != next, canChangeModel else { return }
        // 协议编号与场景分别核对，旧模型的迟到回包不能覆盖新选择。
        invalidateAdvice()
        confirmedEstimate = nil
        model = next
        UserDefaults.standard.set(next.rawValue, forKey: "playModel")
        sampler?.model = next
        sampler?.event("model", reason: next.rawValue)
        previous = nil
        receipt = ""
        detail = "已切换到 " + next.name
        MaxEngine.shared.warmup(next)
        if !paused { request(); refresh() }
    }
    @Published private(set) var route =
        InputRoute(rawValue: UserDefaults.standard.string(forKey: "clickRoute") ?? "") ?? .background
    @Published private(set) var clickAllowed = WindowInput.hasAccess
    @Published private(set) var receipt = ""
    @Published var showingPermission = false
    @Published var editingRound = false
    @Published var focusBand = "hand"
    // 玩法默认三人叫抢；布局仍可独立识别，用户指定或载入的其他玩法优先。
    @Published private(set) var profile = TableProfile(rules: .contest)
    @Published private(set) var presets: [TablePreset] = []
    private let presetKey = "tableLayouts.v1"
    // 首页载入的配置只交给下一次明确选择的窗口或截图。换窗时不能沿用上一次的点击区域。
    private var nextAreas: [String: CGRect]?
    private func usePendingAreas() {
        if let nextAreas { regions = nextAreas }
        nextAreas = nil
    }
    func savePreset(_ name: String) {
        let label = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        let preset = TablePreset(name: label, profile: profile, areas: regions)
        guard preset.valid else { return }
        presets.removeAll { $0.name == label }
        presets.insert(preset, at: 0)
        persistPresets()
    }
    func removePreset(_ preset: TablePreset) {
        presets.removeAll { $0.id == preset.id }
        persistPresets()
    }
    private func persistPresets() {
        if let data = try? JSONEncoder().encode(presets) { UserDefaults.standard.set(data, forKey: presetKey) }
    }
    func applyPreset(_ preset: TablePreset) {
        guard preset.valid else { return }
        resetRound()
        profile = preset.profile
        regions = preset.areas
        nextAreas = !live && image == nil ? regions : nil
        epoch += 1
        focusBand = "hand"
        lastScene = nil
        cards = []
        request()
        refresh()
    }
    @Published private(set) var boardRect = TableSpace.unit
    @Published private(set) var unsupportedMode: String?
    @Published private(set) var wildRank: String = ""
    var singleWild: Bool {
        if let unsupportedMode { return ["癞子", "赖子", "单癞子"].contains(unsupportedMode) }
        return profile.rules == .singleWild
    }
    func chooseWild(_ value: String) {
        guard singleWild, value.isEmpty || Pack.ranks.dropFirst(2).contains(value) else { return }
        wildRank = value
        sampler?.event("wild_rank", reason: value)
    }
    // 这里只读本帧，癞子牌面可能表示替代后的点数，不能送入普通局历史或自动操作。
    var visibleRival: [String]? {
        guard let e = lastScene?.facts, e.playing, !e.settlement, !e.managed, !e.dragging,
            e.rowEnabled, e.turn == .me
        else { return nil }
        if e.enabled.contains(.pass) {
            if let move = e.played[.left], !move.isEmpty { return move }
            if e.played[.left] == [], let move = e.played[.right], !move.isEmpty { return move }
        }
        return e.soloLead ? [] : nil
    }
    var tableTitle: String {
        if !live && status == "离线示例" { return "示例 · 叫分" }
        if singleWild { return "单癞子 · 参考" }
        if let unsupportedMode { return unsupportedMode + " · 仅采样" }
        let layout = lastScene?.facts.layout ?? profile.layout
        if layout == .auto { return profile.rules == .auto ? "自动适配" : profile.rules.label }
        let whereText = layout == .auto ? "自动" : layout == .compact ? "紧凑" : "标准"
        if profile.rules != .auto { return whereText + " · " + profile.rules.label }
        if round.isContest { return whereText + " · 叫抢" }
        if round.mode == "pure" || round.mode == "snapshot" { return whereText + " · 出牌" }
        return whereText + (round.first == nil ? " · 自动" : " · 叫分")
    }
    func configure(_ new: TableProfile) {
        guard new != profile else { return }
        // 主动改规则时作废当前坐标和模型请求，不能将另一套规则下的建议带过来。
        resetRound()
        profile = new
        epoch += 1
        lastScene = nil
        cards = []
        request()
        refresh()
    }
    @Published var regions: [String: CGRect] = [:]
    @Published var overlay: [CGRect] = []
    @Published var controls: [CGRect] = []
    @Published var detectedBottom = [String]()
    @Published var readout = ""
    @Published var warming = true

    @Published private(set) var sampling =
        UserDefaults.standard.object(forKey: "recordMatches") as? Bool ?? true
    @Published private(set) var recording = false
    @Published private(set) var samplingError = ""
    @Published private var sampleCount = 0
    @Published private var omitted = 0
    @Published private var markStatus = ""
    private var sampler: GameSampler?
    private var sampleGeneration = 0
    private var connectionID = UUID().uuidString
    private var markSerial = 0
    let sampleRoot: URL

    var samplingStatus: String {
        if !sampling { return "已关闭" }
        if !samplingError.isEmpty { return "采样已停止" }
        if !markStatus.isEmpty { return markStatus }
        if !live { return "等待连接" }
        if paused { return "已暂停" }
        if !recording { return "等待牌局" }
        return "已存 \(sampleCount) 张" + (omitted == 0 ? "" : " · 跳过 \(omitted)")
    }

    private func startSampling() {
        guard sampling, live, sampler == nil, samplingError.isEmpty else { return }
        sampleGeneration += 1
        let generation = sampleGeneration
        sampleCount = 0
        omitted = 0
        let store = SampleStore(root: sampleRoot) { [weak self] state in
            guard let self, self.sampleGeneration == generation else { return }
            self.sampleCount = state.frames
            self.omitted = state.skipped
            if !state.error.isEmpty {
                self.samplingError = state.error
                self.sampler = nil
                self.recording = false
            }
        }
        sampler = GameSampler(store: store, sessionID: connectionID, model: model)
        sampler?.rematchPlan = plan
    }

    private func endSampling(_ reason: String) {
        sampler?.finish(reason)
        sampler = nil
        sampleGeneration += 1
        markStatus = ""
        recording = false
    }

    func setSampling(_ on: Bool) {
        guard sampling != on else { return }
        sampling = on
        UserDefaults.standard.set(on, forKey: "recordMatches")
        samplingError = ""
        if on {
            startSampling()
            refresh()
        } else {
            endSampling("disabled")
        }
    }

    func openSamples() {
        do {
            try FileManager.default.createDirectory(
                at: sampleRoot, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            NSWorkspace.shared.open(sampleRoot)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    func markSample() {
        guard live, let sampler, let image, let scene = lastScene else { return }
        sampler.mark(image: image, scene: scene, regions: regions, round: round)
        recording = !paused
        markSerial += 1
        let serial = markSerial
        markStatus = "已标记"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            if self?.markSerial == serial { self?.markStatus = "" }
        }
    }

    private func sample(
        _ scene: Scene, _ frame: CGImage, _ capture: TimeInterval, stable: Bool, conflict: String? = nil
    ) {
        guard live, !paused, let sampler else { return }
        sampler.observe(
            scene, image: frame, capture: capture, stable: stable, regions: regions, automatic: automatic,
            before: round, after: observer.round, conflict: conflict, sent: pendingMove)
        if recording != sampler.active { recording = sampler.active }
    }

    let history: GameHistory
    @Published private(set) var rematch = RematchSession()
    @Published private(set) var plan = RematchPlan()
    @Published private(set) var savedPlans = [RematchPlan]()
    @Published var showingHistory = false
    @Published var showingRematch = false
    private let input = WindowInput()
    var sessionID: String { connectionID }
    var score: TableScore {
        if live, let game = history.current { return game.score }
        return lastScene?.buttons.score ?? TableScore()
    }
    var visibleTotals: GameTotals {
        let current = GameTotals(games: history.games(in: connectionID))
        return live && current.completed > 0 ? current : GameTotals(games: history.records)
    }

    // 始终展示一个有来源的数值。手牌不完整或对手操作期间，已结束的实战数据
    // 不冒充模型估值；没有任何历史时保留空值，不把未知显示成 0% 或 50%。
    var indicator: (name: String, value: String, help: String) {
        if round.phase == .end, let delta = score.changeText {
            return ("本局得分", delta, "结算表第一行的欢乐豆变化，万位按原始显示精度保留")
        }
        if let value = estimate { return ("估算胜率", value, "DouZero WP 对当前建议动作的本方胜率估计") }
        if let value = priorEstimate { return ("上手估计", value, "上次已确认动作的估计值，尚未评估新一手") }
        let local = GameTotals(games: history.games(in: connectionID))
        if live && local.completed > 0 { return ("本次胜率", local.rate, local.summary) }
        let all = GameTotals(games: history.records)
        if all.completed > 0 { return ("累计胜率", all.rate, all.summary) }
        if let points = score.balance { return ("当前余额", points, "游戏底栏显示的欢乐豆余额") }
        if let level = score.multiplier { return ("当前倍数", "×" + String(level), "游戏底栏已确认的倍数") }
        return ("累计胜率", "—", "首局结束或模型给出估计后显示")
    }

    var canRematch: Bool {
        live && !paused && !warming && unsupportedMode == nil && !singleWild && !editingRound
            && !showingPermission && !showingRematch && plan.valid && plan.steps > 0
    }
    var acceptingInput: Bool { automatic || rematch.enabled }

    // 只保存 OCR 忙碌期间被新帧替换的短片段，最多 8 张。不能把这些旧帧用作点击坐标。
    private var skipped = [(image: CGImage, stamp: TimeInterval, revision: Int)]()
    private var observer = RoundObserver()
    private var previous: Scene?
    private var previousCapture: TimeInterval = 0
    private var lastScene: Scene?
    private var lastTime: TimeInterval = 0
    // 采集和识别各自计时。机器忙时 OCR 可能超过四秒，正在送图的窗口不应被当作失联。
    private var lastArrival: TimeInterval = 0
    private var pendingMove: SentMove?
    private var submittedScene: Scene?
    private var pendingTime: TimeInterval = 0
    private var actionTime: TimeInterval = 0
    private var requestedAt: TimeInterval = 0
    private var lastSelectionTime: TimeInterval = 0
    private var selectionProof: (frame: Scene, point: CGPoint)?
    private var clockMove = false
    private var key: MoveRequest?
    private var action: ConfirmedAction?
    private var modelSerial = 0
    private var backupStarted = false
    private var primaryFailed = false
    private var backupFailed = false
    private(set) var usedBackup = false
    private var stableFailures = 0
    private var stopReason = ""
    private var stoppedAt: TimeInterval = 0
    private var lastHold = ""
    private var lastRefresh: TimeInterval = 0
    private var touched = false
    private var watch: Timer?
    private var rulesFailure = ""
    private var retryAfter: TimeInterval = 0
    private var heldTurn: RoundState?
    private var turnClock = TurnClock()
    private var cancelInFlight = false
    private var clearFrames = 0
    private var sourceGeneration: Int?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var region: CGRect? { regions[focusBand] }

    // 建议只用当前已核对的点数映射到底部牌列。同点数优先标记已抬起的牌，避免
    // 一张 K 的建议把整对 K 都涂亮。视图高亮从不参与实际点击判断。
    var suggestedCards: Set<Int> {
        guard !paused, let action, action.state == round, action.reply.command == .play,
            let wanted = action.reply.cards, !wanted.isEmpty, pendingMove == nil,
            unmatchedCounts.isEmpty, lastScene?.facts.issue.isEmpty == true,
            Pack.ordered(cards.map(\.rank)) == round.hand
        else { return [] }
        var need = Pack.counts(wanted)
        var marked = Set<Int>()
        for i in cards.indices.sorted(by: { cards[$0].box.minY < cards[$1].box.minY }) {
            let rank = cards[i].rank
            if need[rank, default: 0] > 0 {
                marked.insert(i)
                need[rank, default: 0] -= 1
            }
        }
        return marked.count == wanted.count ? marked : []
    }

    // 画面余量和已入账余量分别展示。未辨明漏牌前，不能用屏幕数字直接改写牌史或喂给模型。
    var unmatchedCounts: [Seat: Int] {
        guard round.phase == .play, let e = lastScene?.facts, !e.settlement, !e.dragging else { return [:] }
        return e.remaining.filter { seat, count in
            seat != .me && count < (round.remaining[seat] ?? count)
        }
    }

    var secondsLeft: Int? {
        guard live, !paused, let scene = lastScene, scene.facts.myControls, round.next == .me,
            !scene.facts.managed, !scene.facts.settlement
        else { return nil }
        return scene.buttons.secondsLeft
    }

    var visibleTurn: Seat? {
        guard !warming, unsupportedMode == nil else { return nil }
        // 对手数字刚减少、动作尚未落桌时，宁可空着也不高亮旧记录中的行动者。
        if !unmatchedCounts.isEmpty, lastScene?.facts.turn == nil { return nil }
        return observer.visibleTurn(lastScene?.facts)
    }

    // 等其他玩家和等待模型是两件不同的事，面板直接显示当前在做什么。
    var decisionTitle: String {
        if paused { return "已定格" }
        if !live && image == nil { return "等待连接" }
        if warming { return cards.isEmpty ? "正在准备识别" : "手牌预览 · \(cards.count) 张" }
        if let unsupportedMode { return unsupportedMode + " · 仅采样" }
        if round.phase == .end {
            if round.bids == [0, 0, 0] { return "本局流局" }
            if live, let record = history.current, record.result.decided {
                return (record.result == .win ? "本局胜利" : "本局失利") + (record.landlord == nil ? "" : " · " + record.role)
            }
            if let side = round.finisher {
                return side == .me ? "我已出完" : side.label + "已出完"
            }
            return "本局结束"
        }
        if lastScene?.facts.managed == true {
            return automatic ? "正在恢复接管" : "托管中 · 继续记牌"
        }
        if !unmatchedCounts.isEmpty || visibleTurn != round.next {
            guard let visibleTurn else { return "正在核对出牌" }
            return visibleTurn == .me ? "轮到我 · 正在补记" : visibleTurn.label + "行动中 · 正在补记"
        }
        if !advice.isEmpty { return advice }
        if !rulesFailure.isEmpty { return "正在重新决策" }
        if key != nil {
            if backupStarted && !backupFailed { return "正在核对备用建议" }
            return (round.phase == .play ? model.short : "HyperDou") + " 计算中"
        }
        if round.phase == .waiting && cards.count == 17 { return "起手牌已识别" }
        if round.mode == "auction" && round.offer == nil { return "等待定地主" }
        if round.phase == .reveal { return "正在读底牌" }
        if let s = round.next { return s == .me ? "轮到我" : s.label + "行动中" }
        return "正在识别牌桌"
    }

    private func invalidateAdvice() {
        modelSerial += 1
        backupStarted = false
        backupFailed = false
        primaryFailed = false
        usedBackup = false
        key = nil
        action = nil
        submittedScene = nil
        advice = ""
        rulesFailure = ""
        touched = false
        lastSelectionTime = 0
        selectionProof = nil
        clockMove = false
        lastHold = ""
    }

    // 两项功能共用一份窗口身份和全局急停注册。手动关闭一项不解除另一项。
    private func disarm(_ reason: String = "", keepRematch: Bool = false) {
        turnClock = TurnClock()
        selectionProof = nil
        submittedScene = nil
        if automatic { sampler?.event("stop", reason: reason.isEmpty ? "manual" : reason) }
        if automatic && backupStarted && action == nil { invalidateAdvice() }
        if !keepRematch && rematch.enabled {
            rematch.stop(reason)
            sampler?.event("rematch_stop", reason: reason)
        }
        if !rematch.enabled { input.stop() }
        automatic = false
        if rematch.enabled { input.monitorRoute(plan.delivery ?? route) }
        if !reason.isEmpty { receipt = "" }
        stopReason = reason
        stoppedAt = now
        if !reason.isEmpty { detail = reason }
        stableFailures = 0
        if touched { invalidateAdvice() }
    }

    private func installMonitor() {
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 0.32, repeats: true) { [weak self] _ in
            guard let self, self.live, !self.paused else { return }
            if let move = self.pendingMove, self.now - self.pendingTime > 5.5, move.before == self.round {
                self.sampler?.event("timeout", reason: "未获画面确认")
                self.lockAttempt("未收到本手回执，保留接管并等待下一手")
            }
            if self.acceptingInput && self.input.ready && self.now - max(self.lastTime, self.lastArrival) > 4 && !self.warming {
                self.disarm("共享画面中断，已停止自动操作")
            }
            if self.now - self.lastTime > 0.48 && self.now - self.lastArrival > 0.18
                && (self.acceptingInput || self.previous != nil || self.pendingMove != nil)
            {
                self.refresh()
            }
        }
    }

    private func refresh() {
        guard live, !paused, now - lastRefresh > 0.29 else { return }
        lastRefresh = now
        feed.refresh()
    }

    private static let waitingAccess = "等待系统允许此版本发送点击"

    func updateAccess() {
        let allowed = WindowInput.hasAccess
        if allowed != clickAllowed { clickAllowed = allowed }
        if allowed { permissionReady() }
        if !allowed && acceptingInput { disarm(Self.waitingAccess) }
    }

    func chooseRoute(_ value: InputRoute) {
        guard route != value else { return }
        if acceptingInput {
            disarm("点击方式已切换，请重新开启需要的操作", keepRematch: plan.delivery != nil)
        }
        route = value
        UserDefaults.standard.set(value.rawValue, forKey: "clickRoute")
        previous = nil
        receipt = ""
    }

    func permissionReady() {
        // 系统设置返回后，清理旧的权限提示。只更新文字，仍需本人明确开启自动操作。
        if stopReason == Self.waitingAccess { stopReason = "" }
        if detail == Self.waitingAccess { detail = "点击已获允许，可开启自动操作" }
    }

    func setAutomatic(_ value: Bool) {
        if !value {
            disarm("已关闭自动操作", keepRematch: true)
            return
        }
        guard live, !paused, !editingRound, !showingPermission else { return }
        guard !singleWild else {
            detail = "单癞子仅提供牌型参考"
            return
        }
        if let unsupportedMode {
            detail = unsupportedMode + "规则未核实，继续采样"
            return
        }
        updateAccess()
        guard !warming else {
            detail = "等待文字识别预热完成后再开启"
            return
        }
        guard WindowInput.hasAccess else {
            disarm(Self.waitingAccess)
            showingPermission = true
            return
        }
        if !input.armed, let problem = input.arm(feed: feed, route: route) {
            disarm(problem)
            return
        }
        input.monitorRoute(route)
        guard input.armed else { return }
        if !rulesFailure.isEmpty || (key != nil && action == nil) { invalidateAdvice() }
        MaxEngine.standby.warmup(.zeroWP)
        previous = nil
        stopReason = ""
        stableFailures = 0
        automatic = true
        sampler?.event("arm", reason: route.rawValue)
        receipt = "已绑定选中窗口"
        lastTime = now
        detail = route == .foreground ? "请在 20 秒内切回游戏窗口" : "已绑定当前窗口，等待最新画面"
        refresh()
    }

    func resetRound() {
        history.interrupt()
        confirmedEstimate = nil
        unsupportedMode = nil
        wildRank = ""
        turnClock = TurnClock()
        heldTurn = nil
        cancelInFlight = false
        clearFrames = 0
        skipped.removeAll()
        receipt = ""
        sampler?.finish("reset")
        recording = false
        disarm()
        pendingMove = nil
        previous = nil
        observer = RoundObserver()
        round = observer.round
        invalidateAdvice()
        detail = "等待叫分，或从当前牌面自动恢复"
    }

    func editRound() {
        disarm()
        if live && !paused { togglePause() }
        editingRound = true
    }

    func replaceRound(_ confirmed: RoundState) { applyRecord(confirmed, undo: false) }

    private func applyRecord(_ confirmed: RoundState, undo: Bool) {
        confirmedEstimate = nil
        sampler?.edit(confirmed, undo: undo)
        disarm()
        pendingMove = nil
        invalidateAdvice()
        observer.replace(confirmed, visible: lastScene?.facts)
        round = confirmed
        previous = nil
        detail = paused ? "记录已更新，点继续恢复跟踪" : "记录已更新"
        if !live, let request = confirmed.request { decide(request) }
    }

    func undo() {
        if live && !paused { togglePause() }
        var copy = round
        copy.undo()
        applyRecord(copy, undo: true)
    }

    private func show(_ value: String) {
        if !stopReason.isEmpty && now - stoppedAt < 4 {
            detail = stopReason
        } else if automatic && !input.ready {
            detail = route == .foreground ? "请在 20 秒内切回所选窗口" : "等待按键松开与新画面"
        } else {
            detail = value
        }
    }

    private func hold(_ reason: String, obstruction: Bool = false) {
        // 临时遮挡只暂停本帧的输入，已核对的动作不会因缺一帧而被清空。
        if reason != lastHold && live {
            sampler?.event("hold", reason: reason)
            lastHold = reason
        }
        // 选牌可以由后续画面纠正，只请求新帧。只有实际发过提交按钮才允许锁本手。
        if obstruction && automatic && (touched || lastScene?.facts.playing == true) { refresh() }
        show(reason)
    }

    // 已发送但未确认的动作不能盲目重试。只锁住本次出手机会，继续观察原窗口和轮次。
    private func lockAttempt(_ reason: String) {
        guard pendingMove != nil else { return }
        heldTurn = round
        pendingMove = nil
        invalidateAdvice()
        previous = nil
        sampler?.event("hold_turn", reason: reason)
        stableFailures = 0
        receipt = "等待新回合"
        show(reason)
        refresh()
    }

    private func restoredDetail(_ request: MoveRequest) -> String? {
        if let choice = TableChoice(rawValue: request.mode) {
            let basis = choice == .stake ? "普通加倍估计 · 不使用道具" : "Max 叫分模型估计"
            return basis + (automatic ? " · 自动操作" : " · 仅建议")
        }
        guard request.snapshot != nil || request.alternatives != nil || request.mode == "partial" else {
            if action?.reply.command == .pass, let lead = round.leadSeat,
                let i = round.plays.lastIndex(where: { !$0.isEmpty })
            {
                let seat = lead.next(i)
                let partner = round.landlord != nil && round.landlord != .me && round.landlord != seat
                let actor = (partner ? "队友" : "") + seat.label
                let target = Pack.display(round.plays[i])
                return actor + "出 " + target
                    + (lastScene?.facts.forcedPass == true ? " · 牌桌显示要不起" : " · " + (usedBackup ? "DouZero WP" : model.short) + " 选择不出")
            }
            return nil
        }
        let next = automatic ? "继续自动操作" : "仅建议"
        let basis = request.bottom.isEmpty ? "底牌未读全" : request.snapshot != nil ? "已按当前牌面恢复" : "已续接 · 点数未明"
        if let reply = action?.reply, let votes = reply.votes, let total = reply.scenarios {
            if votes == 0 { return "无法确认能压住，选择不出 · " + next }
            return "\(basis) · \(total) 组估计中 \(votes) 组支持 · " + next
        }
        return basis + " · " + next
    }

    private func decide(_ request: MoveRequest) {
        guard key != request || (!rulesFailure.isEmpty && now >= retryAfter) else { return }
        invalidateAdvice()
        key = request
        requestedAt = now
        let budget = round.phase == .play ? secondsLeft : nil
        let token = modelSerial
        var selectedRequest = request
        selectedRequest.model = model
        let query = selectedRequest
        if live {
            confirmedEstimate = nil
            history.requested(capture: previousCapture)
            if automatic && round.phase == .play {
                // 完整 ADP 搜索可利用较长思考时间；快照会对多份候选牌史逐一求解，
                // 因此更早启动低延迟核验，给选牌、取消误选和提交回读预留时间。
                let gap = request.snapshot != nil || request.alternatives != nil || request.mode == "partial"
                let limit = gap ? 0.85 : model == .maxADP ? 2.7 : 1.35
                let wait = min(limit, max(0.05, Double(budget ?? 12) - 5.0))
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    self?.startStandby(request, token: token)
                }
            }
        }
        sampler?.request(query, token: token)
        if let resume = request.snapshot {
            show(resume.landlord == nil ? "已对齐三家余量，正在比较可能的地主座位" : "已对齐三家余量，正在按当前牌面决策")
        } else if request.alternatives != nil {
            show("已续接本轮，正在核对不同牌史下的可出牌")
        } else {
            show(round.phase == .play ? model.short + " 正在核对牌史并计算" : "HyperDou 正在分析开局")
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let reply = MaxEngine.shared.run(query, secondsLeft: budget)
            DispatchQueue.main.async { [weak self] in
                self?.receive(reply, for: request, token: token, backup: false)
            }
        }
    }

    private func startStandby(_ request: MoveRequest, token: Int) {
        guard live, automatic, !paused, !backupStarted, token == modelSerial, key == request,
            round.request == request, round.phase == .play, !touched, action == nil, pendingMove == nil,
            heldTurn == nil, !clockMove, !turnClock.alreadyPassed
        else { return }
        backupStarted = true
        var reserve = request
        reserve.model = .zeroWP
        let query = reserve
        sampler?.event("standby_start", reason: model.rawValue)
        show("主模型尚未给出可用动作，同时核对 DouZero WP")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let reply = MaxEngine.standby.run(query)
            DispatchQueue.main.async { [weak self] in
                self?.receive(reply, for: request, token: token, backup: true)
            }
        }
    }

    private func receive(_ reply: MoveReply, for request: MoveRequest, token: Int, backup: Bool) {
        // 所有回包只在主线程结算。先到的合法建议占用本手，换局、切模型、已提交、
        // 急停以及倒计时保护都会让旧回包失效，不允许迟到的模型重置选牌器。
        guard token == modelSerial, key == request, round.request == request,
            action == nil, !touched, pendingMove == nil, !clockMove, heldTurn == nil,
            !backup || (live && automatic && !paused)
        else { return }
        let validPlay = round.phase != .play ||
            (reply.kind == "play" && reply.cards.map(round.safePlay) == true)
        guard reply.ok, reply.command != nil, validPlay else {
            if backup { backupFailed = true } else { primaryFailed = true }
            if automatic && live && round.phase == .play {
                if !backupStarted { startStandby(request, token: token) }
                if backupStarted && !(primaryFailed && backupFailed) { return }
            }
            sampler?.reply(reply, token: token, stale: false)
            rulesFailure = reply.ok ? "模型动作未通过牌局校验" : reply.text
            retryAfter = now + 1.2
            show(rulesFailure + " · 将按新画面重试")
            refresh()
            return
        }
        sampler?.reply(reply, token: token, stale: false)
        usedBackup = backup
        if live && reply.kind == "play" { history.used(backup ? .zeroWP : model) }
        if backup {
            sampler?.event("standby_used", reason: PlayModel.zeroWP.rawValue)
            receipt = "本手使用 DouZero WP 备用建议"
        }
        advice = reply.text
        actionTime = now
        action = ConfirmedAction(round, reply)
        if let detail = restoredDetail(request) {
            show(detail)
        } else {
            show(backup ? "DouZero WP 已核对本手，等待新画面" :
                (automatic ? "按最新画面执行" : "仅建议 · 已核对本家手牌与公开记录"))
        }
        // 回包只保存动作。所有路径仍要在回包后重新采集、核对手牌、窗口和提交按钮。
        refresh()
    }

    // 客户端超时后会自行进入托管。只有用户已经显式开启自动操作、连续两帧都出现
    // 蓝色“取消托管”并且目标仍为同一游戏窗口时，才允许点击一次；未收到回读不连点。
    private func recoverControl(_ scene: Scene, after prior: Scene?, frame: CGImage, capture: TimeInterval) {
        if key != nil { invalidateAdvice() }
        clearFrames = 0
        guard automatic else {
            hold("客户端托管中，继续记牌")
            return
        }
        guard !cancelInFlight else {
            hold("已点击取消托管，等待游戏恢复")
            refresh()
            return
        }
        guard live, !paused, pendingMove == nil, round.phase == .play, input.ready, input.canUse(frame),
            now - capture < 0.95, let prior, !scene.previewOnly, !prior.previewOnly,
            scene.dimensions == prior.dimensions, scene.space == prior.space,
            scene.facts.managed, prior.facts.managed, !scene.facts.settlement, !prior.facts.settlement,
            !scene.hand.isEmpty, scene.facts.hand == prior.facts.hand,
            scene.facts.issue.isEmpty, prior.facts.issue.isEmpty,
            let button = scene.buttons.cancelManaged, let old = prior.buttons.cancelManaged,
            abs(button.midX - old.midX) < 0.008, abs(button.midY - old.midY) < 0.012
        else {
            hold("客户端托管中，正在确认取消托管按钮")
            refresh()
            return
        }
        switch input.click(CGPoint(x: button.midX, y: button.midY), frame: frame) {
        case .wait(let why):
            hold(why)
            refresh()
            return
        case .stop(let why):
            disarm(why)
            return
        case .posted: break
        }
        previous = nil
        cancelInFlight = true
        receipt = "已发送取消托管"
        sampler?.event("cancel_managed")
        show("已点击取消托管，等待新画面")
        refresh()
    }

    // 仅在本家操作明确、牌史暂时无法推进时使用。单独记录这次投递，不把一次
    // 点击当成过牌证据；下一手仍由正常的余量与轮次校验来接续。
    private func guardPass(_ scene: Scene, prior: Scene?, frame: CGImage) -> Bool {
        guard live, automatic, !paused, pendingMove == nil, heldTurn == nil, !cancelInFlight, !touched,
            input.ready, input.canUse(frame), let stamp = feed.captureTime(of: frame),
            now - stamp < 0.95, turnClock.permitsPass(scene, prior: prior, state: round),
            let box = scene.buttons.targets[.pass], (0.14...0.66).contains(scene.space.inside(box).midX),
            box.midY < (scene.hand.map(\.box.minY).min() ?? 0)
        else { return false }
        let point = CGPoint(x: box.midX, y: box.midY)
        switch input.click(point, frame: frame) {
        case .wait(let reason): hold(reason)
        case .stop(let reason): disarm(reason)
        case .posted:
            sampler?.clockPass(point, forced: scene.facts.forcedPass)
            turnClock.markPassed()
            invalidateAdvice()
            previous = nil
            receipt = "已点击不出，等待回读"
            show(scene.facts.forcedPass ? "已确认要不起，继续跟踪牌局" : "跟牌目标未读清，倒计时保护已过牌")
        }
        refresh()
        return true
    }

    // 只补发出牌或过牌。叫分、加倍和已读到局面变化的点击不在此路径内。
    // 复核时仅使用当前窗口的新图和当前位置；识别到的旧图只参与比较。
    private func retryUnreceived(
        _ move: SentMove, scene: Scene, prior: Scene?, priorCapture: TimeInterval, frame: CGImage
    ) -> Bool {
        guard automatic, live, !paused, let original = submittedScene, move.before == round,
            now - pendingTime >= 1.6, input.ready, input.canUse(frame),
            let stamp = feed.captureTime(of: frame), priorCapture > pendingTime, stamp > priorCapture,
            now - stamp < 0.95,
            TurnClock.stillWaiting(original, prior: prior, current: scene, move: move),
            var review = action,
            case .commit(let point, let checked) = review.step(frame, scene: scene, observer: observer),
            checked.command == move.command, checked.cards == move.cards
        else { return false }
        switch input.click(point, frame: frame) {
        case .wait(let reason): hold(reason)
        case .stop(let reason): disarm(reason)
        case .posted:
            submittedScene = nil
            pendingTime = now
            previous = nil
            sampler?.event("retry_submit", reason: "同一手牌与按钮保持不变，倒计时仍在走")
            sampler?.click(point, move: move, token: modelSerial)
            receipt = "已复核并补发一次"
            show("客户端仍在等，已补发本手")
        }
        refresh()
        return true
    }

    // 只有模型一直没有结果，或选牌长时间没有进展时才启用。每次轮到自己至多
    // 切换一次，后续仍由同一套选牌、确认和窗口投递流程执行。
    private func protectTurn(_ scene: Scene, prior: Scene?, frame: CGImage, capture: TimeInterval) -> Bool {
        // 新一轮刚发出请求时，先给搜索一个完整的响应窗口。即将归零或已经久等时仍立即兜底。
        let critical = (scene.buttons.secondsLeft ?? 31) <= 2 || turnClock.elapsed >= 7
        guard live, automatic, !clockMove, pendingMove == nil, input.ready, input.canUse(frame),
            now - capture < 0.95,
            critical || now - requestedAt >= 0.75,
            action == nil || now - max(actionTime, lastSelectionTime) >= 2.5,
            let reply = turnClock.lastChance(frame, scene: scene, prior: prior, state: round),
            action?.reply.cards != reply.cards
        else { return false }
        modelSerial += 1
        clockMove = true
        rulesFailure = ""
        advice = "倒计时保护 · " + reply.text
        actionTime = now
        action = ConfirmedAction(round, reply)
        sampler?.event("clock_move", reason: reply.text)
        show("按已核实的牌面执行，等待按键回读")
        refresh()
        return true
    }

    private func consume(_ scene: Scene, frame: CGImage, capture: TimeInterval, recovered: BurstMove? = nil) {
        lastTime = now
        image = frame
        cards = scene.hand
        boardRect = scene.space.frame
        overlay = scene.marks
        controls = Array(scene.buttons.targets.values)
        detectedBottom = scene.facts.bottom
        lastScene = scene
        let e = scene.facts
        if !scene.previewOnly {
            if let restricted = e.unsupportedMode {
                if unsupportedMode != restricted {
                    disarm(restricted + "暂不执行普通局动作")
                    invalidateAdvice()
                    pendingMove = nil
                    observer = RoundObserver()
                    round = observer.round
                    unsupportedMode = restricted
                }
            }
            if unsupportedMode != nil {
                if !paused { sample(scene, frame, capture, stable: previous?.matches(scene) == true) }
                previous = scene
                readout = [Seat.left, .right].compactMap { seat in
                    guard let row = e.played[seat] else { return nil }
                    return seat.label + " " + (row.isEmpty ? "不出" : Pack.display(row))
                }.joined(separator: "   ·   ")
                note = singleWild ? "单癞子 · 仅供核对，不自动点击" : "保留牌面和采样，不套用普通场规则"
                detail = "切换到普通场后可重置或重新选窗"
                if e.settlement {
                    unsupportedMode = nil
                    wildRank = ""
                    if !paused {
                        sampler?.finish("settlement")
                        recording = false
                    }
                }
                return
            }
        }
        if scene.previewOnly {
            // 缺少按钮和气泡时只预览、采样，不向正式牌史写入猜测的动作。
            note = Self.hint(scene.hand, manual: regions["hand"] != nil)
            if !paused {
                detail = "正在准备中文识别，完成后自动检测叫分和出牌"
                sample(scene, frame, capture, stable: false)
            }
            return
        }
        // 叫分按钮一消失就撤下旧建议，并作废仍在计算的旧回包。不能让上一阶段
        // 的“叫 3 分”覆盖已亮出的底牌和本轮跟牌，即使当前帧暂时缺少某个点数。
        if let current = key {
            let passed =
                (round.phase == .bid && !e.bidding
                    && (e.bids[.me] != nil || e.hand.count > 17 || e.bottom.count == 3 || e.playing
                        || e.doubling))
                || (current.mode == "covered" && !e.coveredDouble && (e.playing || e.bottom.count == 3))
                || (round.phase == .double && !e.doubling && e.playing)
                || (round.phase == .play && !e.myControls && !e.dragging && !e.hand.isEmpty
                    && e.hand.count < round.hand.count && (e.played[.me] != nil || e.turn == .right))
            if passed { invalidateAdvice() }
        }
        readout = [Seat.left, .me, .right].compactMap { s -> String? in
            if let e = e.declarations.last(where: { $0.seat == s }), e.choice != .stake || round.plays.isEmpty {
                return s.label + " " + e.text
            }
            if let b = e.bids[s] { return s.label + (b == 0 ? "不叫" : "叫\(b)分") }
            if let d = e.doubles[s] { return s.label + (d == 0 ? "不加倍" : "加倍") }
            guard let move = e.played[s] else { return nil }
            return s.label + " " + (move.isEmpty ? "不出" : Pack.display(move))
        }.joined(separator: "   ·   ")
        note = Self.hint(scene.hand, manual: regions["hand"] != nil)
        if paused { return }
        let prior = recovered == nil ? previous : nil
        // 松开鼠标之前已在队列里的截图不能确认选牌。资格只留给首次有效回读。
        let selected = selectionProof
        if capture > lastSelectionTime || !e.issue.isEmpty || e.managed || e.dragging || e.settlement {
            selectionProof = nil
        }
        let priorCapture = previousCapture
        previousCapture = capture
        let stable = !live || (prior.map { scene.matches($0) } ?? false)
        previous = scene
        if live && automatic { turnClock.read(scene, captured: capture) }
        do {
            guard
                try observer.ingest(
                    e, previous: prior?.facts, sent: pendingMove, live: live, recovered: recovered)
            else {
                sample(scene, frame, capture, stable: stable)
                if guardPass(scene, prior: prior, frame: frame) { return }
                hold(observer.waitingReason(e), obstruction: true)
                refresh()
                return
            }
        } catch {
            sample(scene, frame, capture, stable: stable, conflict: error.localizedDescription)
            if e.managed {
                recoverControl(scene, after: prior, frame: frame, capture: capture)
                refresh()
                return
            }
            if guardPass(scene, prior: prior, frame: frame) { return }
            if automatic && pendingMove != nil && stable && !e.managed {
                stableFailures += 1
                if stableFailures >= 2 { lockAttempt("动作回读冲突，正在重新对齐") }
            }
            hold(error.localizedDescription, obstruction: true)
            if !stable { refresh() }
            return
        }
        // 记录同一帧造成的真实状态变化后，再清理等待确认的点击及旧模型请求。
        let block = observer.block(e)
        let mismatch = block.flatMap { value in
            ["不符", "缺失", "冲突", "漏记", "未读清", "手牌点数", "正在核对本家", "余量减少", "补记", "正在核对上一手"].contains(
                where: value.contains) ? value : nil
        }
        sample(scene, frame, capture, stable: stable, conflict: mismatch)
        if live {
            let next = observer.round
            let entering = next.startsNewGame(after: round, in: e)
            let continued = entering && rematch.newDeal(plan: plan, at: capture)
            if entering {
                confirmedEstimate = nil
                if continued { sampler?.event("rematch_confirmed", reason: String(rematch.started)) }
                if !acceptingInput { input.stop() }
                receipt = continued ? "已进入续盘第 \(rematch.started) 局" : ""
                heldTurn = nil
                submittedScene = nil
                selectionProof = nil
                skipped.removeAll()
                cancelInFlight = false
                turnClock = TurnClock()
            }
            history.observe(before: round, after: next, scene: scene, capture: capture,
                            session: connectionID, automatic: automatic, continued: continued)
        }
        if round != observer.round {
            if round.next == .me, round.phase == .play {
                confirmedEstimate = nil
                if let sent = pendingMove, sent.confirmed(by: observer.round),
                    let label = action?.reply.estimateLabel, action?.state == round,
                    !clockMove, observer.round.unknownCount == 0,
                    observer.round.inferredPasses.isDisjoint(with: [round.plays.count])
                {
                    confirmedEstimate = (label, round.plays.count)
                }
            }
            if let sent = pendingMove, sent.before == round {
                if !sent.confirmed(by: observer.round) {
                    receipt = "已同步实际牌面"
                } else if sent.command == .pass {
                    receipt =
                        submittedScene?.facts.forcedPass == true
                        ? "已过牌 · 要不起" : (clockMove ? "已过牌 · 倒计时保护" : "已过牌 · " + (usedBackup ? "DouZero WP" : model.short) + " 选择")
                } else if sent.command == .play {
                    receipt = "已确认出牌 · " + Pack.display(sent.cards)
                } else {
                    receipt = "已从画面确认操作"
                }
            }
            if observer.round.initial == round.initial, observer.round.snapshot == round.snapshot,
                let i = round.inferredPasses.intersection(observer.round.replayedPlays).max(),
                observer.round.plays.indices.contains(i), let base = observer.round.leadSeat
            {
                let info = base.next(i).label + " " + Pack.display(observer.round.plays[i])
                receipt = "已补回" + info
                sampler?.event("pass_repaired", reason: info)
            }
            if !observer.round.disputedBottom.isEmpty && round.disputedBottom.isEmpty {
                receipt = "一张底牌待复核 · 按当前牌面继续"
                sampler?.event("bottom_disputed", reason: "已核对手牌、余量与跟牌目标")
            } else if !round.disputedBottom.isEmpty && observer.round.bottom == round.disputedBottom {
                receipt = "已重新核实底牌"
                sampler?.event("bottom_confirmed")
            }
            if let recovered, observer.round.replayedPlays.count > round.replayedPlays.count {
                sampler?.event("recovered", reason: recovered.seat.label + " " + Pack.display(recovered.cards))
            }
            if automatic && touched && pendingMove == nil { previous = nil }
            if observer.round.snapshot != nil && round.snapshot != observer.round.snapshot {
                sampler?.event("resume_snapshot", reason: "三家余量与当前轮次已同步")
                previous = nil
            } else if observer.round.unknownCount > round.unknownCount {
                sampler?.event("resume_gap", reason: "保留未识别的点数并按合法历史继续")
            }
            round = observer.round
            pendingMove = nil
            stableFailures = 0
            invalidateAdvice()
        }
        if round.phase == .end {
            note = "本局结束"
            // 结算动画下仍可能显示“取消托管”，该按钮已经不属于可操作的回合。
            cancelInFlight = false
            heldTurn = nil
            let result = history.current?.result ?? round.personalResult
            let outcome = result.decided ? "本局" + result.title + " · " : ""
            if rematch.enabled {
                followRematch(in: scene, frame: frame, capture: capture)
                show(outcome + rematch.message)
            } else {
                show(outcome + "等待下一局")
            }
            return
        } else if let recovered {
            note = "已回查 " + recovered.seat.label + " " + Pack.display(recovered.cards)
        } else if e.dragging {
            note = "手动选牌中"
        } else if !e.hand.isEmpty && round.hand == e.hand && e.issue.isEmpty {
            note = e.managed ? "托管中 · 手牌已同步" : "手牌已同步 · 点击牌面可校正"
        }
        if e.managed {
            recoverControl(scene, after: prior, frame: frame, capture: capture)
            return
        }
        if cancelInFlight {
            clearFrames += 1
            if clearFrames >= 2 {
                cancelInFlight = false
                receipt = "托管已解除"
                sampler?.event("managed_cleared")
            }
        }
        if let held = heldTurn {
            // 两次快照都可能只有一手跟牌。对方余量已减少时，即使本家未减牌，机会也已经换过。
            if held.phase == round.phase && held.next == round.next && held.hand == round.hand
                && held.remaining == round.remaining && held.plays.count == round.plays.count
                && held.bids == round.bids && held.doubles == round.doubles && held.offer == round.offer
            {
                hold("本手未获确认，不重复提交；轮次变化后自动续接")
                refresh()
                return
            }
            heldTurn = nil
            receipt = "已恢复接管"
        }
        if let pendingMove {
            if block == nil
                && retryUnreceived(
                    pendingMove, scene: scene, prior: prior, priorCapture: priorCapture, frame: frame)
            {
                return
            }
            show("已提交，等待游戏确认")
            refresh()
            return
        }
        if automatic && turnClock.alreadyPassed {
            hold("已点击不出，等待新一轮操作")
            refresh()
            return
        }
        if let reason = block {
            if guardPass(scene, prior: prior, frame: frame) { return }
            if round.phase == .waiting && e.hand.count == 17 && !e.playing && e.bottom.isEmpty {
                hold("已读到 17 张手牌，正在跟踪叫分")
            } else {
                hold(reason, obstruction: true)
            }
            if !stable { refresh() }
            return
        }
        stableFailures = 0
        guard let request = round.request else {
            show("等待同步完整记录")
            return
        }
        let requested = key == request
        decide(request)
        // 正常等待模型。在倒计时已经紧迫而仍无结果时，先作废旧回包，再走与
        // 模型动作相同的选牌、合法性及窗口检查。绝不让迟到的回包改掉已选牌。
        if requested, action == nil, protectTurn(scene, prior: prior, frame: frame, capture: capture) { return }
        guard let command = action?.reply.command else {
            if !rulesFailure.isEmpty { show(rulesFailure) }
            return
        }
        if round.blindOffer && command == .double(0) {
            show("本场不加倍无需点击，倒计时后自动翻底")
            return
        }
        guard automatic else {
            show(restoredDetail(request) ?? "仅建议 · 已核对本家手牌与公开记录")
            return
        }
        guard input.ready else {
            show(route == .foreground ? "等待游戏窗口回到前台" : "等待窗口就绪")
            return
        }
        guard input.canUse(frame), let stamp = feed.captureTime(of: frame),
            stamp >= actionTime, now - stamp < 0.95
        else {
            hold("等待当前窗口的新画面", obstruction: true)
            refresh()
            return
        }
        let stableAction = scene.permits(command, after: prior)
        guard
            stableAction
                || (command == .play && touched && selected != nil && stamp > lastSelectionTime
                    && now - lastSelectionTime < 1.5 && recovered == nil)
        else {
            hold("等待对应按钮与手牌位置稳定", obstruction: true)
            refresh()
            return
        }
        guard e.rowEnabled, scene.localHand.allSatisfy({ $0.box.minY >= 0.54 && $0.usable }) else {
            hold("正在重新定位手牌和按钮", obstruction: true)
            refresh()
            return
        }
        // 选牌后只能用鼠标释放之后重新采集的原始图像。卡面改变时重新等待稳定帧。
        // 选牌器内部有“已经点过”标记。只有按下确实已投递后才能保留这一标记；
        // 门控在选牌计算期间发生变化时，必须回滚，避免把还没点过的牌当成已经抬起。
        let beforeStep = action
        guard let step = action?.step(frame, scene: scene, observer: observer) else { return }
        if !stableAction {
            guard case .select(let next) = step, let selected,
                scene.permitsNextSelection(from: selected.frame, last: selected.point, next: next)
            else {
                action = beforeStep
                hold("正在复核已选牌和按钮", obstruction: true)
                refresh()
                return
            }
        }
        func send(_ point: CGPoint, move: SentMove? = nil) -> Bool {
            switch input.click(point, frame: frame) {
            case .posted:
                if let move { history.sent(move, at: now) }
                sampler?.click(point, move: move, token: modelSerial, failure: nil)
                return true
            case .wait(let why):
                action = beforeStep
                previous = nil
                hold(why)
                refresh()
                return false
            case .stop(let why):
                sampler?.click(point, move: move, token: modelSerial, failure: why)
                disarm(why)
                return false
            }
        }
        switch step {
        case .select(let point):
            lastHold = ""
            guard send(point) else { return }
            previous = nil
            touched = true
            lastSelectionTime = now
            selectionProof = (scene, point)
            receipt = action?.selectionProgress ?? "正在核对选牌效果"
            show("正在核对选牌效果")
        case .commit(let point, let move):
            lastHold = ""
            guard send(point, move: move) else { return }
            previous = nil
            pendingMove = move
            submittedScene = scene
            receipt = "已提交 · 等待画面确认"
            pendingTime = now
            touched = false
            show("已提交，等待游戏确认")
        case .wait(let reason):
            // 牌面回读仍可能变化。已经发生的选牌留在 HandSelection 内限次，
            // 不能把尚未发送的“出牌”当作未收到提交回执。
            if protectTurn(scene, prior: prior, frame: frame, capture: capture) { return }
            hold(reason)
            refresh()
        case .stop(let reason):
            invalidateAdvice()
            previous = nil
            hold(reason + "，重新核对当前手牌")
            refresh()
        }
    }

    init(sampleRoot: URL = SampleStore.defaultRoot) {
        self.sampleRoot = sampleRoot
        history = GameHistory(samples: sampleRoot)
        let library = RematchLibrary.load()
        savedPlans = library.0
        plan = library.1
        if let data = UserDefaults.standard.data(forKey: presetKey),
            let all = try? JSONDecoder().decode([TablePreset].self, from: data)
        {
            presets = all.filter(\.valid)
        }
        input.onStop = { [weak self] reason in self?.disarm(reason) }
        // 预热可能触发系统首次编译，不能占用处理实时牌面的串行队列。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            ButtonReader.warmup()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.warming = false
                // 静止窗口和导入图片不一定有下一帧，主动按完整流程重读最近的画面。
                self.request()
                self.refresh()
            }
        }

        if let data = UserDefaults.standard.data(forKey: memoryKey),
            let saved = try? JSONDecoder().decode([Glyph].self, from: data)
        {
            samples = Array(saved.suffix(96))
        }
        feed.onState = { [weak self] name, sharing in
            guard let self else { return }
            self.endSampling(sharing ? "stream_change" : "disconnect")
            let sameWindow = sharing && self.sourceGeneration == self.feed.generation
            self.disarm()
            self.invalidateAdvice()
            self.watch?.invalidate()
            self.reset()
            self.pendingMove = nil
            if !sameWindow {
                self.rematch = RematchSession()
                self.connectionID = UUID().uuidString
                self.resetRound()
                self.regions.removeAll()
                self.focusBand = "hand"
            }
            self.sourceGeneration = sharing ? self.feed.generation : nil
            self.status = name
            self.live = sharing
            // 连线标志生效后再启动采样，避免首次选窗被当成离线截图。
            if sharing {
                self.usePendingAreas()
                self.installMonitor()
                self.startSampling()
            }
            self.detail = sharing ? "等待首帧" : "从叫分或叫抢前连接，自动识别并记牌"
        }
        feed.onFrameGap = { [weak self] in
            guard let self, self.live, !self.paused else { return }
            // 作废队列中还在识别的旧图，保留当前牌局及已提交动作的防重信息。
            self.epoch += 1
            self.previous = nil
            self.previousCapture = 0
            self.selectionProof = nil
            self.skipped.removeAll()
            self.mostRecent = nil
            self.pending = false
            self.rematch.discardEvidence()
            self.sampler?.event("frame_gap")
            self.show("共享画面短暂中断，等待原窗口的新帧")
        }
        feed.onFrame = { [weak self] frame in
            guard let self else { return }
            self.lastArrival = self.now
            if self.image == nil { self.image = frame }
            if self.pending, !self.paused, self.round.phase == .play,
                let old = self.mostRecent, old !== frame, let stamp = self.feed.captureTime(of: old)
            {
                self.skipped.append((old, stamp, self.epoch))
                if self.skipped.count > 8 { self.skipped.removeFirst() }
            }
            self.mostRecent = frame
            if !self.paused { self.request() }
        }
    }

    private func reset() {
        // 断开或换窗后立即释放前一张牌桌的像素，不把旧识别状态带到新来源。
        scanCache = HandCache()
        confirmedEstimate = nil
        skipped.removeAll()
        receipt = ""
        epoch += 1
        previous = nil
        lastScene = nil
        boardRect = TableSpace.unit
        overlay = []
        controls = []
        detectedBottom = []
        readout = ""
        editingRound = false
        image = nil
        mostRecent = nil
        pending = false
        paused = false
        cards = []
        note = ""
    }

    func choose() {
        disarm()
        if let window { feed.choose(excluding: window) }
    }

    func stop() {
        disarm()
        history.interrupt()
        MaxEngine.standby.shutdown()
        feed.stop()
        status = "未连接"
    }

    func togglePause() {
        guard live, image != nil else { return }
        disarm()
        previous = nil
        paused.toggle()
        sampler?.event(paused ? "pause" : "resume")
        recording = !paused && sampler?.active == true
        detail = paused ? "已定格，自动操作已关闭" : "正在同步最新画面"
        // 定格的图像与牌面来自同一帧。恢复时只分析当前最新一帧。
        epoch += 1
        pending = false
        if !paused { request() }
    }

    func load() {
        disarm()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP, .bmp]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    func showExample() {
        guard !live, let example = Bundle.main.url(forResource: "opening", withExtension: "png") else { return }
        open(example, example: true)
    }

    func open(_ url: URL, example: Bool = false) {
        guard let frame = Photo.decode(url) else {
            let alert = NSAlert()
            alert.messageText = "无法打开图片"
            alert.informativeText = "请检查文件是否完整，或改用 PNG、JPEG 截图。"
            alert.runModal()
            return
        }
        stop()
        usePendingAreas()
        status = example ? "离线示例" : "截图 · " + url.lastPathComponent
        mostRecent = frame
        image = frame
        request()
    }

    func save() {
        guard let image else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "DouKing-\(Int(Date().timeIntervalSince1970)).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard
            let writer = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            note = "无法写入所选位置"
            return
        }
        CGImageDestinationAddImage(writer, image, nil)
        if !CGImageDestinationFinalize(writer) { note = "保存失败，请检查文件权限" }
    }

    func setRegion(_ box: CGRect?) {
        disarm()
        previous = nil
        if focusBand == "board" {
            // 先前的子区域属于旧的窗口坐标系，重新框选整桌后统一重新识别。
            regions.removeAll()
            resetRound()
        }
        regions[focusBand] = box
        epoch += 1
        cards = []
        note = "正在识别…"
        request()
    }

    func correct(_ index: Int, _ rank: String) {
        guard cards.indices.contains(index), !live || paused else { return }
        if live, let image, let scene = lastScene {
            sampler?.mark(image: image, scene: scene, regions: regions, round: round, index: index, to: rank)
        }
        var sample = cards[index].sample
        sample.rank = rank
        // 同一字形的最近一次校正优先，避免自相矛盾的样本永久叠加。
        samples.removeAll { $0.ink == sample.ink && $0.aspect == sample.aspect }
        samples = Array((samples + [sample]).suffix(96))
        invalidateAdvice()
        if !live { resetRound() }
        UserDefaults.standard.set(try? JSONEncoder().encode(samples), forKey: memoryKey)
        epoch += 1
        request()
    }

    func forget() {
        disarm()
        invalidateAdvice()
        if !live { resetRound() }
        samples = []
        UserDefaults.standard.removeObject(forKey: memoryKey)
        epoch += 1
        request()
    }

    // 始终先读最新画面。只有余量显示漏牌时才回查队列中刚被覆盖的帧，且不对旧帧运行文字识别。
    private func request() {
        guard let frame = paused ? image : mostRecent else { return }
        if processing {
            pending = true
            return
        }
        let token = epoch
        let capture = live ? (feed.captureTime(of: frame) ?? now) : now
        let areas = regions
        // 内置示例是自绘叫分局，不能为展示它而改变下次真实连接的玩法选择。
        let configuration = !live && status == "离线示例" ? TableProfile(rules: .score) : profile
        let expected = round.remaining[.me]
        let knownHand = round.hand
        let baseline = round
        let burst = skipped.filter { $0.revision == token && (0...1.7).contains(capture - $0.stamp) }.map(
            \.image)
        skipped.removeAll(keepingCapacity: true)
        let learned = samples
        let previewOnly = warming
        processing = true
        let cache = scanCache
        let freshStream = live && !paused && !previewOnly
        queue.async { [weak self] in
            let scene = autoreleasepool {
                func scan() -> Scene {
                    Scene.read(
                        frame, regions: areas, custom: learned, expected: expected, cache: cache,
                        revision: token,
                        knownHand: knownHand, previewOnly: previewOnly, profile: configuration)
                }
                return freshStream
                    ? cache.readLive(frame, revision: token, expected: expected, hand: knownHand, scan: scan)
                    : scan()
            }
            let found = BurstMove.find(
                in: burst, before: baseline, current: scene, regions: areas, custom: learned,
                profile: configuration)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.processing = false
                if self.epoch == token, self.warming == previewOnly {
                    self.consume(scene, frame: frame, capture: capture, recovered: found)
                }
                if self.pending {
                    self.pending = false
                    self.request()
                }
            }
        }
    }

    static func hint(_ hits: [RankHit], manual: Bool) -> String {
        guard !hits.isEmpty else { return manual ? "请框住完整点数，四周稍留空白" : "找不到完整牌列，可拖框选择" }
        let ranks = hits.map(\.rank)
        if ranks.contains("?") { return "有牌面待确认，点击可校正" }
        let order = ["大王", "小王", "2", "A", "K", "Q", "J", "10", "9", "8", "7", "6", "5", "4", "3"]
        let ids = ranks.map { order.firstIndex(of: $0) ?? 99 }
        let counts = Dictionary(grouping: ids, by: { $0 })
        if counts.contains(where: { $0.value.count > ($0.key < 2 ? 1 : 4) }) {
            return "同点数张数异常，请核对"
        }
        if !manual && ids != ids.sorted() && ids != ids.sorted(by: >) { return "牌序异常，请核对或框选" }
        if hits.contains(where: { $0.score < 0.75 && !$0.verifiedJoker }) { return "有难辨认的点数，点击牌面可校正" }
        return "点击牌面可校正"
    }
}

extension Desk {
    var rematchSnapshot: (CGImage, Scene)? {
        guard let image, let lastScene, !lastScene.previewOnly,
            lastScene.dimensions == CGSize(width: image.width, height: image.height)
        else { return nil }
        return (image, lastScene)
    }

    func openRematchEditor() {
        if rematch.enabled { setRematch(false) }
        showingRematch = true
    }

    func saveRematch(_ config: RematchPlan) {
        guard config.valid, !savedPlans.contains(where: { $0.id != config.id && $0.name == config.name }) else { return }
        if rematch.enabled { setRematch(false) }
        plan = config
        savedPlans.removeAll { $0.id == config.id || $0.name == config.name }
        savedPlans.insert(config, at: 0)
        persistRematchPlans()
    }

    func removeRematch(_ id: UUID) {
        if rematch.enabled { setRematch(false) }
        savedPlans.removeAll { $0.id == id }
        if plan.id == id { plan = RematchPlan() }
        persistRematchPlans()
    }

    private func persistRematchPlans() {
        RematchLibrary.save(savedPlans, selected: plan)
        sampler?.rematchPlan = plan
    }

    func setRematch(_ enable: Bool) {
        if !enable {
            rematch.stop("已关闭自动续盘")
            if !automatic { input.stop() }
            sampler?.event("rematch_stop", reason: "manual")
            return
        }
        guard canRematch, !rematch.enabled else { return }
        updateAccess()
        guard WindowInput.hasAccess else {
            showingPermission = true
            return
        }
        if !input.armed, let problem = input.arm(feed: feed, route: plan.delivery ?? route) {
            detail = problem
            return
        }
        lastTime = now
        rematch.arm(at: now)
        sampler?.event("rematch_arm", reason: "\(plan.limit)")
        refresh()
    }

    // 只处理当前选中窗口的结算。预览、导入图片、已断开连接和没有结算证据的头像均不能续盘。
    private func followRematch(in scene: Scene, frame: CGImage, capture: TimeInterval) {
        guard canRematch, round.phase == .end, rematch.enabled,
            pendingMove == nil, !touched, !scene.facts.myControls, input.ready,
            history.current?.ended != nil || scene.buttons.score.hasColumns,
            input.canUse(frame), let stamp = feed.captureTime(of: frame), stamp == capture,
            now - stamp < 1.1
        else {
            rematch.discardEvidence()
            return
        }
        let result = RematchReader.scan(plan: plan, frame: frame, scene: scene,
                                        verifiedEnd: history.current?.ended != nil)
        if let obstruction = result.message {
            if rematch.message != obstruction { sampler?.event("rematch_blocked", reason: obstruction) }
            rematch.pauseForOverlay(obstruction)
            return
        }
        let hits = result.hits
        guard let hit = rematch.candidate(hits, plan: plan, captured: capture, now: now) else {
            if !hits.isEmpty && !rematch.pending { refresh() }
            return
        }
        // 匹配和实际点击始终使用同一张新图，点击器还会复查窗口 PID、位置与释放时间。
        guard now - stamp < 1.1, input.canUse(frame) else {
            rematch.discardEvidence()
            return
        }
        switch input.click(hit.point, frame: frame, delivery: plan.delivery) {
        case .posted:
            rematch.posted(hit, plan: plan, at: now)
            sampler?.nextGame(hit)
            receipt = rematch.message
            refresh()
        case .wait(let message):
            rematch.discardEvidence()
            receipt = message
            refresh()
        case .stop(let message): disarm(message)
        }
    }
}
