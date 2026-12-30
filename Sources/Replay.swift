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

    // 可选地复原手动框选的模拟器侧栏和操作行。只解码用户配置和帧名，绝不读取
    // 自动检测的布局、手牌、出牌、模型回包或点击记录作为答案。
    private struct RecordedFrame: Decodable {
        struct Options: Decodable {
            let layoutPreference: TableLayout?
            let rules: RuleChoice?
            let regions: [String: [CGFloat]]
        }
        let event: String
        let image: String?
        let scene: Options?
    }

    private static func savedOptions(in folder: URL) throws -> [String: TablePreset] {
        let log = folder.appendingPathComponent("events.jsonl")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var result = [String: TablePreset]()
        let bytes = try Data(contentsOf: log, options: .mappedIfSafe)
        for line in bytes.split(separator: 10) {
            let entry = try decoder.decode(RecordedFrame.self, from: line)
            guard entry.event == "frame", let image = entry.image, let opts = entry.scene else { continue }
            let areas = try opts.regions.mapValues { field -> CGRect in
                guard field.count == 4, field[2] > 0, field[3] > 0 else { throw RoundError("无效的框选区域") }
                return CGRect(x: field[0], y: field[1], width: field[2], height: field[3])
            }
            let profile = TableProfile(layout: opts.layoutPreference ?? .auto, rules: opts.rules ?? .auto)
            let preset = TablePreset(name: "复盘", profile: profile, areas: areas)
            guard preset.valid, result[image] == nil else { throw RoundError("框选区域无效或图片记录重复") }
            result[image] = preset
        }
        return result
    }

    static func run(_ directory: URL, savedLayout: Bool = false, model: PlayModel = .maxADP) throws {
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
        let options = savedLayout ? try savedOptions(in: base.deletingLastPathComponent()) : [:]
        if savedLayout && files.contains(where: { options["frames/" + $0.lastPathComponent] == nil }) {
            throw RoundError("采样记录与图片不匹配，请检查局目录或移除 --saved-layout")
        }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var previous: Scene?
        let handCache = HandCache()
        var observer = RoundObserver()
        var lastRequest: MoveRequest?
        var lastReply: MoveReply?
        var excluded: String?
        var serial = 0
        for path in files {
            try autoreleasepool {
                var report = Report(frame: path.lastPathComponent)
                if let image = Photo.decode(path) {
                    let preset = options["frames/" + path.lastPathComponent]
                    let areas = preset?.areas ?? [:]
                    let start = ProcessInfo.processInfo.systemUptime
                    let scene = Scene.read(
                        image, regions: areas, expected: observer.round.remaining[.me], cache: handCache,
                        knownHand: observer.round.hand, profile: preset?.profile ?? TableProfile())
                    report.recognitionMS = Int(1000 * (ProcessInfo.processInfo.systemUptime - start))
                    report.scene = SampleScene(scene, regions: areas)
                    let before = observer.round
                    do {
                        if let restricted = scene.facts.unsupportedMode { excluded = restricted }
                        if let reason = excluded {
                            observer = RoundObserver()
                            lastRequest = nil
                            lastReply = nil
                            if scene.facts.settlement { excluded = nil }
                            throw RoundError(reason + " · 不使用普通场模型")
                        }
                        let applied = try observer.ingest(
                            scene.facts, previous: previous?.facts, sent: nil, live: true)
                        if before != observer.round {
                            lastRequest = nil
                            lastReply = nil
                        }
                        if !applied {
                            report.status = observer.waitingReason(scene.facts)
                        } else if let hold = observer.block(scene.facts) {
                            report.status = hold
                        } else if var req = observer.round.request {
                            req.model = model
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
