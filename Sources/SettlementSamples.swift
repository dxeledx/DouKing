import Foundation

// 预览只读采样目录。按局、帧号重建路径，日志中的图片名不能指向其他位置。
// 图片在用户选中后才解码，不把整张结算页或昵称另存到续盘方案。
struct SettlementSample: Identifiable {
    let id: URL
    let label: String
    let board: CGRect?

    private struct Event: Decodable {
        struct Details: Decodable {
            let settlement: Bool?
            let regions: [String: [CGFloat]]?
        }
        let event: String
        let frame_id: Int?
        let time_ms: Int64?
        let reasons: [String]?
        let image: String?
        let scene: Details?
    }

    static func recent(at root: URL) -> [SettlementSample] {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        func folders(_ dir: URL) -> [URL] {
            let urls = (try? manager.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys),
                                                         options: [.skipsHiddenFiles])) ?? []
            return urls.filter { url in
                guard let values = try? url.resourceValues(forKeys: keys) else { return false }
                return values.isDirectory == true && values.isSymbolicLink != true
            }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        }
        func regular(_ url: URL) -> Bool {
            guard let attrs = try? url.resourceValues(forKeys: keys) else { return false }
            return attrs.isRegularFile == true && attrs.isSymbolicLink != true &&
                (1...16_000_000).contains(attrs.fileSize ?? 0)
        }
        let date = DateFormatter()
        date.dateFormat = "MM-dd HH:mm:ss"
        let decoder = JSONDecoder()
        var samples = [SettlementSample]()
        var scanned = 0
        for day in folders(root).prefix(14) {
            for game in folders(day) {
                scanned += 1
                if scanned > 48 { return samples }
                let log = game.appendingPathComponent("events.jsonl")
                let frames = game.appendingPathComponent("frames")
                guard regular(log), let folder = try? frames.resourceValues(forKeys: keys),
                    folder.isDirectory == true, folder.isSymbolicLink != true,
                    let bytes = try? Data(contentsOf: log, options: .mappedIfSafe) else { continue }
                // 结算帧在日志尾部，首行或末行不完整（仍在写入）时单独略过。
                for row in bytes.suffix(196_608).split(separator: 10).reversed() {
                    guard let frame = try? decoder.decode(Event.self, from: row),
                        frame.event == "frame", let n = frame.frame_id, (1...999_999).contains(n),
                        let ms = frame.time_ms, ms > 0,
                        let scene = frame.scene, scene.settlement == true || frame.reasons?.contains("rematch") == true
                            || frame.reasons?.contains("settlement_dialog") == true
                    else { continue }
                    let name = String(format: "%06d.jpg", n)
                    let url = frames.appendingPathComponent(name)
                    guard frame.image == "frames/" + name, regular(url) else { continue }
                    let reasons = frame.reasons ?? []
                    let kind = reasons.contains("rematch") ? "续盘" : reasons.contains("settlement_dialog") ? "弹窗" :
                        reasons.contains("next_button") ? "入口" : reasons.contains("settlement_score") ? "得分" : "结算"
                    let title = date.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
                    var board: CGRect?
                    if let v = scene.regions?["board"], v.count == 4, v[2] > 0, v[3] > 0 {
                        let box = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
                        if TableSpace.unit.contains(box) { board = box }
                    }
                    samples.append(Self(id: url, label: "\(title) · \(kind) · 第 \(n) 帧", board: board))
                    if samples.count == 64 { return samples }
                }
            }
        }
        return samples
    }
}
