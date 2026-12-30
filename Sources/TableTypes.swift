import Foundation

// 视觉位置与轮转顺序相同。seats 在单局固定，模型编号从首叫者开始。
enum Seat: Int, CaseIterable, Codable {
    case me = 0
    case right = 1
    case left = 2
    var label: String { ["我", "右家", "左家"][rawValue] }
    func next(_ n: Int = 1) -> Seat { Seat(rawValue: (rawValue + (n % 3) + 3) % 3)! }
}

struct Word {
    let text: String
    let box: CGRect
    let score: Float
}

enum Command: Hashable {
    case bid(Int)
    case choice(TableChoice, Int)
    case double(Int)
    case play, pass
}

struct Buttons {
    var layout = TableLayout.classic
    var rules = RuleChoice.auto
    var declarations = [Declaration]()
    var blocked = false
    var targets: [Command: CGRect] = [:]
    var offered: Set<Command> = []
    var rowEnabled = false
    // 闹钟的颜色随倒计时变化，只用于限时处理，不进入两帧牌面一致性判断。
    var clockBox: CGRect?
    var rowWords = [Word]()
    var reviewed = false
    var clockVisible = false
    var clockUrgent = false
    var secondsLeft: Int?
    var forcedPass = false
    var bids: [Seat: Int] = [:]
    var doubles: [Seat: Int] = [:]
    var passes: Set<Seat> = []
    var settlement = false
    // 仅给自动采样区分不同结算弹窗，不作为确认终局或允许点击的依据。
    var settlementDialog: String?
    var reviewedBeanNumeral: String?
    var score = TableScore()
    // 仅用于解除客户端托管，不参加叫分或出牌按钮的判定。
    var cancelManaged: CGRect?
    var words: [Word] = []

    // 托管只是客户端接管了输入，公开动作仍然有效。与充值弹窗、特殊玩法分别处理。
    var managed: Bool {
        words.contains {
            let text = $0.text.filter { !$0.isWhitespace }
            return text.contains("取消托管") || text.contains("托管中")
        }
    }
    var coveredDouble: Bool { offered == [.double(1)] && rowEnabled }
}

struct TableRead {
    var played: [Seat: [RankHit]] = [:]
    var bottom: [RankHit] = []
    var remaining: [Seat: Int] = [:]
    var landlord: Seat?
    var turn: Seat?
    var passes: Set<Seat> = []
}
