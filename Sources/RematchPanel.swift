import SwiftUI
import UniformTypeIdentifiers

struct RematchPanel: View {
    @ObservedObject var desk: Desk
    @Environment(\.dismiss) private var dismiss
    @State private var plan: RematchPlan
    @State private var shot: CGImage?
    @State private var scene: Scene?
    @State private var hits = [RematchHit]()
    @State private var chooseClick: Int?
    @State private var info = "停在结算页，点击按钮文字中心或拖框。"
    @State private var tab: Int
    @State private var input = ""
    @State private var busy = false
    @State private var samples = [SettlementSample]()
    @State private var selectedSample: Int?
    @State private var looking = true
    @State private var remove = false
    @GestureState private var drawing: CGRect?

    init(desk: Desk) {
        self.desk = desk
        _plan = State(initialValue: desk.plan)
        _tab = State(initialValue: !desk.plan.happy.isEmpty ? 2 : desk.plan.targets.isEmpty ? 0 : 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("自动续盘", systemImage: "arrow.triangle.2.circlepath").font(.title2.bold())
                Spacer()
                Menu("切换方案") {
                    ForEach(desk.savedPlans) { item in
                        Button { set(item) } label: {
                            if item.id == plan.id { Label(item.name, systemImage: "checkmark") }
                            else { Text(item.name) }
                        }
                    }
                    Divider()
                    Button("新建空白方案") { set(RematchPlan(name: newName)) }
                    if !desk.savedPlans.contains(where: { $0.name == "欢乐斗地主" }) {
                        Button("添加欢乐斗地主") { set(.tencent()) }
                    }
                    if !desk.savedPlans.contains(where: { $0.name == "默认方案" }) {
                        Button("添加默认方案") { set(.standard()) }
                    }
                }.fixedSize()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存并选用") { desk.saveRematch(plan); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(!plan.valid || duplicate || busy || !input.isEmpty)
            }
            HStack(spacing: 13) {
                TextField("方案名称", text: $plan.name).textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 210)
                Button("另存为新方案") {
                    plan.id = UUID()
                    plan.name = newName
                }
                if desk.savedPlans.contains(where: { $0.id == plan.id }) {
                    Button("删除", role: .destructive) { remove = true }
                }
                Spacer()
                Text("最多续盘").foregroundStyle(Felt.slate)
                TextField("", value: $plan.limit, format: .number).frame(width: 43).multilineTextAlignment(.center)
                    .accessibilityLabel("最多续盘次数")
                Stepper("", value: $plan.limit, in: 0...50).labelsHidden()
                Text(plan.limit == 0 ? "持续" : "局").foregroundStyle(Felt.pine)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 9) {
                    preview
                        .frame(width: 483, height: 292)
                        .background(Felt.ink, in: RoundedRectangle(cornerRadius: 11))
                        .clipShape(RoundedRectangle(cornerRadius: 11))
                    HStack {
                        Button("重新截图") { snapshot() }.disabled(desk.image == nil || busy)
                        Button("导入图片") { choose() }.disabled(busy)
                        sampleMenu
                        Spacer()
                        if busy { ProgressView().controlSize(.small) }
                        Button("试识别（不点击）") { previewMatches() }.disabled(shot == nil || scene == nil || busy)
                    }
                    Text(duplicate ? "方案名称重复，请改名再保存。" : plan.steps == 0 ? "请选择欢乐步骤，或添加文字、截图目标。" : info).font(.caption).foregroundStyle(chooseClick == nil ? Felt.slate : Felt.pine)
                        .lineLimit(2).frame(maxWidth: .infinity, minHeight: 30, alignment: .topLeading)
                }.frame(width: 483)
                VStack(alignment: .leading, spacing: 10) {
                    Picker("目标类型", selection: $tab) {
                        Text("文字 \(plan.titles.count)").tag(0)
                        Text("截图 \(plan.targets.count)").tag(1)
                        Text("欢乐 \(plan.happy.count)").tag(2)
                    }.labelsHidden().pickerStyle(.segmented)
                    if tab == 0 { wordList } else if tab == 1 { pictureList } else { happyList }
                    if !plan.targets.isEmpty && tab != 2 {
                        Picker("点击顺序", selection: $plan.ordered) {
                            Text("匹配任一").tag(false)
                            Text("按顺序").tag(true)
                        }.pickerStyle(.segmented).labelsHidden()
                        .help("按顺序会先按编号核对截图，再匹配其中一个文字目标。")
                    }
                    Divider()
                    Picker("续盘点击", selection: $plan.delivery) {
                        Text("跟随出牌").tag(InputRoute?.none)
                        ForEach(InputRoute.allCases) { route in Text(route.label).tag(Optional(route)) }
                    }.font(.system(size: 12))
                    HStack {
                        Text("点击间隔")
                        Spacer()
                        Text("\(plan.delayMS) 毫秒").monospacedDigit()
                        Stepper("", value: $plan.delayMS, in: 350...3000, step: 50).labelsHidden()
                    }.font(.system(size: 12))
                    Text("填 0 持续续盘，最多可选 50 局。两帧核对后，每个目标在同一局只点一次。")
                        .font(.caption).foregroundStyle(Felt.slate).fixedSize(horizontal: false, vertical: true)
                }.padding(12).frame(width: 235, height: 365)
                .background(Felt.pine.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
            }
            Text("仅在允许自动操作的场次使用。下一局可能扣除游戏豆，请勿录制购买、广告或报名按钮。保存后需在连线页手动开启。")
                .font(.caption).foregroundStyle(Felt.slate).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).frame(width: 774, height: 538).background(Felt.paper).foregroundStyle(Felt.ink)
        .onAppear {
            snapshot()
            let root = desk.sampleRoot
            DispatchQueue.global(qos: .utility).async {
                let recent = SettlementSample.recent(at: root)
                DispatchQueue.main.async {
                    samples = recent
                    looking = false
                }
            }
        }
        .onChange(of: tab) { _, value in
            if value != 1 { chooseClick = nil }
            if value != 0 { input = "" }
        }
        .alert("删除这个续盘方案？", isPresented: $remove) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { desk.removeRematch(plan.id); set(desk.plan) }
        }
    }

    private var sampleMenu: some View {
        HStack(spacing: 4) {
            Menu(looking ? "读取中…" : "本机结算") {
                ForEach(samples.indices, id: \.self) { n in
                    Button {
                        openSample(n)
                    } label: {
                        if selectedSample == n { Label(samples[n].label, systemImage: "checkmark") }
                        else { Text(samples[n].label) }
                    }
                }
            }.fixedSize().disabled(samples.isEmpty || busy)
            .help(samples.isEmpty ? "自动采样保存结算截图后可在这里选择" : "选择本机结算截图试识别，最近的在前")
            if let i = selectedSample {
                Button { openSample(i + 1) } label: { Image(systemName: "chevron.left") }
                    .disabled(i + 1 >= samples.count || busy).help("更早一张").accessibilityLabel("更早一张")
                Button { openSample(i - 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(i == 0 || busy).help("更新一张").accessibilityLabel("更新一张")
            }
        }.controlSize(.small)
    }

    private func openSample(_ n: Int) {
        guard !busy, samples.indices.contains(n) else { return }
        let file = samples[n]
        guard let frame = Photo.decode(file.id) else { info = "这张采样已不可用，请选另一张。"; return }
        selectedSample = n
        read(frame, board: file.board)
    }

    private var duplicate: Bool {
        desk.savedPlans.contains { $0.name == plan.name && $0.id != plan.id }
    }
    private var newName: String {
        var n = 1
        while desk.savedPlans.contains(where: { $0.name == "方案 \(n)" }) { n += 1 }
        return "方案 \(n)"
    }

    private func addTitle() {
        let name = TableProfile.compact(input)
        guard RematchReader.allowedTitle(name) else {
            info = "请填写 2 到 16 个字的结算按钮名称，不可添加购买、领取或牌桌操作。"
            return
        }
        guard !plan.titles.contains(name) else { info = "此方案已有这个名称"; return }
        plan.titles.append(name)
        input = ""
        hits = []
        info = "已添加「\(name)」，保存方案后生效。"
    }

    private var happyList: some View {
        VStack(alignment: .leading, spacing: 5) {
            if plan.happy.contains(.again) && plan.happy.contains(.swap) {
                Picker("优先入口", selection: Binding(
                    get: { plan.priority ?? .swap },
                    set: { plan.prefer($0); previewMatches() }
                )) {
                    Text("换桌").tag(HappyAction.swap)
                    Text("继续游戏").tag(HappyAction.again)
                }.font(.caption)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(HappyAction.allCases) { item in
                        Toggle(item.name, isOn: Binding(
                            get: { plan.happy.contains(item) },
                            set: { enabled in
                                plan.include(item, enabled: enabled)
                                if shot != nil { previewMatches() } else { info = item.note }
                            }
                        )).toggleStyle(.checkbox).tint(Felt.pine)
                        .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.86)
                        .help(item.note).frame(maxWidth: .infinity, alignment: .leading)
                        if item == .again { Divider() }
                    }
                }.padding(.vertical, 2)
            }
            Text("勾选即加入方案，取消即移除。").font(.caption).foregroundStyle(Felt.slate)
        }
    }

    private var wordList: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                TextField("输入按钮完整文字", text: $input).textFieldStyle(.roundedBorder)
                    .onSubmit { addTitle() }
                Button("添加", action: addTitle).disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if plan.titles.isEmpty {
                Text("没有文字目标。输入名称添加，或用截图录制。")
                    .fixedSize(horizontal: false, vertical: true).font(.caption).foregroundStyle(Felt.slate)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(plan.titles, id: \.self) { title in
                            HStack {
                                Text(title).font(.system(size: 12, weight: .medium))
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 3)
                                Button {
                                    plan.titles.removeAll { $0 == title }
                                    hits = []
                                    info = "已移除「\(title)」，保存方案后生效。"
                                } label: {
                                    Image(systemName: "minus.circle").foregroundStyle(Felt.vermilion)
                                }.buttonStyle(.plain).accessibilityLabel("移除文字 " + title)
                            }.padding(.horizontal, 8).frame(height: 24)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
            Text("文字完整匹配其中一个即可。").font(.caption).foregroundStyle(Felt.slate)
        }
    }

    private var pictureList: some View {
        VStack(alignment: .leading, spacing: 5) {
            if plan.targets.isEmpty {
                Text("在左侧点按钮中心或拖框添加截图目标。只保存选区小图和相对位置。")
                    .font(.caption).foregroundStyle(Felt.slate).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(Array(plan.targets.enumerated()), id: \.element.id) { i, t in
                            HStack(spacing: 5) {
                                Text("\(i + 1)").monospacedDigit().foregroundStyle(Felt.pine)
                                if let thumb = t.preview {
                                    Image(decorative: thumb, scale: 1).resizable().frame(width: 52, height: 22)
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                }
                                Button(chooseClick == i ? "取消选点" : "另设点击位置") {
                                    chooseClick = chooseClick == i ? nil : i
                                    info = chooseClick == nil ? "已取消选点" : "点击左侧截图，为目标 \(i + 1) 指定实际点击位置。"
                                }.buttonStyle(.link).font(.caption)
                                Spacer(minLength: 0)
                                Button {
                                    plan.targets.removeAll { $0.id == t.id }
                                    chooseClick = nil
                                    hits = []
                                } label: {
                                    Image(systemName: "xmark.circle")
                                }.buttonStyle(.plain).accessibilityLabel("移除目标 \(i + 1)")
                            }.padding(5).background(.white, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
        }
    }

    private func set(_ new: RematchPlan) {
        plan = new
        input = ""
        tab = !plan.happy.isEmpty ? 2 : plan.targets.isEmpty ? 0 : 1
        hits = []
        chooseClick = nil
        info = plan.happy.isEmpty ? "已选择「\(plan.name)」，可在当前画面试识别。" :
            "欢乐场按已勾选的步骤处理。两个入口只选一个，弹窗看不清时暂停。"
        if shot != nil { previewMatches() }
    }

    private func snapshot() {
        guard let current = desk.rematchSnapshot else {
            info = "可从「本机结算」选取采样图，或导入结算截图。试识别不会点击。"
            return
        }
        selectedSample = nil
        shot = current.0
        scene = current.1
        hits = []
        info = "点击按钮中心或拖框添加目标，仅在本机保存小图和点位。"
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP, .bmp]
        guard panel.runModal() == .OK, let url = panel.url, let frame = Photo.decode(url) else { return }
        selectedSample = nil
        read(frame)
    }

    private func read(_ frame: CGImage, board: CGRect? = nil) {
        busy = true
        shot = frame
        chooseClick = nil
        scene = nil
        hits = []
        info = "正在读取结算截图…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Scene.read(frame, regions: board.map { ["board": $0] } ?? [:])
            DispatchQueue.main.async {
                scene = result
                busy = false
                previewMatches()
            }
        }
    }

    private func previewMatches() {
        guard let shot, let scene else { return }
        let preview = RematchReader.scan(plan: plan, frame: shot, scene: scene, verifiedEnd: true)
        hits = preview.hits
        let prefix = selectedSample.map { samples[$0].label + "  ·  " } ?? ""
        if let block = preview.message { info = prefix + block; return }
        info = prefix + (hits.isEmpty ? "未匹配目标，请检查方案、遮挡或选框。"
            : "仅预览 · " + hits.map { "\($0.index + 1) \($0.name)" }.joined(separator: "    "))
    }

    @ViewBuilder private var preview: some View {
        if let shot {
            GeometryReader { geometry in
                let w = CGFloat(shot.width), h = CGFloat(shot.height)
                let k = min(geometry.size.width / w, geometry.size.height / h)
                let size = CGSize(width: w * k, height: h * k)
                ZStack(alignment: .topLeading) {
                    Image(decorative: shot, scale: 1).resizable().frame(width: size.width, height: size.height)
                    ForEach(Array(plan.targets.enumerated()), id: \.element.id) { i, target in
                        mark(target.rect, point: target.point, index: i, size: size, matched: false)
                    }
                    ForEach(hits, id: \.index) { hit in
                        mark(hit.rect, point: hit.point, index: hit.index, size: size, matched: true)
                    }
                    if let drawing {
                        Rectangle().stroke(Felt.gold, lineWidth: 2)
                            .frame(width: drawing.width, height: drawing.height)
                            .position(x: drawing.midX, y: drawing.midY)
                    }
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($drawing) { value, state, _ in
                        state = CGRect(origin: value.startLocation, size: value.translation).standardized
                    }.onEnded { value in record(value, size: size) })
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }
        } else {
            if tab == 2 {
                happyOverview
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle.angled").font(.title2)
                    Text("连接窗口后截图，或导入结算画面").font(.system(size: 13))
                    latestSample
                }.foregroundStyle(.white.opacity(0.78))
            }
        }
    }

    @ViewBuilder private var latestSample: some View {
        if !samples.isEmpty {
            Button { openSample(0) } label: {
                Label("试识别最近的结算图", systemImage: "photo.badge.checkmark")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Felt.ink)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Felt.gold, in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).disabled(busy)
        }
    }

    // 只呈现当前方案实际勾选的内容，优先入口、可选弹窗和次数与执行器共用同一份配置。
    private var happyOverview: some View {
        let entries = plan.happy.filter(\.entry).map(\.name)
        let dialogs = plan.happy.filter { !$0.entry }.map(\.name)
        return VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("欢乐斗地主", systemImage: "suit.spade.fill")
                    .foregroundStyle(Felt.gold).font(.system(size: 16, weight: .bold))
                Spacer()
                Text(plan.limit == 0 ? "持续续盘" : "最多续 \(plan.limit) 局")
                    .font(.system(size: 12, weight: .medium))
            }
            Divider().overlay(Color.white.opacity(0.20))
            Text(entries.first.map { "优先" + $0 } ?? "未勾选欢乐场入口")
                .font(.system(size: 25, weight: .bold))
            Text(entries.count == 2 ? "首选入口未出现时，尝试「" + entries[1] + "」。" :
                 entries.isEmpty ? "在右侧选择「换桌」或「继续游戏」。" : "只使用这一个欢乐场入口。")
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.78))
            Text(dialogs.isEmpty ? "弹窗由你处理" : "自动处理  " + dialogs.joined(separator: "、"))
                .font(.system(size: 12)).lineSpacing(3).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                latestSample
                Spacer()
                Label("仅预览，不发送点击", systemImage: "eye").font(.caption)
                    .foregroundStyle(.white.opacity(0.76))
            }
        }.padding(25).foregroundStyle(.white)
    }

    private func mark(_ rect: CGRect, point: CGPoint, index: Int, size: CGSize, matched: Bool) -> some View {
        let color: Color = matched ? .mint : Felt.gold
        return ZStack {
            RoundedRectangle(cornerRadius: 3).stroke(color, lineWidth: 2)
                .frame(width: rect.width * size.width, height: rect.height * size.height)
                .position(x: rect.midX * size.width, y: rect.midY * size.height)
            Text("\(index+1)").font(.system(size: 10, weight: .bold)).foregroundStyle(Felt.ink)
                .frame(width: 16, height: 16).background(color, in: Circle())
                .position(x: point.x * size.width, y: point.y * size.height)
        }.frame(width: size.width, height: size.height).allowsHitTesting(false)
    }

    private func record(_ value: DragGesture.Value, size: CGSize) {
        guard let shot, let scene, !busy else { return }
        let click = CGPoint(x: value.location.x / size.width, y: value.location.y / size.height)
        guard RematchTarget.allowed(click) else { info = "请在游戏画面内部选点"; return }
        if let i = chooseClick, plan.targets.indices.contains(i) {
            let area = CGRect(origin: click, size: .zero).insetBy(dx: -0.025, dy: -0.022)
            guard !RematchReader.unsafe(scene.buttons.words, near: area) else {
                info = "无法将这个位置设为续盘目标"; return
            }
            plan.targets[i].point = click
            chooseClick = nil
            previewMatches()
            return
        }
        guard plan.targets.count < 6 else { info = "一个方案最多支持六个目标"; return }
        let area: CGRect
        if abs(value.translation.width) < 5 && abs(value.translation.height) < 5 {
            let w = min(0.24, 0.21 * size.height / size.width)
            area = CGRect(x: click.x - w/2, y: click.y - 0.038, width: w, height: 0.076)
        } else {
            area = CGRect(origin: value.startLocation, size: value.translation).standardized
                .applying(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height))
        }
        guard let target = RematchTarget.record(image: shot, rect: area, words: scene.buttons.words) else {
            info = "图案过小、缺少笔画或包含其他入口，请重新选取。"
            return
        }
        guard !plan.targets.contains(where: { $0.sample == target.sample }) else { info = "这个目标已经录制"; return }
        tab = 1
        plan.targets.append(target)
        previewMatches()
    }
}

extension RematchTarget {
    var preview: CGImage? {
        guard valid, let provider = CGDataProvider(data: sample as CFData) else { return nil }
        return CGImage(width: Self.width, height: Self.height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: Self.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
