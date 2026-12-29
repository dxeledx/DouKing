import AppKit
import CoreImage
import ScreenCaptureKit

/// 只接收系统选择器授权的窗口。状态及图像回调在主队列串行交付。
final class WindowFeed: NSObject, SCContentSharingPickerObserver, SCStreamDelegate, SCStreamOutput {
    var onFrame: ((CGImage) -> Void)?
    var onState: ((String, Bool) -> Void)?
    var onFrameGap: (() -> Void)?

    private let picker = SCContentSharingPicker.shared
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var choosing = false
    private var filter: SCContentFilter?
    private var stream: SCStream?
    private var sourceName = ""
    private var paused = false
    private var awaitingFirstFrame = false
    private var blankSince: TimeInterval?
    private var resizing = false
    private var retries = 0
    private(set) var generation = 0
    private var activeConfiguration: SCStreamConfiguration?
    private var refreshing = false
    private var refreshSerial = 0
    private var lastCapture: TimeInterval = 0

    struct Target: Equatable {
        let id: CGWindowID
        let pid: pid_t
        let generation: Int
    }

    /// 窗口共用标题，甚至同一进程有多个模拟器实例。只允许系统选择器交付的原窗口。
    var target: Target? {
        guard #available(macOS 15.2, *), stream != nil, !choosing, !paused, !awaitingFirstFrame,
            let filter, filter.includedWindows.count == 1, let window = filter.includedWindows.first,
            window.windowID != 0, let pid = window.owningApplication?.processID,
            pid > 0, pid != getpid()
        else { return nil }
        return Target(id: window.windowID, pid: pid, generation: generation)
    }

    // 只保留外部仍在识别的原帧的弱引用。不得把导入图片或上一条流的坐标交给点击器。
    struct FrameInfo {
        weak var image: CGImage?
        let time: TimeInterval
        let bounds: CGRect
        let content: CGRect
    }
    private var recent: [FrameInfo] = []

    func info(for frame: CGImage) -> FrameInfo? {
        guard !paused, !resizing, !choosing, stream != nil else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        return recent.last { $0.image === frame && (0...1.5).contains(now - $0.time) }
    }

    func captureTime(of frame: CGImage) -> TimeInterval? { info(for: frame)?.time }

    /// 仅对原共享流申请新像素。屏幕静止时有些系统只发 idle，不可复制缓存帧充当复核。
    func refresh() {
        guard !choosing, !paused, !resizing, !refreshing, let current = stream,
            let cfg = activeConfiguration, let filter
        else { return }
        let requested = ProcessInfo.processInfo.systemUptime
        refreshSerial += 1
        let serial = refreshSerial
        refreshing = true
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 12)
        current.updateConfiguration(cfg, completionHandler: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.stream === current, self.refreshSerial == serial,
                self.activeConfiguration === cfg
            else { return }
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 6)
            current.updateConfiguration(cfg, completionHandler: nil)
            if !self.paused && !self.choosing && self.lastCapture < requested {
                current.updateContentFilter(filter, completionHandler: nil)
            }
            self.refreshing = false
        }
    }

    override init() {
        super.init()
        picker.add(self)
    }

    deinit { picker.remove(self) }

    func choose(excluding window: NSWindow) {
        guard !choosing else { return }
        choosing = true
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleWindow]
        config.excludedWindowIDs = [window.windowNumber]
        if let id = Bundle.main.bundleIdentifier { config.excludedBundleIDs = [id] }
        config.allowsChangingSelectedContent = false
        picker.defaultConfiguration = config
        picker.isActive = true
        picker.present(using: .window)
    }

    func stop() { finish("已断开") }

    private func detach() {
        generation += 1
        refreshSerial += 1
        refreshing = false
        activeConfiguration = nil
        recent.removeAll()
        lastCapture = 0
        blankSince = nil
        awaitingFirstFrame = false
        let previous = stream
        stream = nil
        previous?.stopCapture(completionHandler: nil)
        paused = false
        resizing = false
    }

    private func finish(_ message: String) {
        detach()
        filter = nil
        choosing = false
        picker.isActive = false
        onState?(message, false)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.choosing else { return }
            self.choosing = false
            // 取消重选时继续接收原窗口，不清空正在显示的牌桌。
            if self.filter == nil { self.picker.isActive = false }
        }
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.choosing else { return }
            self.choosing = false
            if self.filter == nil { self.finish("无法打开选窗器，" + error.localizedDescription) }
        }
    }

    func contentSharingPicker(
        _ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter,
        for stream: SCStream?
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.choosing else { return }
            self.choosing = false
            guard filter.style == .window else {
                self.finish("请只选择一个窗口")
                return
            }
            var name = "已选窗口"
            if #available(macOS 15.2, *) {
                guard filter.includedWindows.count == 1, let window = filter.includedWindows.first,
                    window.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
                else {
                    self.finish("请选择游戏或投屏窗口")
                    return
                }
                name = window.owningApplication?.applicationName ?? window.title ?? name
            }
            self.detach()
            self.filter = filter
            self.sourceName = name
            self.retries = 0
            self.start(filter)
        }
    }

    private func configuration(size: CGSize, scale: CGFloat) -> SCStreamConfiguration {
        let factor = min(max(1, scale), 2000 / max(1, size.width, size.height))
        let cfg = SCStreamConfiguration()
        cfg.width = max(2, Int(size.width * factor) & ~1)
        cfg.height = max(2, Int(size.height * factor) & ~1)
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 6)
        cfg.queueDepth = 3
        cfg.showsCursor = false
        cfg.capturesAudio = false
        cfg.includeChildWindows = false
        cfg.ignoreShadowsSingleWindow = true
        cfg.scalesToFit = true
        cfg.preservesAspectRatio = true
        return cfg
    }

    private func start(_ filter: SCContentFilter) {
        let cfg = configuration(size: filter.contentRect.size, scale: CGFloat(filter.pointPixelScale))
        let current = SCStream(filter: filter, configuration: cfg, delegate: self)
        do {
            try current.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        } catch {
            finish("无法接收窗口画面，" + error.localizedDescription)
            return
        }
        stream = current
        activeConfiguration = cfg
        // SCStream 的启动回调可能早于第一张有效截图。此时还不能绑定自动点击，
        // 否则启动时的空帧会让刚开启的开关立即掉回关闭状态。
        awaitingFirstFrame = true
        onState?("正在连接所选窗口", false)
        current.startCapture { [weak self] error in
            guard let error else { return }
            DispatchQueue.main.async { self?.failed(current, error as NSError) }
        }
        // 静止窗口有时只送达 idle。只向原共享流请求一次新画面，不复用旧像素。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self, weak current] in
            guard let self, let current, self.stream === current, self.awaitingFirstFrame else { return }
            self.refresh()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in self?.failed(stream, error as NSError) }
    }

    private func failed(_ current: SCStream, _ error: NSError) {
        guard current === stream, let filter else { return }
        // 仅在采集服务临时中断时复用原授权。用户停止、系统撤销或关闭原窗口均不重选。
        let transient: [SCStreamError.Code] = [
            .failedApplicationConnectionInvalid,
            .failedApplicationConnectionInterrupted, .failedToStart, .internalError,
        ]
        guard retries < 2, error.domain == SCStreamErrorDomain,
            transient.contains(where: { $0.rawValue == error.code })
        else {
            finish("共享已结束，请重新选择窗口")
            return
        }
        detach()
        let token = generation
        retries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6 * Double(retries)) { [weak self] in
            guard let self, self.generation == token else { return }
            self.start(filter)
        }
        onState?("正在恢复原窗口共享", false)
    }

    // 只读取原流的窗口几何信息，避免为跟随投屏缩放而枚举桌面窗口。
    private func adapt(_ current: SCStream, _ info: [SCStreamFrameInfo: Any], _ pixels: CVPixelBuffer) {
        guard !resizing, let dict = info[.screenRect] as? NSDictionary,
            let rect = CGRect(dictionaryRepresentation: dict), rect.width >= 2, rect.height >= 2,
            let scale = info[.scaleFactor] as? NSNumber
        else { return }
        let cfg = configuration(size: rect.size, scale: CGFloat(scale.doubleValue))
        guard
            abs(cfg.width - CVPixelBufferGetWidth(pixels)) > 6
                || abs(cfg.height - CVPixelBufferGetHeight(pixels)) > 6
        else { return }
        resizing = true
        refreshSerial += 1
        refreshing = false
        activeConfiguration = cfg
        recent.removeAll()
        current.updateConfiguration(cfg) { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.stream === current else { return }
                self.resizing = false
                if let error { self.failed(current, error as NSError) }
            }
        }
    }

    func stream(
        _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard stream === self.stream, type == .screen,
            let all = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]], let info = all.first,
            let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw)
        else { return }
        switch status {
        case .stopped:
            finish("共享已结束，请重新选择窗口")
        case .blank, .suspended:
            // 空帧到达就撤销所有旧坐标。只有同一条流很快恢复才保留本局，
            // 关闭或最小化窗口仍由输入器单独检测，持续失去画面时照常停用。
            guard !paused, !awaitingFirstFrame, blankSince == nil else { return }
            recent.removeAll()
            let gap = ProcessInfo.processInfo.systemUptime
            blankSince = gap
            onFrameGap?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self, weak stream] in
                guard let self, let stream, self.stream === stream, self.blankSince == gap else { return }
                self.paused = true
                self.generation += 1
                self.onState?("等待原窗口恢复画面", true)
            }
        case .complete, .started:
            guard let pixels = sampleBuffer.imageBuffer else { return }
            adapt(stream, info, pixels)
            let image = CIImage(cvPixelBuffer: pixels)
            guard let frame = context.createCGImage(image, from: image.extent) else { return }
            let stamp = CMTimeGetSeconds(sampleBuffer.presentationTimeStamp)
            if stamp.isFinite && !resizing {
                lastCapture = stamp
                recent.removeAll { $0.image == nil || stamp - $0.time > 1.5 }
                // screenRect 以 Quartz 全局逻辑点计量，contentRect 为缩放后内容在采集画布中的逻辑点。
                // 保留两者，避免把双倍 Retina 像素或黑边误投到相邻窗口。
                if let screen = info[.screenRect] as? NSDictionary,
                    let bounds = CGRect(dictionaryRepresentation: screen),
                    let surface = info[.contentRect] as? NSDictionary,
                    let content = CGRect(dictionaryRepresentation: surface),
                    let scale = info[.scaleFactor] as? NSNumber, (1...4).contains(scale.doubleValue)
                {
                    let factor = CGFloat(scale.doubleValue)
                    let rect = content.applying(CGAffineTransform(scaleX: factor, y: factor))
                    recent.append(FrameInfo(image: frame, time: stamp, bounds: bounds, content: rect))
                }
            }
            retries = 0
            blankSince = nil
            if paused || awaitingFirstFrame {
                awaitingFirstFrame = false
                paused = false
                onState?(sourceName, true)
            }
            if stream === self.stream { onFrame?(frame) }
        default:
            // 静止牌桌的 idle 回调没有新像素，不重复送给识别器。
            return
        }
    }
}
