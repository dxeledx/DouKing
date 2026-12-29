import SwiftUI

struct PlayPanel: View {
    @ObservedObject var desk: Desk
    @State private var confirmReset = false

    private let seats: [Seat] = [.left, .me, .right]

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 525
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
        .frame(width: 310)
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
        VStack(alignment: .leading, spacing: compact ? 5 : 7) {
            HStack(spacing: 6) {
                Image(systemName: "crown.fill").foregroundStyle(Felt.gold)
                Text("HyperDou-Max").fontWeight(.semibold)
                Spacer(minLength: 4)
                Text(desk.round.stage).lineLimit(1).foregroundStyle(Felt.gold)
                    .help(desk.round.stage)
            }
            .font(.system(size: 13, weight: .medium))
            Text(desk.decisionTitle)
                .font(.system(size: compact ? 18 : 20, weight: .semibold))
                .foregroundStyle(.white.opacity(desk.advice.isEmpty ? 0.78 : 1))
                .lineLimit(2).minimumScaleFactor(0.78)
                .textSelection(.enabled).help(desk.decisionTitle)
            Text(desk.detail)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.86))
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .help(desk.detail)
            Divider().overlay(.white.opacity(0.18))
            HStack(spacing: 6) {
                // 开关反映实际授权状态，等待前台或拒绝权限时由控制层更新。
                Toggle(
                    desk.automatic ? "自动操作已开" : "自动操作",
                    isOn: Binding(get: { desk.automatic }, set: { desk.setAutomatic($0) })
                )
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(.mint)
                .font(.system(size: 13, weight: .medium))
                .disabled(!desk.automatic && (!desk.live || desk.paused))
                .help(desk.live ? "开启后请切回已连接的游戏窗口" : "连接游戏窗口后可用")
                Spacer(minLength: 0)
                Text("急停  Ctrl + Option + .")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(desk.automatic ? Felt.gold : .white.opacity(0.78))
            }
        }
        .padding(.horizontal, 15).padding(.vertical, compact ? 10 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Felt.pine)
        .foregroundStyle(.white)
    }

    private func players(_ compact: Bool) -> some View {
        let unmatched = desk.unmatchedCounts
        let next = unmatched.isEmpty ? desk.round.next : nil
        let last = desk.round.last
        let remaining = desk.round.remaining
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
                Text("座位").frame(width: 63, alignment: .leading)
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
                        Text(seat.label).fontWeight(active ? .bold : .medium)
                        if seat == desk.round.landlord {
                            Text("地主").font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Felt.ink)
                                .padding(.vertical, 1).padding(.horizontal, 3)
                                .background(Felt.gold.opacity(0.79), in: RoundedRectangle(cornerRadius: 3))
                        }
                    }.frame(width: 63, alignment: .leading)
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
        return VStack(spacing: 6) {
            HStack {
                Text("记牌器").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(unseen.isEmpty ? "等待手牌" : "手外未出 \(unseen.values.reduce(0, +)) 张")
                    .font(.system(size: 12)).monospacedDigit().foregroundStyle(Felt.slate)
                    .help("扣除本人手牌和三家已出牌，包含其他玩家未打出的公开底牌")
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
                    }
                    .frame(maxWidth: .infinity)
                    .help(rank + "  " + (count.map { "手外未出 \($0) 张" } ?? "未识别"))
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
                Text("本局记录").font(.system(size: 13, weight: .semibold))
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
