import Compression
import Foundation

// ZipReader.swift（v12.17.75，從備份還原用）：讀 zip。只用 Foundation 和 Compression，可以在 Mac 上單獨編譯測試。
// iPad 沒有給 App 用的解壓縮功能，所以自己讀：先看最後面的目錄，再一個檔一個檔解開，邊解邊核對 CRC（壞掉的不會當成好的）。

struct ZipProblem: Error, Sendable {
    let message: String
}

struct ZipEntry: Sendable, Hashable {
    let path: String             // 用「/」分開；資料夾最後面有「/」
    let packed: Int64            // 壓縮後多大
    let size: Int64              // 解開多大
    let crc: UInt32
    fileprivate let method: Int  // 0 沒壓、8 deflate
    fileprivate let offset: Int64
    var isFolder: Bool { path.hasSuffix("/") }
}

final class ZipReader: @unchecked Sendable {
    let entries: [ZipEntry]
    private let file: FileHandle
    private let total: Int64

    init(_ url: URL) throws {
        guard let f = try? FileHandle(forReadingFrom: url) else { throw ZipProblem(message: "這個檔案打不開") }
        file = f
        total = Int64((try? f.seekToEnd()) ?? 0)
        entries = try Self.directory(f, total)
    }

    deinit { try? file.close() }

    // MARK: 目錄

    private static func read(_ f: FileHandle, _ at: Int64, _ count: Int) throws -> [UInt8] {
        guard at >= 0, count >= 0 else { throw ZipProblem(message: "備份檔壞了（位置不對）") }
        try f.seek(toOffset: UInt64(at))
        guard let d = try f.read(upToCount: count), d.count == count else { throw ZipProblem(message: "備份檔不完整，可能沒有下載完") }
        return [UInt8](d)
    }

    private static func directory(_ f: FileHandle, _ total: Int64) throws -> [ZipEntry] {
        guard total >= 22 else { throw ZipProblem(message: "這不是 zip 檔") }
        // 最後面的結尾記號（後面可能還有最多 65535 個字的註解）
        let tailSize = Int(min(total, 65_557 + 20))
        let tail = try read(f, total - Int64(tailSize), tailSize)
        guard let end = stride(from: tailSize - 22, through: 0, by: -1).first(where: { u32(tail, $0) == 0x0605_4b50 }) else {
            throw ZipProblem(message: "備份檔不完整，或不是 zip 檔")
        }
        var count = Int64(u16(tail, end + 10)), size = Int64(u32(tail, end + 12)), start = Int64(u32(tail, end + 16))
        // 超過 4 GB 或 65535 個檔：真正的數字在另一個記號裡（ZIP64）
        let endAt = total - Int64(tailSize) + Int64(end)
        var full64 = false
        if end >= 20, u32(tail, end - 20) == 0x0706_4b50 {
            let at = Int64(bitPattern: u64(tail, end - 20 + 8))
            let big = try read(f, at, 56)
            guard u32(big, 0) == 0x0606_4b50 else { throw ZipProblem(message: "備份檔壞了（目錄讀不到）") }
            count = Int64(bitPattern: u64(big, 32)); size = Int64(bitPattern: u64(big, 40)); start = Int64(bitPattern: u64(big, 48))
            full64 = true
        } else if endAt - size > start, (endAt - size) & 0xFFFF_FFFF == start {
            // 蘋果的壓縮程式超過 4 GB 也不寫 ZIP64，數字只留後半段（少了 4 GB 的倍數）：目錄就緊接在結尾記號前面，自己算回來
            start = endAt - size
        }
        guard size >= 0, size < 1 << 30, start >= 0, start + size <= total else { throw ZipProblem(message: "備份檔壞了（目錄不對）") }
        let list = try read(f, start, Int(size))
        var out: [ZipEntry] = []
        out.reserveCapacity(Int(min(count, 200_000)))
        var p = 0, seen: Int64 = 0, last: Int64 = 0
        while p + 46 <= list.count, u32(list, p) == 0x0201_4b50 {
            let method = Int(u16(list, p + 10)), crc = u32(list, p + 16)
            var packed = Int64(u32(list, p + 20)), full = Int64(u32(list, p + 24)), offset = Int64(u32(list, p + 42))
            let nameLong = Int(u16(list, p + 28)), extraLong = Int(u16(list, p + 30)), noteLong = Int(u16(list, p + 32))
            let nameAt = p + 46, extraAt = nameAt + nameLong
            guard extraAt + extraLong + noteLong <= list.count else { throw ZipProblem(message: "備份檔壞了（目錄斷掉）") }
            // 大檔案：真正的大小和位置寫在附加欄位
            var x = extraAt
            while x + 4 <= extraAt + extraLong {
                let id = u16(list, x), long = Int(u16(list, x + 2))
                if id == 1 {
                    var q = x + 4
                    let stop = min(q + long, extraAt + extraLong)
                    func next() -> Int64? {
                        guard q + 8 <= stop else { return nil }
                        defer { q += 8 }
                        return Int64(bitPattern: u64(list, q))
                    }
                    if full == 0xFFFF_FFFF, let v = next() { full = v }
                    if packed == 0xFFFF_FFFF, let v = next() { packed = v }
                    if offset == 0xFFFF_FFFF, let v = next() { offset = v }
                }
                x += 4 + long
            }
            seen += 1
            // 位置也只有後半段：檔案是照順序放的，比前一個還前面就是又多了 4 GB
            if !full64, offset != 0xFFFF_FFFF {
                while offset < last { offset += 1 << 32 }
                last = offset
            }
            let name = String(decoding: list[nameAt ..< extraAt], as: UTF8.self)   // 照原本的字；Swift 比字串時不分「組合好的」和「拆開的」
            p = extraAt + extraLong + noteLong
            guard u16(list, p - extraLong - noteLong - nameLong - 46 + 8) & 1 == 0 else { throw ZipProblem(message: "這個 zip 有密碼，讀不了") }
            // 不可以寫到別的地方去
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            guard !name.hasPrefix("/"), !parts.contains(".."), !name.contains("\0"), packed >= 0, full >= 0 else {
                throw ZipProblem(message: "這個 zip 裡有奇怪的檔名，不是 Notee 的備份")
            }
            if parts.first == "__MACOSX" || name.isEmpty { continue }
            out.append(ZipEntry(path: name, packed: packed, size: full, crc: crc, method: method, offset: offset))
        }
        // 檔案數也可能只留後半段（超過 65535 個時）
        guard full64 ? seen == count : seen & 0xFFFF == count & 0xFFFF, !(out.isEmpty && seen > 0) else { throw ZipProblem(message: "備份檔壞了（目錄不對）") }
        return out
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32(u16(b, i)) | UInt32(u16(b, i + 2)) << 16 }
    private static func u64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(u32(b, i)) | UInt64(u32(b, i + 4)) << 32 }

    // MARK: 解開

    /// 讀進記憶體（小檔案：清單、notebook.json）
    func data(_ e: ZipEntry) throws -> Data {
        guard e.size < 512 << 20 else { throw ZipProblem(message: "「\(e.path)」太大了") }
        var out = Data(capacity: Int(e.size))
        try unpack(e) { out.append(contentsOf: $0) }
        return out
    }

    /// 解到一個檔案。解到一半失敗會把那個檔刪掉
    func extract(_ e: ZipEntry, to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.createFile(atPath: url.path, contents: nil), let out = try? FileHandle(forWritingTo: url) else {
            throw ZipProblem(message: "寫不進去，iPad 的空間可能不夠")
        }
        do {
            try unpack(e) { bytes in
                do { try out.write(contentsOf: Data(bytes)) } catch { throw ZipProblem(message: "寫到一半失敗，iPad 的空間可能不夠") }
            }
            try out.close()
        } catch {
            try? out.close()
            try? fm.removeItem(at: url)
            throw error
        }
    }

    /// 只核對內容對不對，不寫出來
    func check(_ e: ZipEntry) throws { try unpack(e) { _ in } }

    private func unpack(_ e: ZipEntry, _ got: (UnsafeRawBufferPointer) throws -> Void) throws {
        if e.isFolder { return }
        let what = e.path.contains("/筆跡/") ? "一頁手寫" : e.path.hasSuffix(".pdf") ? "一個 PDF" : e.path.contains("/圖片/") ? "一張圖" : "一個檔案"
        let bad = ZipProblem(message: "這一份備份壞了，裡面有\(what)讀不出來。換一天的備份試試")
        let head = try Self.read(file, e.offset, 30)
        guard Self.u32(head, 0) == 0x0403_4b50 else { throw bad }
        var at = e.offset + 30 + Int64(Self.u16(head, 26)) + Int64(Self.u16(head, 28))
        var left = e.packed
        guard at + left <= total else { throw bad }
        var crc = CRC32()
        var made: Int64 = 0
        try file.seek(toOffset: UInt64(at))
        let step = 1 << 18

        if e.method == 0 {
            while left > 0 {
                try autoreleasepool {
                    guard let d = try file.read(upToCount: Int(min(Int64(step), left))), !d.isEmpty else { throw bad }
                    left -= Int64(d.count)
                    made += Int64(d.count)
                    try d.withUnsafeBytes { crc.add($0); try got($0) }
                }
            }
        } else if e.method == 8 {
            let out = UnsafeMutablePointer<UInt8>.allocate(capacity: step)
            defer { out.deallocate() }
            let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
            defer { stream.deallocate() }
            guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw bad }
            defer { compression_stream_destroy(stream) }
            var ended = false
            while !ended {
                try autoreleasepool {
                    let d = left > 0 ? (try file.read(upToCount: Int(min(Int64(step), left))) ?? Data()) : Data()
                    if left > 0, d.isEmpty { throw bad }
                    left -= Int64(d.count)
                    at += Int64(d.count)
                    try d.withUnsafeBytes { raw in
                        let none = UnsafePointer<UInt8>(out)             // 沒有東西要讀的時候也要給一個位置
                        stream.pointee.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? none
                        stream.pointee.src_size = d.count
                        let flags = left == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                        repeat {
                            stream.pointee.dst_ptr = out
                            stream.pointee.dst_size = step
                            let status = compression_stream_process(stream, flags)
                            let n = step - stream.pointee.dst_size
                            if n > 0 {
                                made += Int64(n)
                                guard made <= e.size else { throw bad }
                                let bytes = UnsafeRawBufferPointer(start: out, count: n)
                                crc.add(bytes)
                                try got(bytes)
                            }
                            if status == COMPRESSION_STATUS_END { ended = true; return }
                            guard status == COMPRESSION_STATUS_OK else { throw bad }
                            if n == 0, flags != 0 { throw bad }           // 資料用完了還沒結束
                        } while stream.pointee.src_size > 0 || stream.pointee.dst_size == 0 || flags != 0
                    }
                }
            }
        } else {
            throw ZipProblem(message: "這個 zip 用的壓縮方式不支援")
        }
        guard made == e.size, crc.value == e.crc else { throw bad }
    }
}

/// 核對碼（zip 用的 CRC-32）。一次算 8 個位元組，幾 GB 的備份才不會太久
struct CRC32 {
    private static let tables: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 256 * 8)
        for i in 0 ..< 256 {
            var c = UInt32(i)
            for _ in 0 ..< 8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
            t[i] = c
        }
        for i in 0 ..< 256 {
            for k in 1 ..< 8 {
                let before = t[(k - 1) * 256 + i]
                t[k * 256 + i] = (before >> 8) ^ t[Int(before & 0xFF)]
            }
        }
        return t
    }()
    private var c: UInt32 = 0xFFFF_FFFF
    var value: UInt32 { c ^ 0xFFFF_FFFF }

    mutating func add(_ b: UnsafeRawBufferPointer) {
        var c = self.c
        Self.tables.withUnsafeBufferPointer { t in
            var i = 0
            while i + 8 <= b.count {
                let a = c ^ b.loadUnaligned(fromByteOffset: i, as: UInt32.self).littleEndian
                let d = b.loadUnaligned(fromByteOffset: i + 4, as: UInt32.self).littleEndian
                var x: UInt32 = t[1792 + Int(a & 0xFF)]
                x ^= t[1536 + Int((a >> 8) & 0xFF)]
                x ^= t[1280 + Int((a >> 16) & 0xFF)]
                x ^= t[1024 + Int(a >> 24)]
                x ^= t[768 + Int(d & 0xFF)]
                x ^= t[512 + Int((d >> 8) & 0xFF)]
                x ^= t[256 + Int((d >> 16) & 0xFF)]
                x ^= t[Int(d >> 24)]
                c = x
                i += 8
            }
            while i < b.count {
                let k = Int((c ^ UInt32(b[i])) & 0xFF)
                c = (c >> 8) ^ t[k]
                i += 1
            }
        }
        self.c = c
    }
}
