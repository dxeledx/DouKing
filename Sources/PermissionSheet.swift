import AppKit
import ApplicationServices
import Security
import SwiftUI

// 系统的授权属于当前签名的应用进程。这里不读 TCC 数据库，也不从父进程或设置项的名字推断。
struct AccessCheck: Equatable {
    let post: Bool
    let accessibility: Bool

    static func read() -> Self {
        Self(post: WindowInput.hasAccess, accessibility: AXIsProcessTrusted())
    }

    var summary: String {
        if post { return "已允许发送点击" }
        if accessibility { return "辅助功能已允许，点击权限尚未生效" }
        return "尚未允许发送点击"
    }

    // 只允许当前还缺的步骤触发一次提示；辅助功能开关变化后可独立请求点击权限。
    enum Request: Hashable { case accessibility, post }
    var needed: Request? { post ? nil : (accessibility ? .post : .accessibility) }

    var guidance: String {
        if post { return "当前版本可以发送点击。关闭此窗口后，可开启自动操作。" }
        if accessibility {
            return "本进程已获辅助功能授权。可点「请求点击权限」，若仍未生效请点「重新打开本版」。无需重启游戏或更改录屏权限。"
        }
        return
            "点「请求授权」，在「隐私与安全性 → \(Self.panelName)」中允许当前 DouKing。已勾选时先重新打开本版。若仍未生效，点「定位当前应用」，移除旧的同名条目后再添加当前副本。"
    }

    // 终端可能被 macOS 视为发起授权的进程，因此命令行结果只供诊断，不用来替图形界面放行。
    static func printDiagnostic() {
        let check = read()
        let fields: [String: Any] = [
            "accessibility": check.accessibility, "post": check.post, "path": Bundle.main.bundlePath,
            "identifier": Bundle.main.bundleIdentifier ?? "",
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            "context": "command-line",
        ]
        if let data = try? JSONSerialization.data(
            withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
        {
            print(String(decoding: data, as: UTF8.self))
        }
    }

    static var panelName: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return os.majorVersion >= 27 ? "设备控制和数据访问" : "辅助功能"
    }

    // 只展示当前运行副本的团队和版本，不展示证书中的个人资料。
    static var signature: String {
        var code: SecCode?
        var signed: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecCodeCopyStaticCode(code, [], &signed) == errSecSuccess, let signed,
            SecCodeCopySigningInformation(signed, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                == errSecSuccess,
            let values = info as? [String: Any]
        else { return "无法读取签名" }
        guard let team = values[kSecCodeInfoTeamIdentifier as String] as? String else {
            return "临时签名，更新后可能需要重新授权"
        }
        return "开发团队 " + team
    }
}

struct PermissionSheet: View {
    @ObservedObject var desk: Desk
    let onRelaunched: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var check = AccessCheck.read()
    @State private var message = ""
    @State private var launching = false
    @State private var confirmRestart = false
    @State private var confirmRepair = false
    @State private var testing = false
    @State private var requested = Set<AccessCheck.Request>()
    private let signature = AccessCheck.signature
    private let edition = Bundle.main.bundleIdentifier == "io.github.dxeledx.douking" ? "公开版" : "本机版"
    private let app = Bundle.main.bundleURL
    private let refresh = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()

    private func update(_ manual: Bool = false) {
        let latest = AccessCheck.read()
        desk.updateAccess()
        if latest.post { desk.permissionReady() }
        if latest != check {
            message = latest.post ? latest.guidance : "已检测到权限变化。"
        } else if manual {
            message = latest.post ? latest.guidance : "已重新检测，当前运行的应用仍未获得点击权限。"
        }
        check = latest
    }

    private func request() {
        let before = AccessCheck.read()
        guard let needed = before.needed, requested.insert(needed).inserted else {
            update(true)
            return
        }
        WindowInput.requestAccess()
        update()
        if AccessCheck.read().needed == needed {
            message = needed == .accessibility ? "若未弹出提示，可以直接打开系统设置。" : "若系统没有提示，请重新打开本版后检测。"
        }
    }

    private func openSettings() {
        // 优先使用棋眸相同的系统控制权限入口，新系统显示为「设备控制和数据访问」。
        let base = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
        for link in [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            base + "?Privacy_Accessibility",
        ] {
            if let pane = URL(string: link), NSWorkspace.shared.open(pane) { return }
        }
        if let pane = URL(string: base) { NSWorkspace.shared.open(pane) }
    }

    // 只在用户确认后重置本包标识的一项授权。绝不执行全局重置，不能代替用户开启系统开关。
    private func repair() {
        guard !WindowInput.hasAccess, let id = Bundle.main.bundleIdentifier,
            ["local.douking.reader", "io.github.dxeledx.douking"].contains(id)
        else {
            update(true)
            return
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        task.arguments = ["reset", "Accessibility", id]
        task.terminationHandler = { proc in
            DispatchQueue.main.async {
                testing = false
                requested.removeAll()
                if proc.terminationStatus == 0 {
                    message = "旧记录已清理。请点「请求授权」并在系统里确认。"
                } else {
                    message = "清理未成功，请在系统设置里移除旧的 DouKing 条目并重新添加当前副本。"
                }
            }
        }
        testing = true
        do { try task.run() } catch {
            testing = false
            message = "无法打开系统权限工具。"
        }
    }

    private func restart() {
        guard !launching else { return }
        launching = true
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = ["--permissions"]
        NSWorkspace.shared.openApplication(at: app, configuration: config) { newApp, error in
            DispatchQueue.main.async {
                if let newApp, newApp.processIdentifier != getpid(),
                    newApp.bundleURL?.standardizedFileURL == app.standardizedFileURL
                {
                    onRelaunched()
                } else {
                    launching = false
                    message = error?.localizedDescription ?? "重新打开失败，当前窗口已保留。"
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("自动操作权限", systemImage: "lock.shield").font(.title3.bold())
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction).disabled(launching || testing)
            }
            HStack(spacing: 9) {
                Image(systemName: check.post ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(check.post ? Felt.pine : Felt.vermilion)
                Text(check.summary).font(.headline)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("点击投递  \(check.post ? "已允许":"未生效")    ·    辅助功能查询  \(check.accessibility ? "已允许":"未允许")")
                Text("选窗和记牌不需要点击权限。自动操作以系统的点击投递检查为准。")
            }.font(.system(size: 13)).foregroundStyle(Felt.slate)
            Divider()
            Text(
                "DouKing \(edition) \(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "")   ·   \(signature)"
            )
            .font(.system(size: 13, weight: .medium))
            Text(app.path).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if !check.post {
                Text(check.guidance)
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("点击方式").fontWeight(.semibold)
                    Picker("点击方式", selection: Binding(get: { desk.route }, set: desk.chooseRoute)) {
                        ForEach(InputRoute.allCases) { r in Text(r.label).tag(r) }
                    }.labelsHidden().pickerStyle(.segmented)
                }
                Text(desk.route.explanation).font(.callout).foregroundStyle(Felt.slate)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !message.isEmpty {
                Text(message).font(.callout).foregroundStyle(Felt.pine).fixedSize(
                    horizontal: false, vertical: true)
            }
            HStack {
                if let needed = check.needed {
                    Button(needed == .accessibility ? "请求授权" : "请求点击权限", action: request)
                        .disabled(requested.contains(needed) || testing)
                    Button("打开系统设置", action: openSettings)
                } else {
                    Button(testing ? "检测中…" : "测试点击") {
                        testing = true
                        message = "正在向独立测试窗口发送一次点击，不会操作游戏。"
                        WindowInput.verifyDelivery { result in
                            testing = false
                            message = result
                        }
                    }.buttonStyle(.borderedProminent).tint(Felt.pine).disabled(testing)
                }
                Button("定位当前应用") { NSWorkspace.shared.activateFileViewerSelecting([app]) }
                Button("重新检测") { update(true) }
                if !check.post {
                    Button("重新打开本版") { confirmRestart = true }.disabled(launching)
                }
            }.controlSize(.regular)
            if !check.post {
                Button("系统已勾选仍无效？清理本应用的旧授权…") { confirmRepair = true }
                    .buttonStyle(.link).disabled(testing || launching)
                    .alert("仅清理 DouKing 的辅助功能记录？", isPresented: $confirmRepair) {
                        Button("取消", role: .cancel) {}
                        Button("清理旧记录", role: .destructive, action: repair)
                    } message: {
                        Text("清理后需要你在系统中重新授权一次。不会改动录屏权限、棋眸或其他应用。")
                    }
            }
        }
        .padding(22).frame(width: 572).background(Felt.paper)
        .interactiveDismissDisabled(launching || testing)
        .onReceive(refresh) { _ in update() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            update()
        }
        .onAppear { if desk.automatic { desk.setAutomatic(false) } }
        .alert("重新打开当前版本？", isPresented: $confirmRestart) {
            Button("取消", role: .cancel) {}
            Button("重新打开", action: restart)
        } message: {
            Text("会结束当前连线并保存已采集的记录。系统的授权设置会保留，重启后需要重新选窗。")
        }
    }
}
