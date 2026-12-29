import CoreGraphics
import Foundation

// 将实局截图按编号重新送入正式识别和记牌流程。无需原始识别结果、答案或用户操作记录，
// 也不创建 WindowFeed/WindowInput。回放时永远不向客户端发送任何事件。
enum Replay {
    private struct Report: Encodable {
        let frame: String
        var recognitionMS: Int = 0
        var scene: SampleScene?
        var state: SampleRound?
        var status: String?
        var request: MoveRequest?
        var reply: MoveReply?
        var elapsedMS: Int?
        var plan: String?
        var point: [CGFloat]?
    }

    static func run(_ directory: URL) throws {
        let fm = FileManager.default
        let frames = directory.appendingPathComponent("frames", isDirectory: true)
        let base = fm.fileExists(atPath: frames.path) ? frames : directory
        let files = try fm.contentsOfDirectory(
            at: base, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles
        ).filter { url in
            guard ["jpg", "jpeg", "png"].contains(url.pathExtension.lowercased()),
                let props = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            else { return false }
            return props.isRegularFile == true && props.isSymbolicLink != true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !files.isEmpty else { throw RoundError("没有找到可回放的帧") }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var previous: Scene?
        let handCache = HandCache()
        var observer = RoundObserver()
        var lastRequest: MoveRequest?
        var lastReply: MoveReply?
        var serial = 0
        for path in files {
            try autoreleasepool {
                var report = Report(frame: path.lastPathComponent)
                if let image = Photo.decode(path) {
                    let start = ProcessInfo.processInfo.systemUptime
                    let scene = Scene.read(
                        image, expected: observer.round.remaining[.me], cache: handCache,
                        knownHand: observer.round.hand)
                    report.recognitionMS = Int(1000 * (ProcessInfo.processInfo.systemUptime - start))
                    report.scene = SampleScene(scene, regions: [:])
                    let before = observer.round
                    do {
                        let applied = try observer.ingest(
                            scene.facts, previous: previous?.facts, sent: nil, live: true)
                        if before != observer.round {
                            lastRequest = nil
                            lastReply = nil
                        }
                        if !applied {
                            report.status = "等待同一手牌或余量确认"
                        } else if let hold = observer.block(scene.facts) {
                            report.status = hold
                        } else if var req = observer.round.request {
                            if req != lastRequest {
                                lastRequest = req
                                serial += 1
                                req.id = serial
                                let t = ProcessInfo.processInfo.systemUptime
                                let answer = MaxEngine.shared.run(req)
                                report.request = req
                                report.reply = answer
                                report.elapsedMS = Int(1000 * (ProcessInfo.processInfo.systemUptime - t))
                                lastReply = answer
                            }
                            if let answer = lastReply {
                                report.status = answer.text
                                // 仅检查从这一幅图开始会计划的第一步。下一张真实截图按玩家实际出牌继续。
                                var action = ConfirmedAction(observer.round, answer)
                                switch action.step(image, scene: scene, observer: observer) {
                                case .select(let point):
                                    report.plan = "select"
                                    report.point = [point.x, point.y]
                                case .commit(let point, let move):
                                    report.plan = move.command.sampleName
                                    report.point = [point.x, point.y]
                                case .stop(let reason): report.plan = "stop · " + reason
                                case .wait(let reason): report.plan = "wait · " + reason
                                }
                            }
                        }
                    } catch { report.status = error.localizedDescription }
                    previous = scene
                } else {
                    report.status = "图片无法解码"
                }
                report.state = SampleRound(observer.round)
                var line = try encoder.encode(report)
                line.append(10)
                try FileHandle.standardOutput.write(contentsOf: line)
            }
        }
    }
}
