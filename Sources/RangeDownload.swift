import Foundation

// RangeDownload.swift（v12.17.75，從雲端下載備份用）：一段一段下載。只用 Foundation，可以在 Mac 上單獨編譯測試。
// 備份有好幾 GB：斷線、切到別的 App 之後從斷掉的那一段接著抓，不用整個重來。

struct DownloadProblem: Error, Sendable { let message: String }

enum RangeDownload {
    struct Reply: Sendable {
        let status: Int
        let data: Data
    }

    /// size：總共多大。fetch：抓一段。ready：每一段開始前等（App 在背景時先停著）
    static func run(size: Int64, to url: URL, step: Int64 = 8 << 20, pause: Double = 1,
                    ready: @Sendable () async throws -> Void = {},
                    progress: @Sendable (Double) -> Void = { _ in },
                    fetch: @Sendable (ClosedRange<Int64>) async throws -> Reply) async throws {
        guard size > 0 else { throw DownloadProblem(message: "雲端上的這一份是空的") }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: url)
        guard fm.createFile(atPath: url.path, contents: nil), let out = try? FileHandle(forWritingTo: url) else {
            throw DownloadProblem(message: "寫不進去，iPad 的空間可能不夠")
        }
        defer { try? out.close() }
        var at: Int64 = 0
        var tries = 0
        while at < size {
            try Task.checkCancellation()
            try await ready()
            let range = at ... min(at + step, size) - 1
            var why = "網路斷了"
            do {
                let r = try await fetch(range)
                if r.status == 206 || r.status == 200, Int64(r.data.count) == range.upperBound - at + 1 {
                    do { try out.write(contentsOf: r.data) } catch { throw DownloadProblem(message: "寫到一半失敗，iPad 的空間可能不夠") }
                    at = range.upperBound + 1
                    tries = 0
                    progress(Double(at) / Double(size))
                    continue
                }
                if r.status == 404 { throw DownloadProblem(message: "雲端上找不到這一份了") }
                why = "Google 回 HTTP \(r.status)"
            } catch let e as DownloadProblem {
                throw e
            } catch let e as URLError where e.code != .cancelled {
                why = e.localizedDescription
            }
            tries += 1
            guard tries < 7 else { throw DownloadProblem(message: "下載到一半斷掉了（\(why)）") }
            try await Task.sleep(for: .seconds(min(pause * pow(2, Double(tries - 1)), 15)))
        }
    }
}
