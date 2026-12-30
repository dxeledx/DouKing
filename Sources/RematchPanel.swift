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
    @State private var busy = false
    @State private var remove = false
    @GestureState private var drawing: CGRect?

    init(desk: Desk) {
        self.desk = desk
        _plan = State(initialValue: desk.plan)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("自动续盘", systemImage: "arrow.triangle.2.circlepath").font(.title2.bold())
                Spacer()
                Menu("我的方案") {
                    Button("使用内置识别") { set(RematchPlan()) }
                    ForEach(desk.savedPlans) { item in Button(item.name) { set(item) } }
                }.fixedSize()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存方案") { desk.saveRematch(plan); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(!plan.valid || busy)
            }
            HStack(spacing: 13) {
                TextField("方案名称", text: $plan.name).textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 210)
                Button("另存为新方案") {
                    plan.id = UUID()
                    plan.name = "方案 \(desk.savedPlans.count + 1)"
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
                        Spacer()
                        if busy { ProgressView().controlSize(.small) }
                        Button("试识别（不点击）") { previewMatches() }.disabled(shot == nil || scene == nil || busy)
                    }
                    Text(info).font(.caption).foregroundStyle(chooseClick == nil ? Felt.slate : Felt.pine)
                        .lineLimit(2).frame(maxWidth: .infinity, minHeight: 30, alignment: .topLeading)
                }.frame(width: 483)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(plan.targets.isEmpty ? "内置识别" : "目标 \(plan.targets.count) / 6").font(.headline)
                        Spacer()
                        if !plan.targets.isEmpty { Button("清空") {
                            plan.targets = []; chooseClick = nil; hits = []; info = "已切回内置识别"
                        }.buttonStyle(.link) }
                    }
                    if plan.targets.isEmpty {
                        Text("默认识别结算页的「继续游戏」「再来一局」等按钮。文字识别不稳定时，可在左侧录制专用图案。")
                            .font(.system(size: 12)).foregroundStyle(Felt.slate).lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Picker("点击顺序", selection: $plan.ordered) {
                            Text("匹配任一").tag(false)
                            Text("按顺序").tag(true)
                        }.pickerStyle(.segmented).labelsHidden()
                        ScrollView {
                            VStack(spacing: 5) {
                                ForEach(Array(plan.targets.enumerated()), id: \.element.id) { i, t in
                                    HStack(spacing: 6) {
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
                                        Button { plan.targets.remove(at: i); chooseClick = nil; hits = [] } label: {
                                            Image(systemName: "xmark.circle")
                                        }.buttonStyle(.plain).accessibilityLabel("移除目标 \(i + 1)")
                                    }.padding(5).background(.white, in: RoundedRectangle(cornerRadius: 6))
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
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
        .onAppear { snapshot() }
        .alert("删除这个续盘方案？", isPresented: $remove) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { desk.removeRematch(plan.id); set(desk.plan) }
        }
    }

    private func set(_ new: RematchPlan) {
        plan = new
        hits = []
        chooseClick = nil
        info = "已选择「\(plan.name)」，可在当前画面试识别。"
    }

    private func snapshot() {
        guard let current = desk.rematchSnapshot else {
            info = "可以先导入结算截图。整张图片只用于本次预览。"
            return
        }
        shot = current.0
        scene = current.1
        hits = []
        info = "点击按钮中心或拖框添加目标，仅在本机保存小图和点位。"
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP, .bmp]
        guard panel.runModal() == .OK, let url = panel.url, let frame = Photo.decode(url) else { return }
        busy = true
        shot = frame
        scene = nil
        hits = []
        info = "正在读取结算截图…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Scene.read(frame)
            DispatchQueue.main.async {
                scene = result
                busy = false
                previewMatches()
            }
        }
    }

    private func previewMatches() {
        guard let shot, let scene else { return }
        hits = RematchReader.hits(plan: plan, frame: shot, scene: scene)
        info = hits.isEmpty ? "这张图未匹配目标。请用结算页试识别，检查选框与遮挡。"
            : "仅预览 · " + hits.map { "\($0.index + 1) \($0.name)" }.joined(separator: "    ")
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
            VStack(spacing: 9) {
                Image(systemName: "photo.on.rectangle.angled").font(.title2)
                Text("连接窗口后截图，或导入结算画面").font(.system(size: 13))
            }.foregroundStyle(.white.opacity(0.78))
        }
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
        if plan.targets.isEmpty && plan.name == "自动识别" {
            plan.id = UUID()
            plan.name = "自定义方案 \(desk.savedPlans.count + 1)"
        }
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
