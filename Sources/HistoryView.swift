import SwiftUI
import UniformTypeIdentifiers

struct HistoryPanel: View {
    @ObservedObject var history: GameHistory
    let session: String
    @Environment(\.dismiss) private var dismiss
    @State private var range = 0
    @State private var role = 0
    @State private var strategy = ""
    @State private var failure = ""

    private var items: [GameRecord] {
        history.records.filter { game in
            switch range {
            case 1: guard game.session == session else { return false }
            case 2: guard game.continued else { return false }
            case 3: guard game.session == session && game.continued else { return false }
            default: break
            }
            if role == 1 && game.landlord != .me { return false }
            if role == 2 && (game.landlord == .me || game.landlord == nil) { return false }
            if !strategy.isEmpty && (game.models.count != 1 || game.models.first?.rawValue != strategy) {
                return false
            }
            return true
        }
    }

    var body: some View {
        let rows = items
        let total = GameTotals(games: rows)
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                Image(systemName: "chart.bar.fill").foregroundStyle(Felt.pine)
                Text("对局战绩").font(.title2.bold())
                Spacer()
                Button { export(rows) } label: { Label("导出 CSV", systemImage: "square.and.arrow.up") }
                    .disabled(rows.isEmpty)
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            HStack {
                Picker("范围", selection: $range) {
                    Text("全部").tag(0)
                    Text("本次连线").tag(1)
                    Text("全部续盘").tag(2)
                    Text("本次续盘").tag(3)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 335)
                Spacer()
                Picker("身份", selection: $role) {
                    Text("全部身份").tag(0)
                    Text("地主").tag(1)
                    Text("农民").tag(2)
                }.labelsHidden().frame(width: 100)
                Picker("出牌模型", selection: $strategy) {
                    Text("全部模型").tag("")
                    ForEach(PlayModel.allCases) { model in Text(model.name).tag(model.rawValue) }
                }.labelsHidden().frame(width: 175)
            }
            HStack(spacing: 12) {
                metric("实际胜率", total.rate, "已确认 \(total.completed) 局", primary: true)
                metric("胜负", "\(total.wins) 胜 \(total.losses) 负", "流局 \(rows.filter { $0.result == .draw }.count) 局")
                metric("续盘局数", "\(rows.filter(\.continued).count)", "待确认或中断 \(rows.filter { $0.result == .unknown || $0.result == .interrupted }.count) 局")
                metric("已读欢乐豆净变化", total.changes.isEmpty ? "—" : (total.approximate ? "≈ " : "") + signed(total.changes.reduce(0, +)),
                       "有结算数字 \(total.changes.count) 局")
            }
            VStack(spacing: 0) {
                line(["时间", "来源", "身份", "出牌模型", "结果", "倍数", "欢乐豆", "回读", "补记"], game: nil)
                    .foregroundStyle(Felt.slate).background(Felt.pine.opacity(0.065))
                Divider()
                if rows.isEmpty {
                    VStack(spacing: 9) {
                        Image(systemName: "rectangle.stack").font(.title2)
                        Text("当前范围没有对局记录")
                        Text("结束一局后自动记录。续盘从点击后确认的新一局开始计算。").font(.caption)
                    }.foregroundStyle(Felt.slate).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { game in
                                line(values(game), game: game)
                                Divider()
                            }
                        }
                    }
                }
            }
            .background(.white).clipShape(RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Felt.pine.opacity(0.11)))
            if !history.error.isEmpty || !failure.isEmpty {
                Text(history.error.isEmpty ? failure : history.error).font(.caption).foregroundStyle(Felt.vermilion)
            }
            Text("胜率仅统计已确认胜负的对局。回读为客户端已确认的提交数 / 总提交数。未读到结算显示 —，含“万”的净变化为近似值。")
                .font(.system(size: 11)).foregroundStyle(Felt.slate).fixedSize(horizontal: false, vertical: true)
        }.padding(22).frame(width: 764, height: 503).foregroundStyle(Felt.ink).background(Felt.paper)
    }

    private func metric(_ title: String, _ value: String, _ detail: String, primary: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12, weight: .medium))
            Text(value).font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(primary ? Felt.gold : Felt.ink)
            Text(detail).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
        }.foregroundStyle(primary ? .white : Felt.slate).frame(maxWidth: .infinity, alignment: .leading)
        .padding(13).background(primary ? Felt.pine : Color.white, in: RoundedRectangle(cornerRadius: 12))
    }

    private func signed(_ n: Int) -> String { n > 0 ? "+\(n)" : String(n) }
    private func values(_ g: GameRecord) -> [String] {
        let date = g.started.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
        return [date, g.source, g.role, g.modelLabel, g.result.title, g.score.multiplier.map(String.init) ?? "—",
                g.score.changeText ?? "—", g.submissions == 0 ? "—" : "\(g.confirmed)/\(g.submissions)",
                "\(g.recovered)"]
    }
    private func line(_ values: [String], game: GameRecord?) -> some View {
        let widths: [CGFloat] = [101, 46, 43, 100, 51, 43, 77, 55, 39]
        return HStack(spacing: 13) {
            ForEach(values.indices, id: \.self) { index in
                let result = game?.result
                Text(values[index]).lineLimit(1).minimumScaleFactor(0.75)
                    .fontWeight(index == 4 || game == nil ? .semibold : .regular)
                    .foregroundStyle(index == 4 && result == .win ? Felt.pine :
                                        index == 4 && result == .loss ? Felt.vermilion :
                                        game == nil ? Felt.slate : Felt.ink)
                    .frame(width: widths[index], alignment: index >= 5 ? .trailing : .leading)
            }
        }.font(.system(size: 12)).monospacedDigit().frame(maxWidth: .infinity).frame(height: 33)
        .help(game.map { $0.started.formatted() + " · " + $0.models.map(\.name).joined(separator: " / ") } ?? "")
    }

    private func export(_ rows: [GameRecord]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "DouKing-战绩.csv"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        var lines = ["时间,来源,身份,出牌模型,结果,倍数,欢乐豆变化,回读,补记,底分,最长提交秒数,自动操作,欢乐豆精度"]
        for game in rows {
            var cells = values(game)
            cells[0] = game.started.ISO8601Format()
            cells[3] = game.models.map(\.name).joined(separator: " / ")
            cells[6] = game.score.change.map(String.init) ?? ""
            cells.append(game.score.base.map(String.init) ?? "")
            cells.append(game.seconds.map { String(format: "%.2f", $0) } ?? "")
            cells.append(game.automatic ? "是" : "否")
            cells.append(game.score.change == nil ? "未读到" : (game.score.abbreviation.map { "近似 · " + $0 } ?? "整数"))
            lines.append(cells.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ","))
        }
        do { try ("\u{feff}" + lines.joined(separator: "\r\n")).write(to: file, atomically: true, encoding: .utf8) }
        catch { failure = "无法导出，请检查文件位置" }
    }
}
