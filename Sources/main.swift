import AppKit
import SwiftUI

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let desk = Desk()
    var window: NSWindow!

    func applicationDidFinishLaunching(_ notification: Notification) {
        MaxEngine.shared.warmup()
        let menu = NSMenu()
        let appItem = menu.addItem(withTitle: "DouKing", action: nil, keyEquivalent: "")
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "关于 DouKing", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: "")
        appMenu.addItem(withTitle: "自动操作权限…", action: #selector(permissions), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 DouKing", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(
            withTitle: "退出 DouKing", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let fileItem = menu.addItem(withTitle: "文件", action: nil, keyEquivalent: "")
        let files = NSMenu(title: "文件")
        files.addItem(withTitle: "连接窗口…", action: #selector(choose), keyEquivalent: "l").target = self
        files.addItem(withTitle: "导入截图…", action: #selector(load), keyEquivalent: "o").target = self
        files.addItem(withTitle: "保存截图…", action: #selector(save), keyEquivalent: "s").target = self
        files.addItem(.separator())
        files.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = files
        let edit = NSMenu(title: "编辑")
        for (label, selector, key) in [
            ("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("拷贝", "copy:", "c"), ("粘贴", "paste:", "v"),
            ("全选", "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: label, action: Selector(selector), keyEquivalent: key)
        }
        menu.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = menu

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "DouKing"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = NSColor(srgbRed: 0.973, green: 0.967, blue: 0.943, alpha: 1)
        let view = NSHostingView(rootView: DeskView(desk: desk))
        view.sizingOptions = []
        window.contentView = view
        window.contentMinSize = NSSize(width: 970, height: 605)
        if let screen = NSScreen.main {
            window.setContentSize(
                NSSize(
                    width: min(1180, screen.visibleFrame.width - 26),
                    height: min(700, screen.visibleFrame.height - 58)))
        }
        window.center()
        desk.window = window
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if CommandLine.arguments.contains("--permissions") { desk.showingPermission = true }
        if CommandLine.arguments.count == 2, let path = CommandLine.arguments.last, !path.hasPrefix("-") {
            desk.open(URL(fileURLWithPath: path))
        }
    }

    @objc func choose() { desk.choose() }
    @objc func permissions() { if !desk.editingRound { desk.showingPermission = true } }
    @objc func load() { desk.load() }
    @objc func save() { desk.save() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        desk.stop()
        SampleStore.flush()
        MaxEngine.shared.shutdown()
        MaxEngine.standby.shutdown()
    }
}

// 与棋眸的诊断命令保持一致。此分支不创建窗口、加载模型、弹授权框或发送事件。
if CommandLine.arguments.count == 2 && CommandLine.arguments.last == "--check-control" {
    AccessCheck.printDiagnostic()
    exit(0)
}

if CommandLine.arguments.dropFirst().first == "--replay" {
    do {
        let usage = RoundError("用法：DouKing --replay <局目录> [--saved-layout] [--model max_wp|max_adp|net|douzero_wp|douzero_adp]")
        guard CommandLine.arguments.count >= 3 else { throw usage }
        var params = CommandLine.arguments.dropFirst(3)
        var saved = false
        var model: PlayModel?
        while let option = params.popFirst() {
            if option == "--saved-layout", !saved { saved = true }
            else if option == "--model", model == nil, let value = params.popFirst(),
                let known = PlayModel(rawValue: value) { model = known }
            else { throw usage }
        }
        // 未指定模型的旧命令保留 0.9.x 的 ADP 行为，不读取用户界面偏好。
        try Replay.run(URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true),
                       savedLayout: saved, model: model ?? .maxADP)
        exit(0)
    } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(1)
    }
}

// 本地重放公开历史时复用同一条本机推理通路，不创建窗口或鼠标事件。
if CommandLine.arguments.dropFirst().first == "--decide" {
    while let line = readLine() {
        do {
            let query = try JSONDecoder().decode(MoveRequest.self, from: Data(line.utf8))
            var reply = MaxEngine.shared.run(query)
            reply.id = query.id
            print(String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))
        } catch {
            print(#"{"ok":false,"text":"请求字段不完整或格式错误"}"#)
        }
        fflush(stdout)
    }
    exit(0)
}

// 离线读图与 GUI 共用相同的识别路径，不会打开系统共享窗口。
if CommandLine.arguments.dropFirst().first == "--read" {
    var failed = false
    for path in CommandLine.arguments.dropFirst(2) {
        autoreleasepool {
            let url = URL(fileURLWithPath: path)
            guard let img = Photo.decode(url) else {
                FileHandle.standardError.write(Data("无法读取 \(path)\n".utf8))
                failed = true
                return
            }
            let board = TableSpace.find(img, manual: nil).image(img) ?? img
            let hits = RankReader.read(board, region: nil)
            print(url.lastPathComponent, hits.count, hits.map(\.rank).joined(separator: " "))
        }
    }
    exit(failed ? 1 : 0)
}
if CommandLine.arguments.count == 2 && CommandLine.arguments.last == "--internal-click-receiver" {
    DeliveryReceiver.run()
}
let application = NSApplication.shared
application.setActivationPolicy(.regular)
let delegate = App()
application.delegate = delegate
application.run()
