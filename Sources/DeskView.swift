import SwiftUI

enum Felt {
    static let paper = Color(red: 0.953, green: 0.968, blue: 0.958)
    static let pine = Color(red: 0.028, green: 0.294, blue: 0.252)
    static let ink = Color(red: 0.064, green: 0.153, blue: 0.148)
    static let slate = Color(red: 0.336, green: 0.398, blue: 0.382)
    static let vermilion = Color(red: 0.766, green: 0.202, blue: 0.153)
    static let gold = Color(red: 0.952, green: 0.787, blue: 0.473)
}

struct DeskView: View {
    private struct HandSnapshot: Identifiable {
        let id = UUID()
        let ranks: [String]
        let bottom: [String]
        let owner: Seat?
        let preferred: TableChoice?
        let bids: [Int]
    }
    @ObservedObject var desk: Desk
    @AppStorage("showDetectionBoxes") private var showBoxes = false
    @State private var editing: Int?
    @State private var confirmForget = false
    @State private var showProfile = false
    @State private var replacementStarted = false
    @State private var openingHand: HandSnapshot?

    var body: some View {
        VStack(spacing: 14) {
            header
            if desk.image == nil && !desk.live {
                WelcomeDesk(desk: desk)
            } else {
                HStack(spacing: 15) {
                    VStack(spacing: 12) {
                        Group {
                            if let image = desk.image {
                                Preview(desk: desk, image: image, showBoxes: showBoxes)
                            } else {
                                ProgressView("正在接收窗口画面…").frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(.white)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .onChange(of: desk.image == nil) { _, empty in
                            if empty {
                                editing = nil
                                openingHand = nil
                            }
                        }
                        if desk.image != nil {
                            controls
                            if desk.live {
                                HStack(spacing: 6) {
                                    Circle().fill(desk.paused ? Color.orange : Felt.pine.opacity(0.7)).frame(
                                        width: 6, height: 6)
                                    Text(desk.readout.isEmpty ? "跟踪三家出牌" : desk.readout).font(
                                        .system(size: 13, weight: .medium)
                                    )
                                    .lineLimit(1).truncationMode(.middle).foregroundStyle(Felt.pine)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .help(desk.readout)
                                    if !desk.receipt.isEmpty {
                                        Text(desk.receipt).font(.caption.weight(.medium)).foregroundStyle(
                                            Felt.pine
                                        ).lineLimit(1)
                                    }
                                    scoreLine
                                }.frame(height: 16)
                            }
                        }
                        hand
                    }
                    if desk.singleWild { WildcardPanel(desk: desk) } else { PlayPanel(desk: desk) }
                }
            }
        }
        .onAppear { desk.updateAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            desk.updateAccess()
        }
        .onChange(of: desk.showingPermission) { _, visible in if !visible { desk.updateAccess() } }
        .sheet(isPresented: $desk.showingRematch) { RematchPanel(desk: desk) }
        .sheet(isPresented: $desk.showingHistory) {
            HistoryPanel(history: desk.history, session: desk.sessionID)
        }
        .sheet(isPresented: $desk.editingRound) {
            RoundEditor(
                original: desk.round, visibleHand: desk.cards.map(\.rank), visibleBottom: desk.detectedBottom,
                accept: desk.replaceRound)
        }
        .sheet(
            isPresented: $desk.showingPermission,
            onDismiss: {
                // AppKit 会阻止带有模态面板的应用退出。等面板彻底关闭后再结束旧进程。
                guard replacementStarted else { return }
                replacementStarted = false
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        ) {
            PermissionSheet(desk: desk) {
                replacementStarted = true
                desk.showingPermission = false
            }
        }
        .padding(.horizontal, 19)
        .padding(.top, 8).padding(.bottom, 17)
        .foregroundStyle(Felt.ink)
        .background(Felt.paper)
        .environment(\.colorScheme, .light)
        .alert("清除已学习的牌面？", isPresented: $confirmForget) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { desk.forget() }
        } message: {
            Text("清除后，需要重新校正这些牌面。")
        }
    }

    private var header: some View {
        GeometryReader { geo in
            headerRow(compact: geo.size.width < 1040 || (geo.size.width < 1130 && (desk.image != nil || desk.live)))
        }.frame(height: 43)
    }

    // 最小窗口下把导入与已授权状态收为图标，给玩法名称、采样状态和当前窗口留出空间。
    private func headerRow(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 10) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().interpolation(.high).frame(width: 43, height: 43)
            Text("DouKing").font(.system(size: 23, weight: .bold, design: .rounded))
                .tracking(-0.6).foregroundStyle(Felt.pine).fixedSize()
            Divider().frame(height: 18).padding(.horizontal, 4)
            Circle().fill(desk.paused ? .orange : (desk.live ? .green : Felt.slate.opacity(0.6)))
                .frame(width: 7, height: 7)
            Text(desk.status)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Felt.slate)
                .lineLimit(1).truncationMode(.middle)
                .help(desk.status)
            if desk.warming {
                ProgressView().controlSize(.small)
                if !compact { Text("识别预热中").font(.caption).foregroundStyle(Felt.slate).fixedSize() }
            }
            Spacer(minLength: 4)
            Button {
                showProfile.toggle()
            } label: {
                Label(
                    compact && desk.live && desk.profile.rules == .contest && desk.unsupportedMode == nil
                        ? "三人叫抢" : desk.tableTitle, systemImage: "rectangle.3.group"
                )
                .fixedSize()
            }.buttonStyle(DeskButton()).help("选择叫牌规则、窗口布局或框选投屏中的整张牌桌")
                .popover(isPresented: $showProfile, arrowEdge: .bottom) { TableOptions(desk: desk) }
            Button {
                desk.showingPermission = true
            } label: {
                if compact && desk.clickAllowed {
                    Label("点击已授权", systemImage: "checkmark.shield.fill").labelStyle(.iconOnly)
                } else {
                    Label(
                        desk.clickAllowed ? "点击已授权" : "点击待授权",
                        systemImage: desk.clickAllowed ? "checkmark.shield.fill" : "exclamationmark.shield.fill"
                    )
                    .foregroundStyle(desk.clickAllowed ? Felt.pine : Color(red: 0.62, green: 0.32, blue: 0.03))
                }
            }
            .buttonStyle(DeskButton()).fixedSize()
            .help("检查当前应用的自动操作权限")
            if !desk.live && desk.image == nil {
                Button(action: desk.openRematchEditor) {
                    Label("续盘设置", systemImage: "repeat")
                }.buttonStyle(DeskButton()).fixedSize()
            }
            Button { desk.showingHistory = true } label: {
                if compact && desk.image != nil { Image(systemName: "chart.bar.fill") }
                else { Label("战绩 " + desk.visibleTotals.rate, systemImage: "chart.bar.fill") }
            }.buttonStyle(DeskButton()).fixedSize().help("按模型、身份或续盘查看胜率").accessibilityLabel("对局战绩")
            SampleControls(desk: desk).fixedSize()
            if desk.image != nil || desk.live {
                Button(action: desk.load) {
                    if compact {
                        Label("导入截图", systemImage: "photo").labelStyle(.iconOnly)
                    } else {
                        Label("导入截图", systemImage: "photo")
                    }
                }.buttonStyle(DeskButton()).fixedSize().help("导入截图")
                Button(action: desk.choose) {
                    Label(desk.live ? "切换窗口" : "连接窗口", systemImage: "macwindow")
                }.buttonStyle(DeskButton(primary: true)).fixedSize()
                Button(action: desk.stop) {
                    Image(systemName: "xmark").frame(width: 12)
                }
                .buttonStyle(DeskButton())
                .help(desk.live ? "断开连接" : "关闭截图")
                .accessibilityLabel(desk.live ? "断开连接" : "关闭截图")
            }
        }
        .frame(height: 43)
    }

    private var scoreLine: some View {
        let s = desk.score
        return HStack(spacing: 9) {
            if let delta = s.change, let amount = s.changeText {
                Label(amount + " 豆", systemImage: "circle.hexagongrid.fill")
                    .foregroundStyle(delta > 0 ? Felt.pine : Felt.vermilion)
            } else if let balance = s.balance {
                Label(balance + " 豆", systemImage: "circle.hexagongrid.fill")
            }
            if let base = s.base { Text("底分 \(base)") }
            if let times = s.multiplier { Text("×\(times)") }
        }.font(.caption.weight(.semibold)).foregroundStyle(Felt.slate)
        .monospacedDigit().fixedSize().help("局中显示底栏余额与倍数，结算后显示本局已核实的欢乐豆变化。")
    }

    private var controls: some View {
        HStack(spacing: 16) {
            if desk.live {
                Button(action: desk.togglePause) {
                    Label(desk.paused ? "继续" : "定格", systemImage: desk.paused ? "play.fill" : "pause.fill")
                }
                Divider().frame(height: 14)
            }
            Toggle("识别框", isOn: $showBoxes).toggleStyle(.checkbox).tint(Felt.pine)
            Picker("框选", selection: $desk.focusBand) {
                Text("整张牌桌").tag("board")
                Text("手牌").tag("hand")
                Text("左家出牌").tag("left")
                Text("右家出牌").tag("right")
                Text("本家出牌").tag("me")
                Text("三张底牌").tag("bottom")
                Text("左家余量").tag("leftCount")
                Text("右家余量").tag("rightCount")
                Text("操作按钮行").tag("controls")
            }.fixedSize()
                .help("选择目标，在预览内拖出框选区域")
            if desk.region != nil {
                Button {
                    desk.setRegion(nil)
                } label: {
                    Label("复位", systemImage: "arrow.counterclockwise")
                }
            }
            Text("拖动框选")
                .foregroundStyle(Felt.slate)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(action: desk.save) { Label("保存截图", systemImage: "square.and.arrow.down") }
            Button {
                confirmForget = true
            } label: {
                Image(systemName: "eraser").frame(width: 18, height: 18)
            }
            .help("清除已学习的牌面")
            .accessibilityLabel("清除已学习的牌面")
        }
        .buttonStyle(.plain)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Felt.pine)
        .frame(height: 20)
    }

    private var hand: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Text(desk.regions["hand"] == nil ? "我的手牌" : "框选手牌").font(.system(size: 16, weight: .semibold))
                if !desk.cards.isEmpty {
                    Text("\(desk.cards.count) 张").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Felt.pine)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Felt.pine.opacity(0.09), in: Capsule())
                }
                Spacer(minLength: 2)
                if !desk.suggestedCards.isEmpty {
                    Label("建议出牌", systemImage: "sparkle").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Felt.pine).padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Felt.gold.opacity(0.29), in: Capsule())
                }
                Text(desk.note)
                    .font(.system(size: 13))
                    .lineLimit(1).foregroundStyle(Felt.slate)
                    .help(desk.note)
                if [17, 20].contains(desk.cards.count), !desk.singleWild, desk.unsupportedMode == nil {
                    Button {
                        if desk.live && !desk.paused { desk.togglePause() }
                        openingHand = HandSnapshot(
                            ranks: desk.cards.map(\.rank),
                            bottom: desk.round.bottom.isEmpty ? desk.detectedBottom : desk.round.bottom,
                            owner: desk.round.landlord, preferred: desk.round.offer,
                            bids: desk.round.phase == .bid && desk.round.next == .me ? desk.round.bids : [])
                    } label: {
                        Label("起手分析", systemImage: "suit.spade.fill")
                            .foregroundStyle(Felt.pine).font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .disabled(desk.cards.contains { $0.rank == "?" })
                    .popover(item: $openingHand) { snapshot in
                        OpeningView(
                            ranks: snapshot.ranks, bottom: snapshot.bottom,
                            owner: snapshot.owner, preferred: snapshot.preferred, bids: snapshot.bids, model: desk.model)
                    }
                }
            }
            GeometryReader { geometry in
                if desk.cards.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "rectangle.stack")
                        Text(desk.image == nil ? "连接窗口或导入截图后，识别的牌面会显示在这里" : "暂无可辨认的牌面")
                    }
                    .foregroundStyle(Felt.slate)
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Felt.pine.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    let width = min(44, (geometry.size.width + 4) / CGFloat(desk.cards.count) - 4)
                    let suggested = desk.suggestedCards
                    HStack(spacing: 4) {
                        ForEach(Array(desk.cards.enumerated()), id: \.offset) { index, card in
                            Button {
                                // 校正期间固定画面，防止出牌后相同索引指向另一张牌。
                                if desk.live && !desk.paused { desk.togglePause() }
                                editing = index
                            } label: {
                                tile(card, width: max(1, width))
                                    .overlay {
                                        if suggested.contains(index) {
                                            RoundedRectangle(cornerRadius: 7).strokeBorder(
                                                Felt.gold, lineWidth: 2.5)
                                        }
                                    }
                                    .offset(y: suggested.contains(index) ? -4 : 0)
                            }
                            .buttonStyle(.plain)
                            .help("点击纠正牌面，记住这种字体")
                            .popover(
                                isPresented: Binding(
                                    get: { editing == index },
                                    set: { if !$0 { editing = nil } }
                                ), arrowEdge: .top
                            ) {
                                corrections(at: index)
                            }
                        }
                    }
                }
            }
            .frame(height: 56)
        }
    }

    private func corrections(at index: Int) -> some View {
        let ranks = ["3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K", "A", "2", "小王", "大王"]
        return VStack(alignment: .leading, spacing: 10) {
            Text("选择正确牌面").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(39)), count: 5), spacing: 6) {
                ForEach(ranks, id: \.self) { rank in
                    Button {
                        editing = nil
                        desk.correct(index, rank)
                    } label: {
                        Text(rank).font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Felt.pine)
                            .frame(width: 39, height: 32)
                            .background(Felt.paper, in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain)
                }
            }
            if desk.live && desk.paused {
                Text("画面已定格，校正后可点“继续”恢复连接。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: 230)
        .padding(14)
        .background(Felt.paper)
    }

    private func tile(_ card: RankHit, width: CGFloat) -> some View {
        let wild = card.rank.hasSuffix("王")
        let color = card.rank == "?" ? Color.orange : (card.red ? Felt.vermilion : Felt.ink)
        return Text(wild ? card.rank.map(String.init).joined(separator: "\n") : card.rank)
            .font(.system(size: wild ? 15 : 22, weight: .bold, design: wild ? .default : .serif))
            .multilineTextAlignment(.center)
            .lineLimit(wild ? 2 : 1)
            .minimumScaleFactor(0.58)
            .foregroundStyle(color)
            .frame(width: width, height: 55)
            .background(wild ? Felt.gold.opacity(0.15) : .white, in: RoundedRectangle(cornerRadius: 7))
            .shadow(color: Felt.ink.opacity(0.06), radius: 1.5, y: 1)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(color.opacity(0.15), lineWidth: 0.8))
            .accessibilityLabel(card.rank)
    }
}

private struct SampleControls: View {
    @ObservedObject var desk: Desk
    @State private var showDetails = false

    private var failed: Bool { !desk.samplingError.isEmpty }

    var body: some View {
        HStack(spacing: 9) {
            Toggle("自动采样", isOn: Binding(get: { desk.sampling }, set: { desk.setSampling($0) }))
                .toggleStyle(.switch).controlSize(.small).tint(Felt.pine)
                .font(.system(size: 13, weight: .medium))
                .help("仅采集所选窗口的对局，截图可能含昵称和头像，仅保存在本机")
            Divider().frame(height: 15)
            Button {
                showDetails = true
            } label: {
                HStack(spacing: 6) {
                    if failed {
                        Image(systemName: "exclamationmark.triangle.fill")
                    } else if desk.recording {
                        Circle().fill(Felt.vermilion).frame(width: 7, height: 7)
                            .accessibilityLabel("采样中")
                    }
                    Text(failed ? "采样异常" : desk.samplingStatus)
                        .monospacedDigit().lineLimit(1).frame(maxWidth: 112)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(failed ? Felt.vermilion : Felt.pine)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(failed ? desk.samplingError : "查看采样状态、标记识别错误或打开样本目录")
            .popover(isPresented: $showDetails, arrowEdge: .bottom) {
                SampleDetails(desk: desk)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 33)
        .background(Felt.pine.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct SampleDetails: View {
    @ObservedObject var desk: Desk

    // 定格只停止自动采样。用户仍可主动保存误识别的这一帧，不采集导入的静态图片。
    private var canMark: Bool {
        desk.recording || (desk.sampling && desk.live && desk.image != nil && desk.samplingError.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Text("对局采样").font(.headline)
                Spacer(minLength: 8)
                if desk.recording { Circle().fill(Felt.vermilion).frame(width: 7, height: 7) }
                Text(desk.samplingStatus).monospacedDigit()
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Felt.pine)
            }
            if !desk.samplingError.isEmpty {
                Label(desk.samplingError, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Felt.vermilion)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("只采集所选窗口的对局画面，截图可能包含昵称和头像。样本保存在本机，不会上传。")
            Text("定格后暂停自动采样。识别出错时，可将当前画面标记为错误样本。")
            HStack(spacing: 10) {
                Button(action: desk.markSample) { Label("标记识别错误", systemImage: "flag") }
                    .buttonStyle(.borderedProminent).tint(Felt.pine).disabled(!canMark)
                    .help(canMark ? "将当前画面保存为错误样本" : "请开启采样并连接游戏窗口")
                Button(action: desk.openSamples) { Label("打开样本目录", systemImage: "folder") }
            }
            Divider()
            Text("样本达到 2 GB 或磁盘可用空间低于 1 GB 时停止采样，保留已有样本。移出部分样本或释放空间后，关闭再开启自动采样即可恢复。")
                .font(.caption).foregroundStyle(Felt.slate)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 316, alignment: .leading)
        .padding(17)
        .background(Felt.paper)
        .foregroundStyle(Felt.ink)
    }
}

private struct DeskButton: ButtonStyle {
    var onFelt = false
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        let fill = primary ? (onFelt ? Felt.gold : Felt.pine) : (onFelt ? Color.white.opacity(0.12) : .white)
        return configuration.label.font(.system(size: onFelt ? 14 : 13, weight: .semibold))
            .foregroundStyle(onFelt ? (primary ? Felt.ink : .white) : (primary ? .white : Felt.pine))
            .padding(.horizontal, onFelt ? 20 : 12)
            .frame(height: onFelt ? 38 : 33)
            .background(fill, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.70 : 1.0)
    }
}

private struct Preview: View {
    @ObservedObject var desk: Desk
    let image: CGImage
    let showBoxes: Bool
    @GestureState private var selection: CGRect?

    var body: some View {
        GeometryReader { proxy in
            // 仅让实际图像区域接收拖选，投屏两侧或上下的留白不计入归一化坐标。
            let w = CGFloat(image.width)
            let h = CGFloat(image.height)
            let scale = min(proxy.size.width / w, proxy.size.height / h)
            let size = CGSize(width: w * scale, height: h * scale)
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1).resizable()
                    .frame(width: size.width, height: size.height)
                if showBoxes {
                    if desk.boardRect != TableSpace.unit {
                        mark(desk.boardRect, size: size, color: Felt.gold, dashed: true)
                    }
                    ForEach(Array(desk.cards.enumerated()), id: \.offset) { _, hit in
                        mark(hit.box, size: size, color: hit.rank == "?" ? .orange : .mint)
                    }
                    ForEach(Array(desk.overlay.enumerated()), id: \.offset) { _, box in
                        mark(box, size: size, color: .cyan)
                    }
                    ForEach(Array(desk.controls.enumerated()), id: \.offset) { _, box in
                        mark(box, size: size, color: Felt.gold)
                    }
                }
                if let box = selection ?? desk.region {
                    mark(box, size: size, color: Felt.gold, dashed: true)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4)
                    .updating($selection) { value, state, _ in
                        state = normalized(value, in: size)
                    }
                    .onEnded { value in
                        let box = normalized(value, in: size)
                        if box.width * size.width >= 10 && box.height * size.height >= 8 {
                            desk.setRegion(box)
                        }
                    }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Felt.ink)
    }

    private func normalized(_ value: DragGesture.Value, in size: CGSize) -> CGRect {
        let from = value.startLocation
        let to = value.location
        let rect = CGRect(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y).standardized
        return rect.intersection(CGRect(origin: .zero, size: size))
            .applying(CGAffineTransform(scaleX: 1 / max(1, size.width), y: 1 / max(1, size.height)))
    }

    private func mark(_ box: CGRect, size: CGSize, color: Color, dashed: Bool = false) -> some View {
        let rect = box.applying(CGAffineTransform(scaleX: size.width, y: size.height))
        return RoundedRectangle(cornerRadius: 3)
            .fill(color.opacity(dashed ? 0.08 : 0.04))
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(color, style: StrokeStyle(lineWidth: 1.7, dash: dashed ? [6, 3] : []))
            )
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .allowsHitTesting(false)
    }
}

private struct TableOptions: View {
    @State private var name = ""
    @State private var remove: TablePreset?
    @ObservedObject var desk: Desk
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("玩法与布局", systemImage: "rectangle.3.group").font(.headline)
                Spacer()
                Text(desk.tableTitle).font(.caption.weight(.semibold)).foregroundStyle(Felt.pine)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Felt.pine.opacity(0.08), in: Capsule())
            }
            Picker(
                "窗口布局",
                selection: Binding(
                    get: { desk.profile.layout },
                    set: {
                        desk.configure(TableProfile(layout: $0, rules: desk.profile.rules))
                    })
            ) {
                ForEach(TableLayout.allCases) { item in Text(item.label).tag(item) }
            }
            Picker(
                "三人玩法",
                selection: Binding(
                    get: { desk.profile.rules },
                    set: {
                        desk.configure(TableProfile(layout: desk.profile.layout, rules: $0))
                    })
            ) {
                ForEach(RuleChoice.allCases) { item in Text(item.label).tag(item) }
            }
            Divider()
            Label("投屏和模拟器", systemImage: "rectangle.on.rectangle")
                .font(.subheadline.weight(.semibold))
            Text("对称黑边会自动裁去。若窗口内还有侧栏或其他内容，可框选整张牌桌，保留两侧头像、底牌和全部按钮。")
                .fixedSize(horizontal: false, vertical: true)
            if desk.image != nil {
                HStack {
                    Button("框选整张牌桌") {
                        desk.focusBand = "board"
                        dismiss()
                    }
                    if desk.regions["board"] != nil {
                        Button("恢复自动范围") {
                            desk.focusBand = "board"
                            desk.setRegion(nil)
                        }
                    }
                }
            }
            HStack {
                TextField("配置名称", text: $name)
                    .textFieldStyle(.roundedBorder)
                Button(desk.presets.contains(where: { $0.name == name }) ? "更新配置" : "保存配置") {
                    desk.savePreset(name)
                    name = ""
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 32)
            }
            if !desk.presets.isEmpty {
                HStack {
                    Menu("载入配置") {
                        ForEach(desk.presets) { p in
                            Button(p.name) {
                                desk.applyPreset(p)
                                dismiss()
                            }
                        }
                    }
                    Menu("移除配置") {
                        ForEach(desk.presets) { p in Button(p.name) { remove = p } }
                    }
                }
            }
            Text(
                desk.singleWild
                    ? "单癞子仅列出能组成的牌型。请在牌桌右侧选择本局癞子，结算后需重新选择。"
                    : "适用于三人单副牌。叫抢和同时加倍为模型估计，不点击明牌、超级加倍或付费入口。不洗牌场按普通牌型核验。"
            )
            .font(.caption).foregroundStyle(Felt.slate).fixedSize(horizontal: false, vertical: true)
            if desk.live {
                Text("更换玩法或框选整桌会重建本局并关闭自动操作。").font(.caption).foregroundStyle(Felt.vermilion)
            }
        }.frame(width: 326).padding(18).foregroundStyle(Felt.ink).background(Felt.paper)
            .alert(item: $remove) { preset in
                Alert(
                    title: Text("移除配置“" + preset.name + "”？"), message: Text("原图和对局记录会保留。"),
                    primaryButton: .destructive(Text("移除")) { desk.removePreset(preset) },
                    secondaryButton: .cancel(Text("取消")))
            }
    }
}
