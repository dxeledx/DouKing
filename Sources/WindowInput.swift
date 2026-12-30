import AppKit
import ApplicationServices
import Carbon.HIToolbox

// 定向投递始终绑定系统选择器交付的窗口号和所属进程。切换模式不复用旧的选牌凭据。
enum InputRoute: String, CaseIterable, Identifiable, Codable {
    case background, direct, foreground
    var id: String { rawValue }
    var label: String {
        switch self {
        case .background: return "后台点击"
        case .direct: return "纯定向"
        case .foreground: return "仅前台"
        }
    }
    var explanation: String {
        switch self {
        case .background: return "可以遮挡窗口。目标在后台时给这次点击附加 ⌘ 标记，不移动鼠标。"
        case .direct: return "只向所选窗口发送普通点击，适合会把 ⌘ 点击解释为快捷操作的客户端。"
        case .foreground: return "仅当所选窗口在前台且点击位置无遮挡时操作。切走后自动停止。"
        }
    }
}

// 暂时不能投递时尚未发出鼠标按下，等待下一帧即可。已提交的动作只能由画面回执确认。
enum ClickAttempt {
    case posted
    case wait(String)
    case stop(String)
}

/// 主线程单击器。只负责投递一对按下/释放事件，牌面和按钮回读由上层处理。
final class WindowInput {
    var onStop: ((String) -> Void)?
    private(set) var ready = false
    var armed: Bool { target != nil }
    // 这里仅向已选窗口发送 CGEvent，不借助 AX 读取或操作控件。macOS 的
    // PostEvent 和 AX 授权是两项检查，不能因前者已允许、后者未允许而拒绝点击。
    static var hasAccess: Bool { CGPreflightPostEventAccess() }

    private weak var feed: WindowFeed?
    private var target: WindowFeed.Target?
    private var monitor: Timer?
    private var activation: NSObjectProtocol?
    private var hotkey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var activity: NSObjectProtocol?
    private var deadline: TimeInterval = 0
    private var acceptAfter: TimeInterval = 0
    private var pressing = false
    private var route: InputRoute = .background
    private var lastAccessCheck: TimeInterval = 0
    private static let panicID = EventHotKeyID(signature: 0x444B_494E, id: 1)
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // 和棋眸一样，首次从辅助功能入口申请，授权已开但事件投递未生效时再请求后者。
    // 每次用户操作至多发起一次系统请求。已有点击权限时不为诊断项额外申请访问权。
    static func requestAccess() {
        guard !hasAccess else { return }
        if !AXIsProcessTrusted() {
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        } else {
            _ = CGRequestPostEventAccess()
        }
    }

    deinit { stop() }

    @discardableResult
    func arm(feed: WindowFeed, route: InputRoute = .background) -> String? {
        precondition(Thread.isMainThread)
        stop()
        guard #available(macOS 15.2, *) else { return "系统无法确认窗口身份，自动操作需要 macOS 15.2 或更高版本" }
        guard let selected = feed.target, Self.bounds(of: selected) != nil else {
            return "请先连接并显示游戏或投屏窗口"
        }
        guard Self.hasAccess else { return "本进程还不能发送点击，请打开「权限」查看状态" }
        guard reservePanic() else {
            stop()
            return "急停键 Control + Option + . 已被占用，未开启自动操作"
        }
        self.route = route
        lastAccessCheck = Self.now
        target = selected
        self.feed = feed
        deadline = Self.now + 20
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "核对投屏窗口与急停状态")
        // 仅前台模式保留失焦即停。后台模式不抢焦点，仍在每次点击前复查原窗口和权限。
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] event in
            guard let self, self.ready, self.route == .foreground,
                let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                app.processIdentifier == self.target?.pid
            else { return }
            self.interrupt("已切离游戏窗口，自动操作已停止")
        }
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in self?.checkFocus() }
        monitor = timer
        RunLoop.main.add(timer, forMode: .common)
        checkFocus()
        return armed ? nil : "已停止，无法确认所选窗口"
    }

    // 续盘与出牌可各自选方式。两者共用一个窗口和急停键，切换监控方式只更新
    // 焦点条件与帧时间，不重新绑定单击对象，也不允许旧帧沿用上一次就绪凭据。
    func monitorRoute(_ method: InputRoute) {
        guard armed, route != method else { return }
        route = method
        ready = false
        deadline = Self.now + 20
        checkFocus()
    }

    func stop() {
        ready = false
        target = nil
        feed = nil
        monitor?.invalidate()
        monitor = nil
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = nil
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func interrupt(_ reason: String) {
        guard armed else { return }
        stop()
        onStop?(reason)
    }

    // 只注册一个组合键，不读取用户输入流。无法占用快捷键时不允许自动点击。
    private func reservePanic() -> Bool {
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, pointer in
                guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
                var key = EventHotKeyID()
                guard
                    GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                        nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                    key.signature == WindowInput.panicID.signature, key.id == WindowInput.panicID.id
                else {
                    return OSStatus(eventNotHandledErr)
                }
                let input = Unmanaged<WindowInput>.fromOpaque(pointer).takeUnretainedValue()
                input.interrupt("已紧急停止自动操作")
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { return false }
        return RegisterEventHotKey(
            UInt32(kVK_ANSI_Period), UInt32(controlKey | optionKey), Self.panicID,
            GetApplicationEventTarget(), 0, &hotkey) == noErr
    }

    private func checkFocus() {
        guard let target else { return }
        guard feed?.target == target, Self.bounds(of: target) != nil else {
            interrupt("共享窗口改变、最小化或失去画面，自动操作已停止")
            return
        }
        if Self.now - lastAccessCheck > 1 {
            lastAccessCheck = Self.now
            if !Self.hasAccess {
                interrupt("点击权限已失效，自动操作已停止")
                return
            }
        }
        if route == .foreground && !ready && Self.now > deadline {
            interrupt("未切回游戏窗口，自动操作已取消")
            return
        }
        if route == .foreground && !Self.foreground(target) {
            if ready {
                interrupt("游戏窗口失去焦点，自动操作已停止")
            }
            return
        }
        guard !ready, Self.controlsIdle else { return }
        ready = true
        acceptAfter = Self.now
        feed?.refresh()
    }

    private static var controlsIdle: Bool {
        NSEvent.pressedMouseButtons == 0
            && NSEvent.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty
    }

    private static func foreground(_ target: WindowFeed.Target) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else { return false }
        // 同一模拟器进程可能拥有多个主窗口。只检查窗口层级和 PID，不采集其他窗口像素。
        guard
            let above = CGWindowListCopyWindowInfo(
                [.optionOnScreenAboveWindow, .excludeDesktopElements],
                target.id) as? [[String: Any]]
        else { return false }
        return !above.contains {
            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == target.pid
                && ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
        }
    }

    private static func bounds(of target: WindowFeed.Target, requireVisible: Bool = true) -> CGRect? {
        guard target.pid != getpid(), target.id != 0, target.pid > 0,
            let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, target.id) as? [[String: Any]],
            let item = list.first,
            (item[kCGWindowNumber as String] as? NSNumber)?.uint32Value == target.id,
            (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == target.pid,
            !requireVisible || (item[kCGWindowIsOnscreen as String] as? Bool == true),
            let dict = item[kCGWindowBounds as String] as? NSDictionary,
            let rect = CGRect(dictionaryRepresentation: dict), !rect.isEmpty
        else { return nil }
        return rect
    }

    // 预览点采用整帧左上角归一化坐标。先剔除画布留边，再映射到窗口逻辑点。
    // bounds 使用 Quartz 全局坐标，副屏可为负数，不假定主屏或目标屏是两倍 Retina。
    static func location(_ normalized: CGPoint, pixels: CGSize, content: CGRect, bounds: CGRect) -> CGPoint? {
        guard (0...1).contains(normalized.x), (0...1).contains(normalized.y),
            content.width > 0, content.height > 0, bounds.width > 0, bounds.height > 0,
            CGRect(origin: .zero, size: pixels).insetBy(dx: -2, dy: -2).contains(content),
            abs(content.width * bounds.height / (content.height * bounds.width) - 1) < 0.012
        else { return nil }
        let x = (normalized.x * pixels.width - content.minX) / content.width
        let y = (normalized.y * pixels.height - content.minY) / content.height
        let point = CGPoint(x: bounds.minX + x * bounds.width, y: bounds.minY + y * bounds.height)
        return bounds.insetBy(dx: 2, dy: 2).contains(point) ? point : nil
    }

    // 预检仅判断帧是否仍有效。真正投递前仍要再次检查焦点、遮挡、按键和位置。
    func canUse(_ frame: CGImage) -> Bool {
        guard ready, !pressing, Self.controlsIdle, let target, let feed, target == feed.target,
            let info = feed.info(for: frame), info.time >= acceptAfter
        else { return false }
        return info.bounds == Self.bounds(of: target)
    }

    @discardableResult
    func click(_ point: CGPoint, frame: CGImage, delivery: InputRoute? = nil) -> ClickAttempt {
        precondition(Thread.isMainThread)
        guard ready, let target, let feed, target == feed.target else { return .stop("所选窗口尚未就绪") }
        guard !pressing, let info = feed.info(for: frame), info.time >= acceptAfter else {
            return .wait("等待点击后的新画面")
        }
        guard let bounds = Self.bounds(of: target), bounds == info.bounds,
            let position = Self.location(
                point, pixels: CGSize(width: frame.width, height: frame.height),
                content: info.content, bounds: bounds),
            let main = NSScreen.screens.first
        else {
            return .wait("正在重新定位窗口")
        }
        let screenPoint = NSPoint(x: position.x, y: main.frame.maxY - position.y)
        guard Self.hasAccess else {
            let reason = "系统已停止允许当前进程发送点击，请打开「权限」重新检测"
            return .stop(reason)
        }
        let inFront =
            Self.foreground(target)
            && NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == Int(target.id)
        guard Self.controlsIdle else { return .wait("等待按键或鼠标松开") }
        let method = delivery ?? route
        guard inFront || method != .foreground else {
            // 后台出牌搭配仅前台续盘时，只等待续盘目标切回前台。
            if delivery != nil && route != .foreground { return .wait("续盘设为仅前台，请切回所选窗口") }
            let reason = "窗口被遮挡、失焦或输入受阻，已停止自动操作"
            return .stop(reason)
        }
        if let issue = dispatchPair(
            target: target, bounds: bounds, position: position, screen: main,
            command: method == .background && !inFront)
        {
            return .stop(issue)
        }
        return .posted
    }

    private func dispatchPair(
        target: WindowFeed.Target, bounds: CGRect, position: CGPoint, screen main: NSScreen,
        command useCommand: Bool
    ) -> String? {
        guard Self.hasAccess, Self.bounds(of: target) == bounds,
            bounds.insetBy(dx: 2, dy: 2).contains(position), !pressing
        else { return "窗口或权限刚刚变化，未发送点击" }
        // 与棋眸的窗口投递一致，AppKit 将 local.y 按主屏高度翻转。保留窗口号，
        // 不移动鼠标、不生成全局点击，前台判断与事件实际送达之间切窗也不会误点别的应用。
        // 参考棋眸的窗口模式，仅为非前台窗口的一对事件附加 Command 标记，解决首击
        // 被 AppKit 用来激活窗口的问题。不合成按键事件，不改变物理键盘或鼠标状态。
        let local = NSPoint(x: position.x - bounds.minX, y: main.frame.maxY - (position.y - bounds.minY))
        guard let source = CGEventSource(stateID: .privateState) else { return "无法创建鼠标事件源" }
        source.localEventsSuppressionInterval = 0
        let time = Self.now
        let dwell = 0.042
        func event(_ down: Bool) -> CGEvent? {
            guard
                let ev = NSEvent.mouseEvent(
                    with: down ? .leftMouseDown : .leftMouseUp, location: local,
                    modifierFlags: useCommand ? .command : [], timestamp: time + (down ? 0 : dwell),
                    windowNumber: Int(target.id),
                    context: nil,
                    eventNumber: 0, clickCount: 1, pressure: down ? 1 : 0),
                ev.windowNumber == Int(target.id), let copy = ev.cgEvent?.copy()
            else { return nil }
            copy.setSource(source)
            copy.flags = useCommand ? .maskCommand : []
            copy.setIntegerValueField(.mouseEventClickState, value: 1)
            return copy
        }
        guard let down = event(true), let up = event(false) else { return "无法创建窗口点击事件" }
        pressing = true
        down.postToPid(target.pid)
        // 急停只取消未开始的单击。已经按下的事件必须向同一窗口释放，防止残留长按。
        DispatchQueue.main.asyncAfter(deadline: .now() + dwell) { [weak self] in
            if Self.bounds(of: target, requireVisible: false) != nil { up.postToPid(target.pid) }
            self?.pressing = false
            if self?.target == target {
                self?.acceptAfter = Self.now
                self?.feed?.refresh()
            }
        }
        return nil
    }
}

// 点击自检只允许向自己刚启动的测试子进程发送一次窗口事件。窗口号从该进程的私有管道
// 读取，不接受来自文件、命令行或其他进程的目标。它不连接真实游戏也不申请录屏。
extension WindowInput {
    static func verifyDelivery(complete: @escaping (String) -> Void) {
        guard Self.hasAccess, let executable = Bundle.main.executableURL else {
            complete("还没有点击权限，请先授权。")
            return
        }
        let child = Process()
        let pipe = Pipe()
        child.executableURL = executable
        child.arguments = ["--internal-click-receiver"]
        child.standardOutput = pipe
        child.standardInput = FileHandle.nullDevice
        var sent = false
        var issue: String?
        child.terminationHandler = { proc in
            DispatchQueue.main.async {
                if proc.terminationReason == .exit && proc.terminationStatus == 0 && sent {
                    complete("点击自检通过。独立测试窗口已收到一次按下和松开。")
                } else {
                    complete(issue ?? "测试窗口没有收到完整点击，请重新检测系统权限。")
                }
            }
        }
        do { try child.run() } catch {
            complete("无法启动测试窗口。")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let data = pipe.fileHandleForReading.availableData
            let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                guard child.isRunning else { return }
                guard let id = UInt32(value), id > 0, let screen = NSScreen.screens.first else {
                    issue = "没有读到自检窗口编号，未发送点击。"
                    child.terminate()
                    return
                }
                let target = WindowFeed.Target(id: id, pid: child.processIdentifier, generation: -1)
                // 子进程可在 WindowServer 登记窗口之前写回编号。只轮询这个子进程的
                // 原窗口，不切换目标，也不重发鼠标事件。超时与点击授权分开提示。
                func confirmWindow(_ attempts: Int) {
                    guard child.isRunning, !sent else { return }
                    guard let rect = Self.bounds(of: target), abs(rect.width - 258) < 2,
                        abs(rect.height - 102) < 2
                    else {
                        if attempts > 0 {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                confirmWindow(attempts - 1)
                            }
                        } else {
                            issue = "独立测试窗口未就绪，未发送点击。请稍后再试。"
                            child.terminate()
                        }
                        return
                    }
                    guard Self.hasAccess else {
                        issue = "本进程的点击权限已失效，请重新检测。"
                        child.terminate()
                        return
                    }
                    let controller = WindowInput()
                    issue = controller.dispatchPair(
                        target: target, bounds: rect, position: CGPoint(x: rect.midX, y: rect.midY),
                        screen: screen, command: true)
                    sent = issue == nil
                    if issue != nil { child.terminate() }
                }
                confirmWindow(16)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if child.isRunning { child.terminate() } }
    }
}

final class DeliveryReceiver: NSView {
    private var down = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private func matches(_ event: NSEvent) -> Bool {
        let p = convert(event.locationInWindow, from: nil)
        return event.window === window && abs(p.x - bounds.midX) < 2 && abs(p.y - bounds.midY) < 2
            && event.modifierFlags.contains(.command) && event.clickCount == 1
    }
    override func mouseDown(with event: NSEvent) {
        guard !down && matches(event) else { exit(3) }
        down = true
    }
    override func mouseUp(with event: NSEvent) { exit(down && matches(event) ? 0 : 4) }
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 258, height: 102), styleMask: .borderless,
            backing: .buffered, defer: false)
        let panel = DeliveryReceiver(frame: w.contentLayoutRect)
        w.contentView = panel
        w.title = "DouKing 点击自检"
        w.backgroundColor = NSColor(srgbRed: 0.04, green: 0.28, blue: 0.23, alpha: 1)
        let label = NSTextField(labelWithString: "DouKing  ·  点击自检中")
        label.textColor = .white
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.sizeToFit()
        // 中心接收窗不放可操作的子控件。
        label.setFrameOrigin(NSPoint(x: (258 - label.frame.width) / 2, y: 67))
        panel.addSubview(label)
        w.center()
        w.orderBack(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            print(w.windowNumber)
            fflush(stdout)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { exit(5) }
        withExtendedLifetime(w) { app.run() }
        exit(6)
    }
}
