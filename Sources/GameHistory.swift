import Foundation
import Combine

extension RoundState {
    // 识别采样、战绩和续盘必须使用同一个换局边界。拿底牌或补读手牌不能增加一局。
    func startsNewGame(after before: RoundState, in e: Evidence) -> Bool {
        if before.phase == .end && phase != .end { return true }
        if before.phase == .play && phase == .bid && e.bidding && e.rowEnabled { return true }
        return (before.first != nil || before.segmentCounts != nil) && first != nil
            && before.initial != initial && !before.missingBottom && !missingBottom
            && snapshot == nil && (e.bidding || e.offer == .call || e.offer == .rob)
    }
}

// 不保存窗口名、昵称、手牌或画面。采样开关与对局战绩互不依赖。
struct GameRecord: Identifiable, Codable, Equatable {
    let id: String
    let session: String
    let started: Date
    var ended: Date?
    var continued: Bool
    var automatic: Bool
    var layout: TableLayout
    var landlord: Seat?
    var result: GameResult = .unknown
    var models: [PlayModel] = []
    var score = TableScore()
    var decisions = 0
    var submissions = 0
    var recovered = 0
    var confirmed = 0
    var seconds: Double?
    var role: String {
        guard let landlord else { return "待定" }
        return landlord == .me ? "地主" : "农民"
    }
    var modelLabel: String {
        if models.count > 1 { return "混合" }
        return models.first?.short ?? "—"
    }
    var source: String {
        if continued { return "续盘" }
        return automatic ? "接管" : "手动"
    }
}

struct GameTotals {
    let games: [GameRecord]
    var wins: Int { games.filter { $0.result == .win }.count }
    var losses: Int { games.filter { $0.result == .loss }.count }
    var completed: Int { wins + losses }
    var rate: String {
        completed == 0 ? "—" : String(format: "%.1f%%", Double(wins) * 100 / Double(completed))
    }
    var approximate: Bool { games.contains { $0.result.decided && $0.score.abbreviation != nil } }
    var changes: [Int] { games.filter { $0.result.decided }.compactMap(\.score.change) }
    var summary: String { "\(wins) 胜 \(losses) 负 · \(rate)" }
}

final class GameHistory: ObservableObject {
    @Published private(set) var records = [GameRecord]()
    @Published private(set) var error = ""
    private(set) var current: GameRecord?
    private var sawAction = false
    private var conflicting = false
    private var previousScore = TableScore()
    private var lastStamp: TimeInterval = 0
    private var requestTime: TimeInterval?
    private var submitted: SentMove?
    private let url: URL
    private var writable = true

    init(samples: URL) {
        let root = samples.standardizedFileURL == SampleStore.defaultRoot.standardizedFileURL
            ? samples.deletingLastPathComponent() : samples
        url = root.appendingPathComponent("History", isDirectory: true).appendingPathComponent("games.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let list = try JSONDecoder().decode([GameRecord].self, from: Data(contentsOf: url))
            guard Set(list.map(\.id)).count == list.count else { throw RoundError("记录重复") }
            records = list
        } catch {
            writable = false
            self.error = "本机战绩文件无法读取，已保留原件，本次只在内存统计"
        }
    }

    func games(in session: String) -> [GameRecord] { records.filter { $0.session == session } }

    private func save(_ game: GameRecord) {
        if let i = records.firstIndex(where: { $0.id == game.id }) {
            guard records[i] != game else { return }
            records[i] = game
        } else {
            records.insert(game, at: 0)
        }
        guard writable else { return }
        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(records).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            error = ""
        } catch {
            self.error = "战绩保存失败，本次统计仍可导出"
        }
    }

    func interrupt() {
        if var game = current, game.ended == nil, sawAction {
            game.ended = Date()
            game.result = .interrupted
            save(game)
        }
        current = nil
        sawAction = false
        conflicting = false
        requestTime = nil
        submitted = nil
        previousScore = TableScore()
        lastStamp = 0
    }

    func requested(capture: TimeInterval) {
        guard var game = current, game.ended == nil else { return }
        game.decisions += 1
        if requestTime == nil { requestTime = capture }
        current = game
    }

    // 以实际采用的出牌模型统计，开局宣告、失败请求和迟到回包不占模型名额。
    func used(_ model: PlayModel) {
        guard var game = current, game.ended == nil, !game.models.contains(model) else { return }
        game.models.append(model)
        current = game
    }

    func sent(_ move: SentMove, at time: TimeInterval) {
        guard var game = current, game.ended == nil, submitted?.before != move.before else { return }
        game.submissions += 1
        if let start = requestTime, time >= start {
            game.seconds = max(game.seconds ?? 0, time - start)
        }
        submitted = move
        current = game
    }

    func observe(before: RoundState, after: RoundState, scene: Scene, capture: TimeInterval,
                 session: String, automatic: Bool, continued: Bool) {
        let e = scene.facts
        if after.startsNewGame(after: before, in: e) { interrupt() }
        if current == nil, after.phase != .end, after.phase != .waiting,
            after.first != nil || after.segmentCounts != nil
        {
            current = GameRecord(id: UUID().uuidString, session: session, started: Date(),
                                 continued: continued, automatic: automatic, layout: e.layout)
        }
        guard var game = current else { return }
        let score = scene.buttons.score
        if game.ended == nil {
            game.landlord = after.landlord ?? game.landlord
            game.automatic = game.automatic || automatic
            if after.phase == .play || !after.plays.isEmpty { sawAction = true }
            if before != after {
                if let move = submitted, move.confirmed(by: after) { game.confirmed += 1 }
                submitted = nil
                requestTime = nil
                if after.snapshot != before.snapshot && after.snapshot != nil
                    || after.unknownCount > before.unknownCount
                    || !after.replayedPlays.isSubset(of: before.replayedPlays)
                { game.recovered += 1 }
            }
            // 局中读数有时缺最后一位。同一位置两张新帧一致后更新，缺字时保留最近确认值。
            if capture > lastStamp && !e.settlement && !e.managed && !scene.buttons.blocked {
                if let n = score.base, n == previousScore.base { game.score.base = n }
                if let n = score.multiplier, n == previousScore.multiplier { game.score.multiplier = n }
                if let n = score.balance, n == previousScore.balance { game.score.balance = n }
                previousScore = score
                lastStamp = capture
            }
        }
        guard after.phase == .end, sawAction || after.personalResult == .draw else {
            current = game
            return
        }
        if game.ended == nil { game.ended = Date() }
        let result = after.personalResult
        if result == .draw {
            game.result = .draw
        } else if !conflicting {
            if result.decided {
                if game.result.decided && game.result != result { conflicting = true }
                game.result = result
            }
            if let seen = score.result, seen.decided, e.settlement {
                if game.result.decided && seen != game.result { conflicting = true }
                if seen == result || score.change != nil || (capture > lastStamp && previousScore.result == seen) {
                    game.result = seen
                }
            }
            if let n = score.change, game.result.decided, e.settlement {
                if let old = game.score.change, old != n { conflicting = true }
                game.score.change = n
                game.score.abbreviation = score.abbreviation
                game.score.base = score.base
                game.score.multiplier = score.multiplier
                game.score.hasColumns = true
            }
            if e.settlement { previousScore = score; lastStamp = capture }
        }
        if conflicting {
            game.result = .unknown
            game.score.change = nil
            game.score.abbreviation = nil
        }
        // 零余量、胜负动画、结算数字可以分几次抵达，同一 ID 原位补全。
        current = game
        save(game)
    }
}
