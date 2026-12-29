import SwiftUI

enum Felt {
    static let paper = Color(red: 0.973, green: 0.967, blue: 0.943)
    static let pine = Color(red: 0.046, green: 0.267, blue: 0.230)
    static let ink = Color(red: 0.090, green: 0.150, blue: 0.148)
    static let slate = Color(red: 0.336, green: 0.398, blue: 0.382)
    static let vermilion = Color(red: 0.766, green: 0.202, blue: 0.153)
    static let gold = Color(red: 0.952, green: 0.787, blue: 0.473)
}

struct DeskView: View {
    private struct HandSnapshot: Identifiable {
        let id = UUID()
        let ranks: [String]
    }
    @ObservedObject var desk: Desk
    @State private var showBoxes = true
    @State private var editing: Int?
    @State private var confirmForget = false
    @State private var replacementStarted = false
    @State private var openingHand: HandSnapshot?

    var body: some View {
        VStack(spacing: 14) {
            header
            HStack(spacing: 16) {
                VStack(spacing: 12) {
                    Group {
                        if let image = desk.image {
                            Preview(desk: desk, image: image, showBoxes: showBoxes)
                        } else {
                            welcome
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
                        if !desk.readout.isEmpty {
                            Text(desk.readout).font(.system(size: 13, weight: .medium))
                                .lineLimit(1).truncationMode(.middle).foregroundStyle(Felt.pine)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .help(desk.readout)
                        }
                    }
                    hand
                }
                PlayPanel(desk: desk)
            }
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
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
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
        HStack(spacing: 10) {
            Image(systemName: "crown.fill")
                .font(.system(size: 18))
                .foregroundStyle(Felt.gold)
                .frame(width: 34, height: 34)
                .background(Felt.pine, in: RoundedRectangle(cornerRadius: 9))
            Text("DouKing").font(.system(size: 23, weight: .bold, design: .serif))
                .foregroundStyle(Felt.pine).fixedSize()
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
                Text("识别预热中").font(.caption).foregroundStyle(Felt.slate).fixedSize()
            }
            Spacer(minLength: 4)
            Button {
                desk.showingPermission = true
            } label: {
                Label("权限", systemImage: "lock.shield")
            }
            .buttonStyle(DeskButton()).fixedSize()
            .help("检查当前应用的自动操作权限")
            SampleControls(desk: desk).fixedSize()
            if desk.image != nil || desk.live {
                Button(action: desk.load) { Label("导入截图", systemImage: "photo") }
                    .buttonStyle(DeskButton()).fixedSize()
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
        .frame(height: 36)
    }

    private var welcome: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.064, green: 0.325, blue: 0.273),
                    Color(red: 0.023, green: 0.180, blue: 0.169),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            GeometryReader { geo in
                let d = geo.size.width * 0.74
                ForEach(0..<3, id: \.self) { index in
                    Circle().stroke(Felt.gold.opacity(0.095), lineWidth: 1)
                        .frame(width: d + CGFloat(index * 25), height: d + CGFloat(index * 25))
                        .position(x: geo.size.width * 0.50, y: geo.size.height * 0.52)
                }
            }.accessibilityHidden(true)
            VStack(spacing: 10) {
                ZStack {
                    face("A", "suit.spade.fill", Felt.ink).rotationEffect(.degrees(-19)).offset(x: -53, y: 7)
                    face("K", "suit.diamond.fill", Felt.vermilion).rotationEffect(.degrees(19)).offset(
                        x: 53, y: 7)
                    face("2", "suit.heart.fill", Felt.vermilion)
                }
                .frame(height: 130)
                .accessibilityHidden(true)
                Text("连接 JJ 斗地主").font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                Text("从叫分前开始，选择游戏窗口或手机投屏")
                    .font(.system(size: 14)).foregroundStyle(.white.opacity(0.80))
                HStack(spacing: 14) {
                    if desk.live {
                        ProgressView().controlSize(.small).colorScheme(.dark)
                        Text("等待窗口画面").foregroundStyle(.white)
                    } else {
                        Button(action: desk.choose) { Label("选择窗口", systemImage: "macwindow") }
                            .buttonStyle(DeskButton(onFelt: true, primary: true))
                        Button(action: desk.load) { Label("导入截图", systemImage: "photo") }
                            .buttonStyle(DeskButton(onFelt: true))
                    }
                }
                .padding(.top, 11)
            }
        }
    }

    private func face(_ rank: String, _ suit: String, _ color: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: [.white, Felt.paper], startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: 5).stroke(Felt.pine.opacity(0.16), lineWidth: 0.7).padding(4)
            Text(rank).font(.system(size: 21, weight: .bold, design: .serif)).offset(x: -19, y: -32)
            Image(systemName: suit).font(.system(size: 32)).offset(y: 3)
            Text(rank).font(.system(size: 17, weight: .bold, design: .serif)).rotationEffect(.degrees(180))
                .offset(x: 19, y: 33)
        }
        .foregroundStyle(color)
        .frame(width: 72, height: 106)
        .shadow(color: .black.opacity(0.22), radius: 6, y: 4)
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
                Text("手牌").tag("hand")
                Text("左家出牌").tag("left")
                Text("右家出牌").tag("right")
                Text("本家出牌").tag("me")
                Text("三张底牌").tag("bottom")
            }.fixedSize()
                .help("选择目标，在预览内拖出框选区域")
            if desk.region != nil {
                Button {
                    desk.setRegion(nil)
                } label: {
                    Label("复位", systemImage: "arrow.counterclockwise")
                }
            }
            Text("拖选调整区域")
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
                Text(desk.note)
                    .font(.system(size: 13))
                    .lineLimit(1).foregroundStyle(Felt.slate)
                    .help(desk.note)
                if [17, 20].contains(desk.cards.count) {
                    Button {
                        if desk.live && !desk.paused { desk.togglePause() }
                        openingHand = HandSnapshot(ranks: desk.cards.map(\.rank))
                    } label: {
                        Label("起手分析", systemImage: "suit.spade.fill")
                            .foregroundStyle(Felt.pine).font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .disabled(desk.cards.contains { $0.rank == "?" })
                    .popover(item: $openingHand) { snapshot in
                        OpeningView(ranks: snapshot.ranks)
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
                    HStack(spacing: 4) {
                        ForEach(Array(desk.cards.enumerated()), id: \.offset) { index, card in
                            Button {
                                // 校正期间固定画面，防止出牌后相同索引指向另一张牌。
                                if desk.live && !desk.paused { desk.togglePause() }
                                editing = index
                            } label: {
                                tile(card, width: max(1, width))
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
            .background(.white, in: RoundedRectangle(cornerRadius: 6))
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
