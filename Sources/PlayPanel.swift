import SwiftUI

struct PlayPanel: View {
    @ObservedObject var desk: Desk
    @State private var confirmReset = false
    @State private var showRoutes = false
    @State private var confirmNext = false

    private let seats: [Seat] = [.left, .me, .right]

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 570
            VStack(spacing: 0) {
                decision(compact)
                VStack(spacing: compact ? 7 : 10) {
                    players(compact)
                    counter
                    log
                    actions
                }
                .padding(.horizontal, 14)
                .padding(.vertical, compact ? 8 : 11)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background(.white.opacity(0.78))
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(Felt.pine.opacity(0.10), lineWidth: 1)
            )
        }
        .frame(width: 332)
        .frame(minHeight: 470)
        .foregroundStyle(Felt.ink)
        .alert("重置本局？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("重置", role: .destructive) { desk.resetRound() }
        } message: {
            Text("将清空本局的出牌记录和记牌器。")
        }
    }

    private func decision(_ compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 9) {
            HStack(spacing: 6) {
                Image(systemName: "suit.spade.fill").foregroundStyle(Felt.gold)
                ModelPicker(desk: desk).font(.system(size: 13, weight: .bold, design: .rounded))
                Spacer()
                if let seconds = desk.secondsLeft {
                    Label("\(seconds) 秒", systemImage: "timer")
                        .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(seconds <= 5 ? Felt.gold : Color.white.opacity(0.82))
                }
                Text(desk.round.stage).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Felt.gold).padding(.horizontal, 9).padding(.vertical, 4)
                    .background(.white.opacity(0.11), in: Capsule())
            }
            HStack(spacing: 7) {
                Text(desk.decisionTitle)
                    .font(.system(size: compact ? 19 : 23, weight: .bold, design: .rounded))
                    .foregroundStyle(desk.advice.isEmpty ? Color.white : Felt.gold)
                    .minimumScaleFactor(0.60).lineLimit(2)
                    .textSelection(.enabled).help(desk.decisionTitle)
                Spacer(minLength: 0)
                let badge = desk.indicator
                Button { desk.showingHistory = true } label: {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(badge.name).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.82))
                        Text(badge.value).monospacedDigit().font(.system(size: 17, weight: .bold))
                            .foregroundStyle(Felt.gold)
                    }.frame(minWidth: 65, alignment: .trailing).fixedSize()
                }.buttonStyle(.plain).help(badge.help + "。点按查看战绩。")
                .accessibilityLabel(badge.name + " " + badge.value)
            }
            Text(desk.detail).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.83))
                .lineLimit(2).fixedSize(horizontal: false, vertical: true).help(desk.detail)
            Rectangle().fill(Color.white.opacity(0.15)).frame(height: 1)
            automation
            if desk.live {
                HStack(spacing: 6) {
                    Button { desk.showingHistory = true } label: {
                        Label(GameTotals(games: desk.history.games(in: desk.sessionID)).summary,
                              systemImage: "chart.bar.fill")
                    }.buttonStyle(.plain).monospacedDigit().help("本次连线实际战绩")
                    Spacer(minLength: 2)
                    if desk.rematch.started > 0 {
                        Text("续 \(desk.rematch.started) 局").monospacedDigit()
                    }
                    Text("急停 ⌃⌥.").fontWeight(.semibold)
                }.font(.system(size: 11)).foregroundStyle(.white.opacity(0.84)).lineLimit(1)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, compact ? 10 : 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Felt.pine, Color(red: 0.026, green: 0.202, blue: 0.185)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .foregroundStyle(.white)
    }

    private var automation: some View {
        HStack(spacing: 7) {
            Toggle("自动操作", isOn: Binding(get: { desk.automatic }, set: { desk.setAutomatic($0) }))
                .disabled(!desk.automatic && (!desk.live || desk.paused || desk.unsupportedMode != nil))
                .help(desk.live ? desk.route.explanation : "连接实时窗口后可开启")
            Spacer(minLength: 0)
            Toggle("自动续盘", isOn: Binding(get: { desk.rematch.enabled }, set: { on in
                if on { confirmNext = true } else { desk.setRematch(false) }
            }))
            .disabled(!desk.rematch.enabled && !desk.canRematch)
            .help(desk.rematch.enabled ? desk.rematch.message : (desk.plan.steps == 0 ? "请先在续盘设置中选择或添加方案" : "只在结算后代点下一局，开关不跨连线保留"))
            .alert("开启自动续盘？", isPresented: $confirmNext) {
                Button("取消", role: .cancel) {}
                Button("开启") { desk.setRematch(true) }
            } message: {
                let count = desk.plan.limit == 0 ? "持续至手动关闭" : "最多续 \(desk.plan.limit) 局"
                let actions = desk.plan.happy.map(\.name).joined(separator: "、")
                Text("使用「\(desk.plan.name)」，\(count)。" +
                     (actions.isEmpty ? "" : "欢乐场会按已选步骤处理 " + actions + "。") +
                     "下一局可能按场次规则扣除游戏豆。急停 ⌃⌥. 会同时关闭出牌和续盘。")
            }
            Button(action: desk.openRematchEditor) {
                Image(systemName: "slider.horizontal.3").frame(width: 22, height: 23)
                    .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }.buttonStyle(.plain).help("续盘设置与截图选点").accessibilityLabel("续盘设置")
            Button { showRoutes.toggle() } label: {
                HStack(spacing: 3) {
                    Image(systemName: "cursorarrow.click")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                }.frame(width: 35, height: 23)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }.buttonStyle(.plain).help(desk.route.label + " · " + desk.route.explanation)
                .accessibilityLabel("窗口点击方式，" + desk.route.label)
                .popover(isPresented: $showRoutes, arrowEdge: .bottom) { routeOptions }
        }.toggleStyle(.switch).controlSize(.small).tint(.mint)
        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
    }

    private var routeOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("窗口点击方式").font(.headline)
            ForEach(InputRoute.allCases) { route in
                Button {
                    desk.chooseRoute(route)
                    showRoutes = false
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: desk.route == route ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(desk.route == route ? Felt.pine : Felt.slate)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(route.label).font(.system(size: 13, weight: .semibold))
                            Text(route.explanation).font(.system(size: 12)).foregroundStyle(Felt.slate)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }.padding(9).contentShape(Rectangle())
                        .background(
                            desk.route == route ? Felt.pine.opacity(0.07) : .clear,
                            in: RoundedRectangle(cornerRadius: 9))
                }.buttonStyle(.plain)
            }
            if desk.acceptingInput { Text("切换方式会停止自动操作和跟随此方式的续盘。").font(.caption).foregroundStyle(Felt.vermilion) }
        }.frame(width: 292).padding(15).foregroundStyle(Felt.ink).background(Felt.paper)
    }

    private func players(_ compact: Bool) -> some View {
        let unmatched = desk.unmatchedCounts
        let next = desk.visibleTurn
        let last = desk.round.last
        var remaining = desk.round.remaining
        if let seat = desk.round.finishBadge { remaining[seat] = 0 }
        return VStack(spacing: compact ? 3 : 5) {
            HStack(spacing: 6) {
                Text("底牌").font(.system(size: 13, weight: .semibold))
                ForEach(0..<3, id: \.self) { index in
                    let value = desk.round.bottom.indices.contains(index) ? desk.round.bottom[index] : "–"
                    Text(value)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(value == "大王" ? Felt.vermilion : Felt.pine)
                        .frame(width: 28, height: 21)
                        .background(Felt.pine.opacity(0.065), in: RoundedRectangle(cornerRadius: 4))
                }
                Spacer(minLength: 3)
                Text(
                    next.map { "轮到" + $0.label }
                        ?? (!unmatched.isEmpty ? "核对余量" : (desk.round.phase == .end ? "本局结束" : "等待轮次"))
                )
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Felt.pine)
            }
            HStack(spacing: 6) {
                Text("座位").frame(width: 82, alignment: .leading)
                Text("最近动作")
                Spacer()
                Text("剩余")
            }
            .padding(.horizontal, 7)
            .font(.system(size: 11, weight: .medium)).foregroundStyle(Felt.slate)
            ForEach(seats, id: \.self) { seat in
                let active = seat == next
                let move = last[seat] ?? "–"
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Circle().fill(active ? Felt.pine : Felt.pine.opacity(0.13)).frame(width: 6, height: 6)
                        Text(seat.label).fontWeight(active ? .bold : .medium)
                        if seat == desk.round.landlord {
                            Text("地主").font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Felt.ink)
                                .padding(.vertical, 1).padding(.horizontal, 3)
                                .background(Felt.gold.opacity(0.79), in: RoundedRectangle(cornerRadius: 3))
                        }
                    }.frame(width: 82, alignment: .leading)
                    Text(move).lineLimit(1).minimumScaleFactor(0.83).help(move)
                        .foregroundStyle(move == "不出" ? Felt.slate : Felt.ink)
                    Spacer(minLength: 0)
                    if let seen = unmatched[seat], let saved = remaining[seat] {
                        Text("画面 \(seen) · 记录 \(saved)")
                            .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(Felt.vermilion).fixedSize()
                    } else {
                        Text(remaining[seat].map(String.init) ?? "–")
                            .fontWeight(.semibold).monospacedDigit().frame(width: 23, alignment: .trailing)
                    }
                }
                .font(.system(size: 13))
                .padding(.horizontal, 7)
                .frame(height: compact ? 21 : 24)
                .background(active ? Felt.pine.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }

    private var counter: some View {
        let unseen = desk.round.unseen
        let unknown = desk.round.unknownCount
        return VStack(spacing: 6) {
            HStack {
                Text("记牌器").font(.system(size: 14, weight: .bold))
                Spacer()
                Text(
                    unseen.isEmpty
                        ? "等待手牌"
                        : (unknown > 0 ? "有 \(unknown) 张未知 · 显示上限" : "手外未出 \(unseen.values.reduce(0, +)) 张")
                )
                .font(.system(size: 12)).monospacedDigit().foregroundStyle(Felt.slate)
                .help(unknown > 0 ? "扣除已知点数后的上限。各列相加包含暂时未知的点数。" : "扣除本人手牌和三家已出牌，包含其他玩家未打出的公开底牌")
            }
            HStack(spacing: 0) {
                ForEach(Pack.ranks, id: \.self) { rank in
                    // 没有可靠牌局时用横线，防止把尚未识别的牌误当成已经出完。
                    let count = unseen.isEmpty ? nil : (unseen[rank] ?? 0)
                    let label = rank.hasSuffix("王") ? String(rank.prefix(1)) : rank
                    VStack(spacing: 4) {
                        Text(label).font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(rank == "大王" ? Felt.vermilion : Felt.ink)
                        Text(count.map(String.init) ?? "–")
                            .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(count == 0 ? Felt.slate.opacity(0.46) : Felt.pine)
                        Capsule().fill(Felt.pine.opacity(0.11)).frame(height: 3)
                            .overlay(alignment: .leading) {
                                GeometryReader { g in
                                    let total = rank.hasSuffix("王") ? 1 : 4
                                    Capsule().fill(rank == "大王" ? Felt.vermilion : Felt.pine)
                                        .frame(
                                            width: g.size.width * CGFloat(max(0, count ?? 0)) / CGFloat(total))
                                }
                            }.padding(.horizontal, 1.5)
                    }
                    .frame(maxWidth: .infinity)
                    .help(rank + "  " + (count.map { unknown > 0 ? "最多剩 \($0) 张" : "手外未出 \($0) 张" } ?? "未识别"))
                }
            }
            .padding(.vertical, 5).padding(.horizontal, 3)
            .background(Felt.paper, in: RoundedRectangle(cornerRadius: 7))
        }
    }

    private var log: some View {
        let moves = desk.round.history
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("本局记录").font(.system(size: 14, weight: .bold))
                Text("\(moves.count)").font(.system(size: 12)).monospacedDigit().foregroundStyle(Felt.slate)
                Spacer()
                Button(action: desk.undo) { Label("撤销一手", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(.plain).disabled(moves.isEmpty).foregroundStyle(Felt.pine)
                    .font(.system(size: 12))
            }
            if moves.isEmpty {
                Text("等待本局第一手")
                    .font(.system(size: 12)).foregroundStyle(Felt.slate)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                // 最新动作置顶，不强制滚回顶部，便于出牌时回看旧记录。
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(moves.indices.reversed(), id: \.self) { i in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(i + 1)").monospacedDigit()
                                    .frame(width: 24, alignment: .trailing)
                                    .foregroundStyle(Felt.slate)
                                Text(moves[i]).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .foregroundStyle(i == moves.count - 1 ? Felt.pine : Felt.ink)
                            }
                        }
                    }
                    .padding(.trailing, 8)
                }
                .font(.system(size: 12))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 9) {
            Button(action: desk.editRound) { Label("校正", systemImage: "slider.horizontal.3") }
            Spacer()
            Button {
                confirmReset = true
            } label: {
                Label("重置本局", systemImage: "arrow.counterclockwise")
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Felt.pine)
        .padding(.top, 7)
        .overlay(alignment: .top) { Divider() }
    }
}
