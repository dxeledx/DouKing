import AppKit
import ApplicationServices
import Carbon.HIToolbox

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
    func arm(feed: WindowFeed) -> String? {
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
        target = selected
        self.feed = feed
        deadline = Self.now + 20
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "核对投屏窗口与急停状态")
        // 从 DouKing 打开开关后等待用户自己切回目标。不会调用激活窗口或恢复前台的方法。
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] event in
            guard let self, self.ready,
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
        if !ready && Self.now > deadline {
            interrupt("未切回游戏窗口，自动操作已取消")
            return
        }
        if !Self.foreground(target) {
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
        guard ready, !pressing, let target, let feed, target == feed.target,
            let info = feed.info(for: frame), info.time >= acceptAfter
        else { return false }
        return info.bounds == Self.bounds(of: target)
    }

    @discardableResult
    func click(_ point: CGPoint, frame: CGImage) -> String? {
        precondition(Thread.isMainThread)
        guard ready, let target, let feed, target == feed.target else { return "所选窗口尚未就绪" }
        guard !pressing, let info = feed.info(for: frame), info.time >= acceptAfter else {
            return "等待点击后的新画面，请重新核对"
        }
        guard let bounds = Self.bounds(of: target), bounds == info.bounds,
            let position = Self.location(
                point, pixels: CGSize(width: frame.width, height: frame.height),
                content: info.content, bounds: bounds),
            let main = NSScreen.screens.first
        else {
            return "窗口尺寸或位置已变化，请重新核对牌面"
        }
        let screenPoint = NSPoint(x: position.x, y: main.frame.maxY - position.y)
        guard Self.hasAccess else {
            let reason = "系统已停止允许当前进程发送点击，请打开「权限」重新检测"
            interrupt(reason)
            return reason
        }
        guard
            Self.foreground(target) && Self.controlsIdle
                && NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == Int(target.id)
        else {
            let reason = "窗口被遮挡、失焦或输入受阻，已停止自动操作"
            interrupt(reason)
            return reason
        }
        // 与棋眸的窗口投递一致，AppKit 将 local.y 按主屏高度翻转。保留窗口号，
        // 不移动鼠标、不生成全局点击，前台判断与事件实际送达之间切窗也不会误点别的应用。
        let local = NSPoint(x: position.x - bounds.minX, y: main.frame.maxY - (position.y - bounds.minY))
        guard let source = CGEventSource(stateID: .privateState) else { return "无法创建鼠标事件源" }
        source.localEventsSuppressionInterval = 0
        let time = Self.now
        let dwell = 0.042
        func event(_ down: Bool) -> CGEvent? {
            guard
                let ev = NSEvent.mouseEvent(
                    with: down ? .leftMouseDown : .leftMouseUp, location: local,
                    modifierFlags: [], timestamp: time + (down ? 0 : dwell), windowNumber: Int(target.id),
                    context: nil,
                    eventNumber: 0, clickCount: 1, pressure: down ? 1 : 0),
                ev.windowNumber == Int(target.id), let copy = ev.cgEvent?.copy()
            else { return nil }
            copy.setSource(source)
            copy.flags = []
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
