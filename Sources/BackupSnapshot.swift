import Foundation

// BackupSnapshot.swift：備份前先照一份不會再變的（v12.17.84）
// （筆記 App 的一部分；只用 Foundation，可以在 Mac 上單獨編譯測試）
//
// 使用者看到「壓縮失敗：無法打開檔案「修改紀錄.json」」：系統的壓縮要好幾分鐘，這段時間 App 照樣在存檔
// （存檔是寫一份新的、換掉舊的），壓到一半檔案被換掉或刪掉，系統就整個放棄。
// 現在先把整個資料夾抄到暫存區再壓那一份。同一顆磁碟上的抄是 APFS 的「複製」，不佔空間、很快。

enum BackupSnapshot {
    static let prefix = "備份中-"

    struct Problem: Error { let file: String; let why: String }

    /// 抄一份到 temp 裡面，回傳抄好的資料夾（名稱跟原本一樣，zip 裡的樣子才不會變）；用完要刪掉它的上一層。
    /// 不在同一顆磁碟上（會真的多佔一份空間）回傳 nil
    static func take(_ source: URL, temp: URL) throws -> URL? {
        let fm = FileManager.default
        clean(temp)
        guard sameVolume(source, temp) else { return nil }
        let box = temp.appendingPathComponent(prefix + UUID().uuidString)
        let copy = box.appendingPathComponent(source.lastPathComponent)
        do {
            try fm.createDirectory(at: copy, withIntermediateDirectories: true)
            guard let list = fm.enumerator(atPath: source.path) else { throw Problem(file: source.lastPathComponent, why: "讀不到資料夾") }
            while let path = list.nextObject() as? String {
                let to = copy.appendingPathComponent(path)
                if list.fileAttributes?[.type] as? FileAttributeType == .typeDirectory {
                    try fm.createDirectory(at: to, withIntermediateDirectories: true)
                } else {
                    try copyFile(source.appendingPathComponent(path), to: to)
                }
            }
            return copy
        } catch {
            try? fm.removeItem(at: box)
            throw error
        }
    }

    /// 抄一個檔。剛好被換掉就再試；試了還是不在＝這段時間真的被刪掉了，不用抄。其他原因抄不了要講出來，不可以默默少一個
    private static func copyFile(_ from: URL, to: URL) throws {
        let fm = FileManager.default
        var last: Error?
        for turn in 0..<4 {
            if turn > 0 { Thread.sleep(forTimeInterval: 0.05 * Double(turn)) }
            do {
                try? fm.removeItem(at: to)
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: from, to: to)
                return
            } catch { last = error }
        }
        if (try? fm.attributesOfItem(atPath: from.path)) == nil, !fm.fileExists(atPath: from.path),
           (last as? CocoaError)?.code == .fileReadNoSuchFile || (last as? CocoaError)?.code == .fileNoSuchFile { return }
        throw Problem(file: from.lastPathComponent, why: last?.localizedDescription ?? "不知道的原因")
    }

    /// 上次做到一半被關掉留下來的
    static func clean(_ temp: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: temp.path)) ?? [] where name.hasPrefix(prefix) {
            try? fm.removeItem(at: temp.appendingPathComponent(name))
        }
    }

    private static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let fm = FileManager.default
        guard let x = (try? fm.attributesOfItem(atPath: a.path))?[.systemNumber] as? Int,
              let y = (try? fm.attributesOfItem(atPath: b.path))?[.systemNumber] as? Int else { return false }
        return x == y
    }
}
