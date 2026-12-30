import Foundation

// 模型仅收到点数和动作序列。串行 JSON 通道复用本地模型权重，重放请求不共享某局的隐状态。
final class MaxEngine {
    static let shared = MaxEngine()
    // 备用通道使用独立的进程、队列和管道，不能排在尚未返回的主模型搜索后面。
    static let standby = MaxEngine()
    private let queue = DispatchQueue(label: "local.douking.max", qos: .userInitiated)
    private var worker: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var serial = 0
    private var root: URL?

    private func close() {
        try? input?.close()
        try? output?.close()
        if let worker, worker.isRunning { worker.terminate() }
        worker = nil
        input = nil
        output = nil
    }

    func shutdown() { queue.async { self.close() } }

    func warmup(_ model: PlayModel = .selected) {
        DispatchQueue.global(qos: .utility).async {
            // 选择 DouZero 出牌时，首个请求通常仍是 HyperDou 叫牌。主进程提前装入
            // 两者，独立备用进程只加载轻量出牌模型，不与主搜索重复占用内存。
            let opening = self === Self.shared && (model == .zeroWP || model == .zeroADP)
            for choice in opening ? [.maxADP, model] : [model] {
                _ = self.run(
                    MoveRequest(mode: "warmup", seat: 0, hand: [], bottom: [], bids: [], doubles: [],
                                plays: [], model: choice))
            }
        }
    }

    private func start(_ folder: URL) throws {
        if worker?.isRunning == true, folder == root { return }
        close()
        // 正式 App 仅使用签名包内的解释器和模型。命令行开发版本可直接从源码目录启动。
        let bundled = Bundle.main.bundleURL.pathExtension == "app"
        let base = bundled ? Bundle.main.bundleURL.appendingPathComponent("Contents/Resources") : folder
        let engine = base.appendingPathComponent("Engine")
        let runtime = base.appendingPathComponent("Runtime")
        let script = engine.appendingPathComponent("decision.py")
        let python =
            (bundled
            ? [runtime.appendingPathComponent("bin/python3.12")]
            : [
                folder.appendingPathComponent(".venv/bin/python"),
                folder.deletingLastPathComponent().appendingPathComponent("AutoDou/.venv/bin/python"),
            ]).first { FileManager.default.isExecutableFile(atPath: $0.path) }
        guard let python, FileManager.default.fileExists(atPath: script.path) else {
            throw RoundError("请保留 Engine 目录及 Python 3.12 环境")
        }
        let process = Process()
        let reader = Pipe()
        let writer = Pipe()
        process.executableURL = python
        process.currentDirectoryURL = engine
        process.arguments =
            bundled
            ? ["-I", "-B", "-S", "-u", "-X", "utf8", runtime.appendingPathComponent("launch.py").path]
            : ["-B", "-s", "-u", script.path]
        process.environment = [
            "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "PYTHONUTF8": "1",
            "OMP_NUM_THREADS": "1", "VECLIB_MAXIMUM_THREADS": "1", "RAYON_NUM_THREADS": "4",
            "TORCH_FORCE_WEIGHTS_ONLY_LOAD": "1",
        ]
        process.standardInput = reader
        process.standardOutput = writer
        process.standardError = FileHandle.nullDevice
        try process.run()
        root = folder
        input = reader.fileHandleForWriting
        output = writer.fileHandleForReading
        worker = process
    }

    func run(
        _ request: MoveRequest, root: URL = Bundle.main.bundleURL.deletingLastPathComponent(),
        secondsLeft: Int? = nil
    ) -> MoveReply {
        queue.sync {
            do {
                let prepared = self.worker?.isRunning == true && self.root == root
                try self.start(root)
                guard let worker, let input, let output else { throw RoundError("模型服务未启动") }
                serial += 1
                var item = request
                item.id = serial
                // 计时器只属于本次请求，不能在下一回合终止仍在服务的进程。
                let timeout = DispatchSource.makeTimerSource(queue: .global())
                // 首次加载模型需要更长时间。已预热的单手若迟迟不返回，应让后续轮次
                // 有机会重启进程并计算，避免过期搜索占住整条决策队列。
                // 长时限的首出搜索可能超过九秒。只把多出的时间给搜索，仍给选牌和回读留足余量。
                let searchLimit = min(16, max(9, (secondsLeft ?? 0) - 7))
                timeout.schedule(
                    deadline: .now() + .seconds(prepared && request.mode != "warmup" ? searchLimit : 35))
                timeout.setEventHandler { if worker.isRunning { worker.terminate() } }
                timeout.resume()
                defer { timeout.cancel() }
                try input.write(contentsOf: JSONEncoder().encode(item) + Data([10]))
                var line = Data()
                while line.last != 10 {
                    guard let part = try output.read(upToCount: 1), !part.isEmpty, line.count < 65536 else {
                        throw RoundError("模型超时或进程退出，未发出动作")
                    }
                    line.append(part)
                }
                let result = try JSONDecoder().decode(MoveReply.self, from: line)
                guard result.id == serial else { throw RoundError("模型返回的回合编号不匹配") }
                return result
            } catch {
                close()
                return MoveReply(ok: false, text: (error as? RoundError)?.message ?? "模型调用失败")
            }
        }
    }
}
