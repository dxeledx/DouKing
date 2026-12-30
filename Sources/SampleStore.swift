import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// 样本中的座位按画面命名，区别于模型输入按首叫顺序定义的 seat。
extension Seat {
    var sampleName: String { ["me", "right", "left"][rawValue] }
}
extension Command {
    var sampleName: String {
        switch self {
        case .choice(let k, let v): return k.rawValue + "_" + String(v)
        case .bid(let v): return "bid_\(v)"
        case .double(let v): return "double_\(v)"
        case .pass: return "pass"
        case .play: return "play"
        }
    }
}

extension CGRect {
    var sampleBox: [CGFloat] { [minX, minY, width, height] }
}

struct SampleHit: Encodable {
    let rank: String
    let score: Float
    let red: Bool
    let box: [CGFloat]
    let verifiedJoker: Bool
    init(_ hit: RankHit) {
        rank = hit.rank
        score = hit.score
        red = hit.red
        box = hit.box.sampleBox
        verifiedJoker = hit.verifiedJoker
    }
}

struct SampleScene: Encodable {
    let layout, layoutPreference, rules: String
    let unsupportedMode: String?
    let board: [CGFloat]
    let declarations: [Declaration]
    let blocked: Bool
    let hand, bottom: [SampleHit]
    let played: [String: [SampleHit]]
    let remaining, bids, doubles: [String: Int]
    let passes: [String]
    let landlord, turn: String?
    let targets: [String: [CGFloat]]
    let offered: [String]
    let rowEnabled, settlement, managed, coveredDouble, dragging, previewOnly: Bool
    let clockVisible, clockUrgent, forcedPass: Bool
    let secondsLeft: Int?
    let cancelManaged: [CGFloat]?
    let issue: String
    let score: TableScore?
    let regions: [String: [CGFloat]]

    init(_ scene: Scene, regions areas: [String: CGRect]) {
        let e = scene.facts
        score = scene.buttons.score == TableScore() ? nil : scene.buttons.score
        board = scene.space.frame.sampleBox
        layout = e.layout.rawValue
        layoutPreference = scene.layoutPreference.rawValue
        unsupportedMode = e.unsupportedMode
        rules = e.rules.rawValue
        declarations = e.declarations
        blocked = scene.buttons.blocked
        // 保留识别器给出的原始顺序和框，不能用记牌器排序后的列表覆盖训练素材。
        hand = scene.hand.map(SampleHit.init)
        bottom = scene.table.bottom.map(SampleHit.init)
        played = Dictionary(
            uniqueKeysWithValues: scene.table.played.map { ($0.key.sampleName, $0.value.map(SampleHit.init)) })
        remaining = Dictionary(uniqueKeysWithValues: e.remaining.map { ($0.key.sampleName, $0.value) })
        bids = Dictionary(uniqueKeysWithValues: e.bids.map { ($0.key.sampleName, $0.value) })
        doubles = Dictionary(uniqueKeysWithValues: e.doubles.map { ($0.key.sampleName, $0.value) })
        passes = scene.buttons.passes.union(scene.table.passes).map(\.sampleName).sorted()
        landlord = e.landlord?.sampleName
        turn = e.turn?.sampleName
        offered = e.offered.map(\.sampleName).sorted()
        targets = Dictionary(
            uniqueKeysWithValues: scene.buttons.targets.map { ($0.key.sampleName, $0.value.sampleBox) })
        rowEnabled = e.rowEnabled
        clockVisible = scene.buttons.clockVisible
        clockUrgent = scene.buttons.clockUrgent
        forcedPass = e.forcedPass
        secondsLeft = scene.buttons.secondsLeft
        settlement = e.settlement
        managed = e.managed
        cancelManaged = scene.buttons.cancelManaged?.sampleBox
        previewOnly = scene.previewOnly
        dragging = e.dragging
        coveredDouble = e.coveredDouble
        issue = e.issue
        regions = areas.mapValues(\.sampleBox)
    }
}

struct SampleRound: Encodable {
    let offer: TableChoice?
    let declarations: [Declaration]
    let mode, stage: String
    let first, landlord, next: String?
    let initial, bottom, hand: [String]
    let bids, doubles: [Int]
    let inferredPasses: [Int]
    let inferredPlays: [Int]
    let unknownCount: Int
    let possibleHistories: Int
    let replayedPlays: [Int]
    let segmentStart: [String: Int]?
    // 快照中的 counts 和 spent 按我、右、左排列，leader 是这一段的首个行动者。
    let snapshot: ResumeSnapshot?
    let savedHistory: [String]?
    let blindOffer, missingBottom: Bool
    let plays: [[String]]
    let remaining: [String: Int]
    let ended: Bool
    let outcome: String
    let finishBadge: String?

    init(_ state: RoundState) {
        offer = state.offer
        declarations = state.declarations
        mode = state.mode
        stage = state.stage
        first = state.first?.sampleName
        landlord = state.landlord?.sampleName
        next = state.next?.sampleName
        initial = state.initial
        bottom = state.bottom
        hand = state.hand
        bids = state.bids
        doubles = state.doubles
        inferredPasses = state.inferredPasses.sorted()
        inferredPlays = state.inferredPlays.sorted()
        unknownCount = state.unknownCount
        possibleHistories = state.possibleHistories.count
        snapshot = state.snapshot
        replayedPlays = state.replayedPlays.sorted()
        savedHistory = state.savedHistory.isEmpty ? nil : state.savedHistory
        segmentStart = state.segmentCounts.map { counts in
            Dictionary(uniqueKeysWithValues: counts.map { ($0.key.sampleName, $0.value) })
        }
        blindOffer = state.blindOffer
        missingBottom = state.missingBottom
        plays = state.plays
        remaining = Dictionary(uniqueKeysWithValues: state.remaining.map { ($0.key.sampleName, $0.value) })
        ended = state.phase == .end
        finishBadge = state.finishBadge?.sampleName
        // 公开动作或有余牌佐证的胜利角标才能判定胜方，单独看到结算页不能推断。
        if state.bids == [0, 0, 0] {
            outcome = "draw"
        } else if let lord = state.landlord, let winner = state.finisher {
            outcome = lord == winner ? "landlord" : "farmers"
        } else {
            outcome = "unknown"
        }
    }
}

struct SampleEvent: Encodable {
    let schema = 1
    let sessionID, gameID: String
    let seq: Int
    let timeMS: Int64
    let event: String
    var frameID: Int?
    var image: String?
    var imageOmitted: String?
    var width, height: Int?
    var captureMS, recognitionMS: Int64?
    var stable, automatic: Bool?
    var reasons: [String]?
    var scene: SampleScene?
    var before, state: SampleRound?
    var version, model, reason: String?
    var decisionID: Int?
    var request: MoveRequest?
    var reply: MoveReply?
    var elapsedMS: Int?
    var action: String?
    var point, box: [CGFloat]?
    var index: Int?
    var from, to: String?
    var cards: [String]?
    var linkedClick: Int?
    var confirmed: Bool?
}

struct SampleProgress {
    var frames = 0
    var skipped = 0
    var error = ""
}

// 每次采样会话只用一个写入器。编码 JPEG、序列化、配额检查均在后台进行，绝不阻塞识别和点击。
final class SampleStore {
    static let defaultRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("DouKing/Samples", isDirectory: true)
    static let queue = DispatchQueue(label: "local.douking.samples", qos: .utility)
    private static let buffers = DispatchSemaphore(value: 5)
    private let root: URL
    private let quota: Int64
    private let reserve: Int64
    private let fm = FileManager.default
    private var used: Int64?
    private var folder: URL?
    private var progress = SampleProgress()
    private let report: (SampleProgress) -> Void
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return e
    }()

    init(
        root: URL = defaultRoot, quota: Int64 = 2_000_000_000, reserve: Int64 = 1_000_000_000,
        report: @escaping (SampleProgress) -> Void
    ) {
        self.root = root
        self.quota = quota
        self.reserve = reserve
        self.report = report
    }

    private func prepare(_ event: SampleEvent) throws -> URL {
        if let folder, folder.lastPathComponent == event.gameID { return folder }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: Date(timeIntervalSince1970: Double(event.timeMS) / 1000))
        let directory = root.appendingPathComponent(day).appendingPathComponent(event.gameID)
        try fm.createDirectory(
            at: directory.appendingPathComponent("frames"), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        if used == nil {
            var size: Int64 = 0
            var scanError: Error?
            guard
                let files = fm.enumerator(
                    at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                    options: [],
                    errorHandler: { _, error in
                        scanError = error
                        return false
                    })
            else {
                throw RoundError("无法读取样本目录")
            }
            for case let url as URL in files {
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                if info.isRegularFile == true { size += Int64(info.fileSize ?? 0) }
            }
            if let scanError { throw scanError }
            used = size
        }
        folder = directory
        return directory
    }

    private func check(_ count: Int) throws {
        guard (used ?? 0) + Int64(count) <= quota else {
            throw RoundError("样本达到 2 GB，请移出部分样本后重新开启")
        }
        let free = (try fm.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? NSNumber)?.int64Value
        guard let free, free >= reserve + Int64(count) else { throw RoundError("磁盘可用空间不足 1 GB，采样已停止") }
    }

    private func jpeg(_ frame: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else {
            throw RoundError("无法创建采样图片")
        }
        CGImageDestinationAddImage(
            dst, frame, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw RoundError("采样图片编码失败") }
        return data as Data
    }

    private func append(_ row: SampleEvent, _ frame: CGImage?) throws {
        let folder = try prepare(row)
        var event = row
        let data = try frame.map(jpeg)
        if data != nil, let id = event.frameID {
            event.image = String(format: "frames/%06d.jpg", id)
        } else if event.event == "frame" {
            event.imageOmitted = "queue_busy"
        }
        var line = try encoder.encode(event)
        line.append(10)
        try check(line.count + (data?.count ?? 0))
        let log = folder.appendingPathComponent("events.jsonl")
        if !fm.fileExists(atPath: log.path) {
            try Data().write(to: log, options: .withoutOverwriting)
        }
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        try handle.seekToEnd()
        // 先完整落盘图片，随后才在日志中引用。即使强退也可读取之前的完整行。
        if let data, let path = event.image {
            try data.write(to: folder.appendingPathComponent(path), options: .atomic)
        }
        try handle.write(contentsOf: line)
        used = (used ?? 0) + Int64(line.count + (data?.count ?? 0))
        if event.event == "frame" {
            if data != nil { progress.frames += 1 } else { progress.skipped += 1 }
        }
    }

    func push(_ row: SampleEvent, frame: CGImage? = nil) {
        // 写盘繁忙时只丢弃像素，不丢掉该帧的识别数据和动作顺序。
        let image: CGImage? = frame != nil && Self.buffers.wait(timeout: .now()) == .success ? frame : nil
        Self.queue.async { [self] in
            defer { if image != nil { Self.buffers.signal() } }
            guard progress.error.isEmpty else { return }
            do {
                try autoreleasepool { try append(row, image) }
                if row.event != "frame" { return }
            } catch { progress.error = "采样已停 · " + error.localizedDescription }
            let latest = progress
            DispatchQueue.main.async { [report] in report(latest) }
        }
    }

    static func flush() { queue.sync {} }
}
