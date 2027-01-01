import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit
import ObjectiveC
import PDFKit
import UniformTypeIdentifiers
import WebKit

// Store.swift：Store：所有檔案讀寫、路徑、資料位置、歷史版本、圖片檔
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）

/// 上鎖的字典（v12.17.69）：主執行緒和背景都會碰的小資料用。一般的字典兩邊同時碰會當掉
final class LockedMap<Key: Hashable, Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var map: [Key: Value] = [:]

    subscript(key: Key) -> Value? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return map[key]
        }
        set {
            lock.lock()
            map[key] = newValue
            lock.unlock()
        }
    }

    /// 拿走（拿到之後裡面就沒有了）
    func take(_ key: Key) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        return map.removeValue(forKey: key)
    }

    /// 只留這幾個
    func keep(_ keys: Set<Key>) {
        lock.lock()
        map = map.filter { keys.contains($0.key) }
        lock.unlock()
    }

    /// 一次登記很多個（幾百頁的課本不要一頁鎖一次）
    func set(_ keys: [Key], to value: Value) {
        lock.lock()
        for key in keys { map[key] = value }
        lock.unlock()
    }

    func removeAll() {
        lock.lock()
        map = [:]
        lock.unlock()
    }

    var all: [Key: Value] {
        lock.lock()
        defer { lock.unlock() }
        return map
    }
}

/// 跟系統要一點時間，App 進背景之後把事情做完（v12.17.69）
@MainActor
final class BackgroundHold {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

// MARK: - 2. 存檔與讀檔（全部放在 App 的文件資料夾）

/// 存檔：照 App 裡的資料夾擺
///   資料位置/
///     _App資料/library.json          首頁的資料夾、筆記本清單、排序
///     某個資料夾/某本筆記本/notebook.json
///                          /筆跡/page-….drawing
///                          /pdf-….pdf
enum Store {
    /// App 自己的資料夾
    static let appDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    /// 使用者在「檔案」App 選的資料夾（有選的話，所有資料都存在那裡）
    nonisolated(unsafe) static var customDir: URL?
    static var dir: URL { customDir ?? appDir }
    static let bookmarkKey = "dataFolderBookmark"
    static let systemFolderName = "_App資料"
    static var systemDir: URL { dir.appendingPathComponent(systemFolderName, isDirectory: true) }

    // v12.17.69：下面三樣主執行緒會改、背景（首頁封面、存檔、匯出）會讀，兩邊同時碰會當掉 → 都上鎖
    /// 目前的首頁資料（算資料夾路徑用）
    static var libraryCache: LibraryData {
        get { libraryLock.lock(); defer { libraryLock.unlock() }; return libraryStored }
        set { libraryLock.lock(); libraryStored = newValue; libraryLock.unlock() }
    }
    private static let libraryLock = NSLock()
    nonisolated(unsafe) private static var libraryStored = LibraryData()
    /// 哪一頁、哪個 PDF 屬於哪一本筆記本（讀筆記本時登記）
    static let pageOwner = LockedMap<UUID, UUID>()
    static let pdfOwner = LockedMap<String, UUID>()

    // MARK: 共用

    // MARK: 設定的備份（v12.4）
    // 筆盒、每本筆記本的習慣、白板的位置這些設定存在系統的 UserDefaults 裡，重裝 App 時可能被清掉
    //（2026-11-12 使用者把專案的檔案全部刪掉重加之後，資料位置和筆盒設定都不見了）。
    // 所以在資料位置的 _App資料/設定備份.plist 留一份；設定不見時從那裡讀回來。

    /// 要備份的設定：名稱開頭是這些的
    static let settingsPrefixes = ["penBox", "penOwn.", "penSel.", "snap", "boardView.", "textDefault",
                                   "notebookBackdrop", "sideExportOrder", "quickNotebookID",
                                   "lassoOwn.", "boardLock.", "notebookZoomPreset", "tabsCollapsed", "openTabs",   // v12.9 加的
                                   "lastSideExport.",                                                              // v12.9.2
                                   // v12.17.69：後來加的設定以前都沒備份到（語音詞庫、圖片吸附、隨手記寬度…）
                                   "voice", "imageSnap", "linkLabelRecent", "draftOpenFull", "draftWidth", "placeFlagsShown",
                                   "splitAutoLink", "videoTime.", "pageInvert", "boardRightToolsHidden", "boardLeftToolsHidden",
                                   "removedClipImages",
                                   // v12.17.85：這幾個也沒備份到（選檔案的看法、匯出的設定、日誌的看法…）
                                   "browser", "chapterStyle", "exportStyle", "htmlStripTint", "logbookMode", "movieSpeed", "restoreStyle",
                                   "tallPasteScroll", "reelTold", "readingAwake", "skipInkRecognition",
                                   "inkTieTold", "linkColor"]                                                       // v12.20.0

    /// 設定最後一次存到資料夾的時間（v12.9）：資料夾裡的比較新（例如重裝、換裝置）才讀回來
    static let settingsStampKey = "settingsSavedAt"

    static var settingsBackupURL: URL {
        dir.appendingPathComponent(systemFolderName, isDirectory: true).appendingPathComponent("設定備份.plist")
    }

    /// 把現在的設定存一份到資料位置（離開筆記本、App 進背景時呼叫）。還沒有筆盒設定時不存，免得用空的蓋掉備份
    static func backupSettings() {
        guard UserDefaults.standard.data(forKey: "penBox") != nil else { return }
        var out: [String: Any] = [:]
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() {
            if settingsPrefixes.contains(where: { key.hasPrefix($0) }) { out[key] = value }
        }
        guard !out.isEmpty else { return }
        // v12.17.69：打開面板、離開筆記本都會叫到這裡，以前每次都在主執行緒寫檔。現在沒變就不寫，要寫也丟到背景
        let url = settingsBackupURL
        let same = settingsSaved.map { $0.url == url && $0.values.isEqual(out as NSDictionary) } ?? false
        guard !same else { return }
        settingsSaved = (url, out as NSDictionary)
        let now = Date().timeIntervalSince1970
        out[settingsStampKey] = now
        let box = SettingsBox(values: out as NSDictionary)
        saveQueue.async {
            ensureDir(url.deletingLastPathComponent())
            if box.values.write(to: url, atomically: true) {
                UserDefaults.standard.set(now, forKey: settingsStampKey)
            } else {
                DispatchQueue.main.async { settingsSaved = nil }       // 沒寫進去：下次再存一次，不要當作存過了
            }
        }
    }

    private struct SettingsBox: @unchecked Sendable { let values: NSDictionary }
    /// 上次存進檔案的設定（只有主執行緒會碰）
    nonisolated(unsafe) private static var settingsSaved: (url: URL, values: NSDictionary)?

    /// v12.9：設定以資料夾裡的為準。資料夾裡的比這台的新（剛重裝、設定被清掉、在別台改過），就讀回來。回傳有沒有讀回東西
    static func restoreSettingsIfNeeded() -> Bool {
        guard let saved = NSDictionary(contentsOf: settingsBackupURL) as? [String: Any], !saved.isEmpty else { return false }
        let local = UserDefaults.standard.double(forKey: settingsStampKey)
        let remote = (saved[settingsStampKey] as? Double) ?? 0
        let cleared = UserDefaults.standard.data(forKey: "penBox") == nil
        guard cleared || remote > local + 1 else { return false }
        for (key, value) in saved { UserDefaults.standard.set(value, forKey: key) }
        return true
    }

    static func ensureDir(_ url: URL) {
        // 已經在就不用再叫系統建一次（v12.17.85）：每次存檔都會來這裡，建的那一下要跟正在寫的檔案搶同一個資料夾
        var folder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &folder), folder.boolValue { return }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func encode<T: Encodable>(_ value: T, to url: URL) {
        ensureDir(url.deletingLastPathComponent())
        do {
            try json(value).write(to: url, options: .atomic)
        } catch {
            reportWriteFailure(error)                          // v12.15.8：以前存不進去也不吭聲
        }
    }

    /// 轉成 JSON（v12.17.69）。裡面有一個數字壞掉（除以 0 變成無限大、NaN）JSONEncoder 會整份不給，
    /// 那一本之後就再也存不進去 → 壞的數字當成 0，其他的照存
    static func json<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try JSONEncoder().encode(value)
        } catch EncodingError.invalidValue {
            let mark = "NaN-9F2C41D7"
            let encoder = JSONEncoder()
            encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: mark, negativeInfinity: mark, nan: mark)
            let text = String(decoding: try encoder.encode(value), as: UTF8.self)
            return Data(text.replacingOccurrences(of: "\"\(mark)\"", with: "0").utf8)
        }
    }

    /// 資料放的那個磁碟，系統說「重要資料」還能寫多少（v12.15.9）
    static func freeSpace() -> Int64? {
        let values = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// 存檔失敗（v12.15.8，使用者的 iPad 空間滿了，筆跡一直存不進去、重新載入就不見）：
    /// 通知畫面跳警告。同一段時間只通知一次
    static let writeFailed = Notification.Name("StoreWriteFailed")
    nonisolated(unsafe) private static var lastFailureNotice = Date.distantPast

    static func reportWriteFailure(_ error: Error) {
        let ns = error as NSError
        let full = ns.code == NSFileWriteOutOfSpaceError
            || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC))
            || ((ns.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(ENOSPC))
        DispatchQueue.main.async {
            guard Date().timeIntervalSince(lastFailureNotice) > 20 else { return }
            lastFailureNotice = Date()
            NotificationCenter.default.post(name: writeFailed, object: nil, userInfo: ["full": full])
        }
    }

    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// 檔名不能用的字元換掉
    static func sanitize(_ name: String) -> String {
        var text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.replacingOccurrences(of: "/", with: "／").replacingOccurrences(of: ":", with: "：")
        if text.hasPrefix(".") { text = "＿" + text.dropFirst() }
        return text.isEmpty ? "未命名" : text
    }

    /// 同一層不重複的資料夾名稱（重複就加 2、3…）
    static func uniqueDirName(_ title: String, parent: UUID?, excluding id: UUID?, in library: LibraryData) -> String {
        var used = Set<String>()
        for f in library.folders where f.parentID == parent && f.id != id && f.deletedAt == nil {
            if let n = f.dirName { used.insert(n) }
        }
        for m in library.notebooks where m.folderID == parent && m.id != id && m.deletedAt == nil {
            if let n = m.dirName { used.insert(n) }
        }
        used.insert(systemFolderName)
        // v12.17.69：磁碟上已經有同名的資料夾（以前沒刪乾淨的、使用者自己在「檔案」App 建的）也要避開，
        // 不然新的筆記本會寫進別人的資料夾、把那邊的 notebook.json 蓋掉。自己現在用的名字不算
        let own = library.folders.first { $0.id == id }?.dirName ?? library.notebooks.first { $0.id == id }?.dirName
        let place = folderPath(parent)
        let base = sanitize(title)
        var name = base
        var k = 2
        while used.contains(name) || (name != own && exists(place.appendingPathComponent(name))) {
            name = "\(base) \(k)"
            k += 1
        }
        return name
    }

    // MARK: 路徑

    /// 最近刪除的東西搬到這裡（不會出現在「檔案」App 的一般資料夾裡）
    static var trashDir: URL { systemDir.appendingPathComponent("最近刪除", isDirectory: true) }

    static func trashName(_ name: String?, id: UUID) -> String {
        "\(name ?? "項目")-\(id.uuidString.prefix(4))"
    }

    static func folderPath(_ folderID: UUID?) -> URL {
        guard let id = folderID, let f = libraryCache.folders.first(where: { $0.id == id }) else { return dir }
        if f.deletedAt != nil {
            return trashDir.appendingPathComponent(trashName(f.dirName, id: id), isDirectory: true)
        }
        return folderPath(f.parentID).appendingPathComponent(f.dirName ?? id.uuidString, isDirectory: true)
    }

    static func notebookDir(_ id: UUID) -> URL {
        guard let m = libraryCache.notebooks.first(where: { $0.id == id }) else {
            return systemDir.appendingPathComponent(id.uuidString, isDirectory: true)
        }
        if m.deletedAt != nil {
            return trashDir.appendingPathComponent(trashName(m.dirName, id: id), isDirectory: true)
        }
        return folderPath(m.folderID).appendingPathComponent(m.dirName ?? id.uuidString, isDirectory: true)
    }

    // MARK: 首頁清單

    static var libraryURL: URL { systemDir.appendingPathComponent("library.json") }
    static var legacyLibraryURL: URL { dir.appendingPathComponent("library.json") }

    /// 上次成功讀到的清單留一份（v12.17.69）
    static var libraryBackupURL: URL { systemDir.appendingPathComponent("library-備份.json") }

    /// v12.17.69：以前 library.json 讀不出來就當成「什麼都沒有」，首頁全空、接著一存就把原本的蓋掉。
    /// 現在每次成功讀到都留一份備份；讀不出來就用備份，壞的那個改名留著
    static func loadLibrary() -> LibraryData {
        var found: LibraryData?
        var bad: [URL] = []
        for url in [libraryURL, legacyLibraryURL] {
            guard let data = contents(of: url, tries: 12) else { continue }   // 沒有這個檔
            if !data.isEmpty, let lib = try? JSONDecoder().decode(LibraryData.self, from: data) {
                found = lib
                if url == libraryURL { try? data.write(to: libraryBackupURL, options: .atomic) }
                break
            }
            markUnreadable(url)
            bad.append(url)
        }
        if found == nil, let saved = decode(LibraryData.self, libraryBackupURL) { found = saved }
        for url in bad where keepAside(url) {
            tell("首頁的清單讀不出來", found == nil
                 ? "清單檔壞了，也沒有備份。筆記的檔案都還在「我的 iPad／筆記軟體」裡，先不要刪 App，跟 Claude 說一聲。"
                 : "已經改用上次打開時的備份，清單可能少了最近新增的筆記本（檔案都還在）。壞掉的清單改名留在 _App資料 裡。")
        }
        let lib = found ?? LibraryData()
        libraryCache = lib
        return lib
    }

    static func saveLibrary(_ library: LibraryData) {
        libraryCache = library
        encode(library, to: libraryURL)
    }

    // MARK: 筆記本

    static func notebookURL(_ id: UUID) -> URL { notebookDir(id).appendingPathComponent("notebook.json") }
    static func legacyNotebookURL(_ id: UUID) -> URL { dir.appendingPathComponent("notebook-\(id.uuidString).json") }

    static func register(_ notebook: NotebookData, id: UUID) {
        var pages: [UUID] = []
        var pdfs = Set<String>()
        for row in notebook.rows {
            for page in row.pages {
                pages.append(page.id)
                if let pdf = page.pdf { pdfs.insert(pdf.file) }
            }
        }
        pageOwner.set(pages, to: id)
        pdfOwner.set(Array(pdfs), to: id)
    }

    static func loadNotebook(_ id: UUID) -> NotebookData {
        let data = peekNotebook(id)
        register(data, id: id)
        return data
    }

    /// 讀筆記本但不登記頁面（背景執行緒可以用；還在排隊存的那一份比檔案新）。
    /// v12.17.69：以前檔案在、但讀不出來，會當成一本空白的，接著一存就把整本蓋掉。
    /// 現在先用最近一份歷史版本的頁面結構頂著（筆跡是一頁一個檔，都還在），壞的檔在存檔前改名留著
    static func peekNotebook(_ id: UUID) -> NotebookData {
        saveLock.lock()
        let waiting = pendingNotebooks[id]?.data
        saveLock.unlock()
        if let waiting = waiting { return waiting }
        var bad: URL?
        for url in [notebookURL(id), legacyNotebookURL(id)] {
            guard let data = contents(of: url), !data.isEmpty else { continue }
            if let notebook = try? JSONDecoder().decode(NotebookData.self, from: data) {
                clearUnreadable(url)
                if notebook.hasUnopened { PackPicture.behind[id] = true }
                return notebook.folded(imagesFolder(id))       // 收起來的換回小標籤（v12.20.1）
            }
            bad = bad ?? url
        }
        if bad == nil, unreadableReason(notebookURL(id)) != nil { bad = notebookURL(id) }
        guard let url = bad else { return NotebookData() }
        markUnreadable(url)
        let name = libraryCache.notebooks.first { $0.id == id }?.title ?? "這本筆記本"
        for snap in snapshots(id) {
            let saved = historyDir(id).appendingPathComponent(snap.id).appendingPathComponent("notebook.json")
            guard let notebook = decode(NotebookData.self, saved) else { continue }
            tell("「\(name)」的頁面清單讀不出來", "先用最近一份歷史版本（\(snap.displayTitle)）的頁面。手寫的筆跡都還在；那之後新增的頁、打的字可能看不到。壞掉的檔案會改名留著，不會被蓋掉。")
            return notebook.folded(imagesFolder(id))
        }
        tell("「\(name)」的頁面清單讀不出來", "也沒有歷史版本可以用，所以先顯示空白。原本的檔案會改名留著，不會被蓋掉；先不要刪這本，跟 Claude 說一聲。")
        return NotebookData()
    }

    /// 檔案裡現在存著的（不看還在排隊的那一份）：存好之後核對用
    static func diskNotebook(_ id: UUID) -> NotebookData? {
        guard let data = try? Data(contentsOf: notebookURL(id)) else { return nil }
        return (try? JSONDecoder().decode(NotebookData.self, from: data))?.folded(imagesFolder(id))
    }

    /// 那一本放圖檔的資料夾
    static func imagesFolder(_ id: UUID) -> URL { notebookDir(id).appendingPathComponent("圖片", isDirectory: true) }

    /// v12.17.46（使用者：最近什麼都卡卡的）：以前每改一個方塊、拖一張圖，都在主執行緒把整本 JSON 編碼、寫檔
    /// （iEM 白板 18 萬字，一次要一兩百毫秒）。現在跟筆跡一樣排進背景佇列，0.3 秒內連續改只寫最後一份；
    /// 還沒寫進檔案前 loadNotebook 拿記憶體這份；搬資料夾、刪除、進背景前會先寫完（finishPendingSaves）
    static func saveNotebook(_ notebook: NotebookData, id: UUID) {
        register(notebook, id: id)
        let url = notebookURL(id)
        saveLock.lock()
        saveGeneration += 1
        let first = pendingNotebooks[id] == nil
        pendingNotebooks[id] = (saveGeneration, notebook, url)
        saveLock.unlock()
        if first { saveQueue.asyncAfter(deadline: .now() + notebookDelay(id)) { writePendingNotebook(id) } }
    }

    /// 現在就排進去寫（v12.19.0）：接下來要存的筆跡排在它後面。收起來的時候小標籤一定比「筆跡拿掉」先存好
    static func writeNotebookFirst(_ id: UUID) {
        saveQueue.async { writePendingNotebook(id) }
    }

    /// 內容沒改，只是照現在的存法再寫一次（收起來的補好圖了；v12.20.1）。在存檔的佇列裡做，不會跟正在存的搶
    static func rewriteNotebook(_ id: UUID) {
        let url = notebookURL(id), folder = imagesFolder(id)
        saveQueue.async {
            saveLock.lock()
            let waiting = pendingNotebooks[id] != nil
            saveLock.unlock()
            // 還有沒寫的：等一下寫的時候就會是新的樣子
            guard !waiting, let data = contents(of: url), let old = try? JSONDecoder().decode(NotebookData.self, from: data) else { return }
            let new = old.folded(folder).opened(folder)
            do {
                try json(new).write(to: url, options: .atomic)
                PackPicture.behind[id] = new.hasUnopened ? true : nil
            } catch { reportWriteFailure(error) }
        }
    }

    /// 改了多久之後寫檔：平常 0.3 秒；存一次要很久的大白板等久一點、最多 2 秒（v12.17.85：以前打字、拖方塊時不管多大都每 0.3 秒整本重寫一次）
    private static func notebookDelay(_ id: UUID) -> Double {
        min(2, max(0.3, (notebookCost[id] ?? 0) * 20))
    }
    private static let notebookCost = LockedMap<UUID, Double>()

    nonisolated(unsafe) private static var pendingNotebooks: [UUID: (generation: Int, data: NotebookData, url: URL)] = [:]

    private static func writePendingNotebook(_ id: UUID) {
        saveLock.lock()
        let job = pendingNotebooks[id]
        saveLock.unlock()
        guard let job = job else { return }
        let started = CFAbsoluteTimeGetCurrent()
        var ok = true
        do {
            // 收起來的寫成攤開的圖，舊版打開才看得到（v12.20.1；PackPicture.swift）
            let data = try PowerLog.job("存筆記本") { () -> Data in
                let out = job.data.opened(job.url.deletingLastPathComponent().appendingPathComponent("圖片", isDirectory: true))
                PackPicture.behind[id] = out.hasUnopened ? true : nil
                return try json(out)
            }
            ensureDir(job.url.deletingLastPathComponent())
            if keepAside(job.url) { try data.write(to: job.url, options: .atomic) } else { ok = false }
        } catch {
            ok = false
            reportWriteFailure(error)
        }
        if ok { notebookCost[id] = CFAbsoluteTimeGetCurrent() - started }
        saveLock.lock()
        let newer = pendingNotebooks[id].map { $0.generation != job.generation } ?? false
        if ok, !newer { pendingNotebooks[id] = nil }
        saveLock.unlock()
        if !ok {
            retryLater("notebook-" + id.uuidString) { writePendingNotebook(id) }       // 存不進去（空間滿）：留著記憶體這份，過一下再試
        } else if newer {
            saveQueue.asyncAfter(deadline: .now() + notebookDelay(id)) { writePendingNotebook(id) }  // 寫的時候又改了：再寫一次
        }
    }

    // MARK: 筆跡

    static func drawingURL(_ pageID: UUID) -> URL {
        let name = "page-\(pageID.uuidString).drawing"
        guard let owner = pageOwner[pageID] else { return dir.appendingPathComponent(name) }
        return notebookDir(owner).appendingPathComponent("筆跡", isDirectory: true).appendingPathComponent(name)
    }

    static func legacyDrawingURL(_ pageID: UUID) -> URL {
        dir.appendingPathComponent("page-\(pageID.uuidString).drawing")
    }

    static func loadDrawing(_ pageID: UUID) -> PKDrawing {
        saveLock.lock()
        let waiting = pendingSaves[pageID]?.drawing            // 還在排隊存檔的那一份比檔案新
        saveLock.unlock()
        if let waiting = waiting { return waiting }
        if let early = preloaded.take(pageID), early.stamp == FileStamp(drawingURL(pageID)) { return early.drawing }   // 背景先讀好的（v12.17.69）
        if BoardTiles.isTiled(pageID) { return BoardTiles.loadAll(pageID) }   // 分區儲存的頁（v12.11.0）：所有格子合起來
        // 新位置找不到就找舊位置（整理到一半出問題也讀得到）
        for url in [drawingURL(pageID), legacyDrawingURL(pageID)] {
            switch readDrawing(url) {
            case .missing: continue
            case .value(let drawing):
                clearUnreadable(url)
                return drawing
            case .unreadable:
                // v12.17.69：以前這裡當成空白頁，接著一寫字就把原本的檔蓋掉
                if markUnreadable(url) { retryDrawing(pageID, url, tries: 3) }
                return PKDrawing()
            }
        }
        return PKDrawing()
    }

    // MARK: 筆跡先在背景讀好（v12.17.69）
    // 翻頁時下一頁的筆跡先在背景解開，輪到要建那一頁就不用在主執行緒讀。
    // 用之前比對檔案（修改時間、大小、編號）：讀好之後檔案又變了（存檔、恢復版本、刪除）就不用這份，重新讀

    private struct FileStamp: Equatable {
        let seconds: Int, nanos: Int, size: Int64, inode: UInt64

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            seconds = info.st_mtimespec.tv_sec
            nanos = info.st_mtimespec.tv_nsec
            size = Int64(info.st_size)
            inode = UInt64(info.st_ino)
        }
    }

    private static let preloaded = LockedMap<UUID, (drawing: PKDrawing, stamp: FileStamp)>()
    private static let preloading = LockedMap<UUID, Bool>()
    private static let preloadQueue = DispatchQueue(label: "note.drawing.preload", qos: .userInitiated)

    static func preloadDrawing(_ pageID: UUID) {
        guard preloaded[pageID] == nil, preloading[pageID] == nil else { return }
        saveLock.lock()
        let waiting = pendingSaves[pageID] != nil              // 還沒寫進檔案的本來就在記憶體裡
        saveLock.unlock()
        guard !waiting, !BoardTiles.isTiled(pageID) else { return }
        let url = drawingURL(pageID)
        preloading[pageID] = true
        preloadQueue.async {
            defer { preloading[pageID] = nil }
            autoreleasepool {
                guard let stamp = FileStamp(url), let data = try? Data(contentsOf: url), !data.isEmpty,
                      let drawing = try? PKDrawing(data: data), FileStamp(url) == stamp else { return }   // 讀不到的交給 loadDrawing 處理
                preloaded[pageID] = (drawing, stamp)
            }
        }
    }

    static func isPreloading(_ pageID: UUID) -> Bool { preloading[pageID] != nil }
    /// 捲走了、不會用到的先讀好的筆跡放掉
    static func keepPreloaded(_ pages: Set<UUID>) { preloaded.keep(pages) }

    // MARK: 讀不出來的檔案（v12.17.69）
    // 檔案在、但是讀取或解碼失敗（一時開太多檔、記憶體不夠，或真的壞掉）。以前一律當成空白，之後一存檔就把原本的蓋掉。
    // 現在：1. 記下來、過一下自己再讀，讀到了就放回畫面；2. 要存這個檔之前再讀一次，讀得到就跟新寫的合在一起；
    //      3. 還是讀不出來，就把原本的改名留在旁邊（讀不出來-時間-原檔名）再寫新的，絕對不蓋掉；4. 跳提示，請使用者去歷史版本恢復

    private enum DrawingRead { case missing, unreadable, value(PKDrawing) }

    /// 檔案內容；沒有這個檔回傳 nil，在但是讀不到（重試過）回傳空的 Data 並記下原因
    private static func contents(of url: URL, tries: Int = 3) -> Data? {
        for attempt in 1...max(tries, 1) {
            do { return try Data(contentsOf: url) } catch {
                guard exists(url) else { return nil }
                if attempt == tries { noteUnreadable(url, error.localizedDescription) } else { usleep(20_000) }
            }
        }
        return Data()
    }

    private static func readDrawing(_ url: URL) -> DrawingRead {
        guard let data = contents(of: url) else { return .missing }
        if data.isEmpty { return unreadableReason(url) == nil ? .missing : .unreadable }   // 真的是 0 位元組＝沒寫過
        if let drawing = try? PKDrawing(data: data) { return .value(drawing) }
        noteUnreadable(url, "解不開（\(data.count) 位元組）")
        return .unreadable
    }

    /// 讀不出來的檔案（路徑 → 原因）
    private static let unreadable = LockedMap<String, String>()
    /// 已經跟使用者說過的
    private static let unreadableTold = LockedMap<String, Bool>()

    private static func noteUnreadable(_ url: URL, _ why: String) { unreadable[url.path] = why }
    static func unreadableReason(_ url: URL) -> String? { unreadable[url.path] }
    private static func clearUnreadable(_ url: URL) {
        guard unreadable[url.path] != nil else { return }
        unreadable[url.path] = nil
        unreadableTold[url.path] = nil
    }

    /// 記下「這個檔讀不出來」；第一次才回傳 true
    @discardableResult
    private static func markUnreadable(_ url: URL) -> Bool {
        if unreadable[url.path] == nil { unreadable[url.path] = "解不開" }
        guard unreadableTold[url.path] == nil else { return false }
        unreadableTold[url.path] = true
        return true
    }

    /// 要寫這個檔之前呼叫：它是讀不出來的那種，就改名留在旁邊。改不了名回傳 false（這次先不要寫）
    private static func keepAside(_ url: URL) -> Bool {
        guard unreadable[url.path] != nil else { return true }
        guard exists(url) else { clearUnreadable(url); return true }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "讀不出來-\(formatter.string(from: Date()))-\(url.lastPathComponent)"
        do {
            try FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent(name))
            clearUnreadable(url)
            return true
        } catch {
            reportWriteFailure(error)
            return false
        }
    }

    /// 筆跡檔讀不出來：過一下再讀（1、4、10 秒後）。讀到了就通知畫面把筆跡放回去；都讀不到就跳提示
    private static func retryDrawing(_ pageID: UUID, _ url: URL, tries: Int) {
        let wait: Double = tries == 3 ? 1 : (tries == 2 ? 3 : 6)
        saveQueue.asyncAfter(deadline: .now() + wait) {
            guard unreadableReason(url) != nil else { return }       // 存檔時已經讀到、或已經改名留著了
            if case .value(let old) = readDrawing(url) {
                clearUnreadable(url)
                announceRecovered(pageID, old)
            } else if tries > 1 {
                retryDrawing(pageID, url, tries: tries - 1)
            } else {
                tell("有一頁的筆跡讀不出來", "這一頁先顯示空白，原本的筆跡檔還在，不會被蓋掉（會改名留著）。可以到「⋯ → 恢復歷史版本」找回這一頁。")
            }
        }
    }

    /// 剛剛讀不出來的筆跡讀到了（object：DrawingBox；userInfo["page"]：頁面編號）：NotebookView 把它放回畫布
    static let drawingRecovered = Notification.Name("StoreDrawingRecovered")
    private static func announceRecovered(_ pageID: UUID, _ old: PKDrawing) {
        let box = DrawingBox(drawing: old)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: drawingRecovered, object: nil, userInfo: ["page": pageID, "drawing": box])
        }
    }

    /// 要讓使用者知道的事：跳一個視窗（同樣的話這次開 App 只說一次）
    static func tell(_ title: String, _ message: String, always: Bool = false) {
        guard always || told[title] == nil else { return }
        told[title] = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)    // 剛開 App 時畫面還沒好，等一下
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "知道了", style: .default))
            Presenter.present(alert)
        }
    }
    /// 這次開 App 說過的（自動測試也用它看有沒有提示）
    static let told = LockedMap<String, String>()

    // MARK: 存檔排隊

    // 存檔都排進同一條佇列（v12.10.1）。使用者實測：白板 1 萬筆整份存一次要 4.9 秒，以前每次停筆都在主執行緒存，畫面就卡住。
    // 筆跡多的頁改成丟到背景存（saveDrawingLater）；同一頁只留最新的一份；還沒寫進檔案的，loadDrawing 會先拿記憶體裡這一份
    private static let saveQueue: DispatchQueue = {
        let q = DispatchQueue(label: "note.drawing.save", qos: .utility)
        q.setSpecific(key: onSaveQueue, value: true)
        return q
    }()
    private static let onSaveQueue = DispatchSpecificKey<Bool>()
    private static let saveLock = NSLock()
    nonisolated(unsafe) private static var pendingSaves: [UUID: (generation: Int, drawing: PKDrawing, url: URL)] = [:]
    nonisolated(unsafe) private static var saveGeneration = 0
    /// 每一頁上次寫檔花幾秒（筆跡很多的頁停筆後晚一點再存，不要一停筆就整份重寫）
    private static let saveCost = LockedMap<UUID, Double>()

    /// 停筆多久之後存檔：平常 0.6 秒；上次存很久的頁（幾萬筆的白板）等久一點，最多 4 秒
    static func saveDelay(_ pageID: UUID) -> Double {
        min(4, max(0.6, (saveCost[pageID] ?? 0) * 2))
    }

    private static func queueSave(_ drawing: PKDrawing, pageID: UUID) {
        let url = drawingURL(pageID)
        saveLock.lock()
        saveGeneration += 1
        pendingSaves[pageID] = (saveGeneration, drawing, url)
        saveLock.unlock()
    }

    private static func writePending(_ pageID: UUID) {
        saveLock.lock()
        let job = pendingSaves[pageID]
        saveLock.unlock()
        guard let job = job else { return }
        let started = CFAbsoluteTimeGetCurrent()
        guard PowerLog.job("存筆跡", { writeDrawing(job.drawing, pageID: pageID, to: job.url) }) else {
            // v12.15.8：沒存進去就留著記憶體裡這一份（loadDrawing 先拿它，重新載入頁面不會變回舊的），過一下再試
            retryLater("page-" + pageID.uuidString) { writePending(pageID) }
            return
        }
        saveCost[pageID] = CFAbsoluteTimeGetCurrent() - started
        saveLock.lock()
        if pendingSaves[pageID]?.generation == job.generation { pendingSaves[pageID] = nil }   // 寫的這段時間沒有更新的才拿掉
        saveLock.unlock()
    }

    private static func writeDrawing(_ drawing: PKDrawing, pageID: UUID, to url: URL) -> Bool {
        let tiles = BoardTiles.dir(forDrawing: url)
        if BoardTiles.isFolder(tiles) {
            return BoardTiles.writeChanged(drawing, folder: tiles) != nil   // 分區儲存的頁（v12.11.0）：只寫有變的格子
        }
        var all = drawing
        if unreadableReason(url) != nil {
            if case .value(let old) = readDrawing(url) {       // 現在讀得到了：舊的筆跡跟這段時間新寫的合在一起
                clearUnreadable(url)
                all = old.combined(with: drawing)
                announceRecovered(pageID, old)
            } else if !keepAside(url) {
                return false
            }
        }
        ensureDir(url.deletingLastPathComponent())
        do {
            try all.dataRepresentation().write(to: url, options: .atomic)
            return true
        } catch {
            reportWriteFailure(error)
            return false
        }
    }

    /// 存不進去的過 15 秒再試；同一個東西只排一次
    nonisolated(unsafe) private static var retrying: Set<String> = []
    private static func retryLater(_ key: String, _ work: @escaping @Sendable () -> Void) {
        saveLock.lock()
        let first = retrying.insert(key).inserted
        saveLock.unlock()
        guard first else { return }
        saveQueue.asyncAfter(deadline: .now() + 15) {
            saveLock.lock()
            retrying.remove(key)
            saveLock.unlock()
            work()
        }
    }

    /// 馬上存好才回來（頁面不大、或一定要立刻寫進檔案的時候）
    static func saveDrawing(_ drawing: PKDrawing, pageID: UUID) {
        queueSave(drawing, pageID: pageID)
        onQueue { writePending(pageID) }
    }

    /// 丟到背景存（筆跡很多的頁）；要確定都寫完用 finishPendingSaves()
    static func saveDrawingLater(_ drawing: PKDrawing, pageID: UUID) {
        queueSave(drawing, pageID: pageID)
        saveQueue.async { writePending(pageID) }
    }

    /// 在存檔佇列裡做，做完才回來（已經在佇列裡就直接做，不會卡死）
    private static func onQueue(_ work: () -> Void) {
        if DispatchQueue.getSpecific(key: onSaveQueue) == true { work() } else { saveQueue.sync(execute: work) }
    }

    /// 等背景的存檔都做完。v12.17.69：要直接碰檔案的（搬資料夾、複製、歷史版本、備份）自己會先叫這個；
    /// 平常離開筆記本、開面板不用等，loadDrawing／loadNotebook／loadImage 都會先拿還沒寫完的那一份
    static func finishPendingSaves() {
        onQueue { writeAllPending() }
    }

    private static func writeAllPending() {
        saveLock.lock()
        let images = Array(pendingImages.keys)
        let pages = Array(pendingSaves.keys)
        let notebooks = Array(pendingNotebooks.keys)
        let files = Array(pendingFiles.keys)
        saveLock.unlock()
        for name in images { writePendingImage(name) }
        for id in pages { writePending(id) }
        for id in notebooks { writePendingNotebook(id) }
        for path in files { writePendingFile(path) }
    }

    /// App 要離開前景（v12.17.69）：主執行緒不等（以前筆跡多的白板會停幾秒，切換 App 時卡住），
    /// 跟系統要時間，在背景把排隊中的寫完
    @MainActor
    static func finishSavesInBackground() {
        let hold = BackgroundHold("存檔")
        saveQueue.async(qos: .userInitiated, flags: .enforceQoS) {
            writeAllPending()
            Task { @MainActor in hold.end() }
        }
    }

    /// 還沒寫進檔案的有幾樣（自動測試、/perf 用）
    static var waitingCount: Int {
        saveLock.lock()
        defer { saveLock.unlock() }
        return pendingSaves.count + pendingNotebooks.count + pendingImages.count + pendingFiles.count
    }

    // MARK: 小檔（修改紀錄）

    /// 編碼、寫檔都丟到背景；同一個檔只寫最新的一份；寫不進去會跳警告、過一下再試（v12.17.69）
    static func encodeLater<T: Encodable & Sendable>(_ value: T, to url: URL) {
        let make: @Sendable () throws -> Data = { try json(value) }
        saveLock.lock()
        saveGeneration += 1
        pendingFiles[url.path] = (saveGeneration, url, make)
        saveLock.unlock()
        let path = url.path
        saveQueue.async { writePendingFile(path) }
    }

    nonisolated(unsafe) private static var pendingFiles: [String: (generation: Int, url: URL, make: @Sendable () throws -> Data)] = [:]

    private static func writePendingFile(_ path: String) {
        saveLock.lock()
        let job = pendingFiles[path]
        saveLock.unlock()
        guard let job = job else { return }
        do {
            let data = try job.make()
            ensureDir(job.url.deletingLastPathComponent())
            guard keepAside(job.url) else { return retryLater(path) { writePendingFile(path) } }
            try data.write(to: job.url, options: .atomic)
        } catch {
            reportWriteFailure(error)
            return retryLater(path) { writePendingFile(path) }
        }
        saveLock.lock()
        if pendingFiles[path]?.generation == job.generation { pendingFiles[path] = nil }
        saveLock.unlock()
    }

    /// 讀一個小檔（JSON）。在、但讀不出來：先給 nil，之後要存的時候會把原本的改名留著、不蓋掉
    static func decodeKeeping<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        guard let data = contents(of: url), !data.isEmpty else { return nil }
        if let value = try? JSONDecoder().decode(type, from: data) { return value }
        noteUnreadable(url, "解不開")
        return nil
    }

    // MARK: 歷史版本
    // 存頁面結構（notebook.json）和筆跡；PDF、圖片檔不會被改動，不重複複製

    static let autoSnapshotLimit = 10

    /// 存歷史版本、算指紋要用到的東西（v12.17.69）。檔案的位置先在主執行緒算好，之後可以整個丟到背景做
    struct SnapshotPlan: @unchecked Sendable {
        let id: UUID
        let notebook: NotebookData
        let history: URL
        /// 每一頁：編號、筆跡檔可能在的位置（新的、舊的）
        let pages: [(id: UUID, files: [URL])]
    }

    static func snapshotPlan(_ notebook: NotebookData, id: UUID) -> SnapshotPlan {
        var folders: [UUID: URL] = [:]                         // 同一本的資料夾只算一次（幾百頁的課本）
        var pages: [(id: UUID, files: [URL])] = []
        for row in notebook.rows {
            for page in row.pages {
                let name = "page-\(page.id.uuidString).drawing"
                var files = [legacyDrawingURL(page.id)]
                if let owner = pageOwner[page.id] {
                    let folder = folders[owner] ?? notebookDir(owner).appendingPathComponent("筆跡", isDirectory: true)
                    folders[owner] = folder
                    files.insert(folder.appendingPathComponent(name), at: 0)
                }
                pages.append((page.id, files))
            }
        }
        return SnapshotPlan(id: id, notebook: notebook, history: historyDir(id), pages: pages)
    }

    /// 內容的指紋（頁面結構＋每一頁的筆跡）；「上次看到第幾頁」不算，翻頁不會讓內容變成不一樣
    static func fingerprint(_ notebook: NotebookData, id: UUID) -> String {
        finishPendingSaves()
        return fingerprint(snapshotPlan(notebook, id: id))
    }

    private static func fingerprint(_ plan: SnapshotPlan) -> String {
        var copy = plan.notebook
        copy.lastPage = nil
        var hash: UInt64 = 0xcbf29ce484222325                 // FNV-1a：每次執行結果都一樣
        func mix(_ data: Data) {
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                var h = hash
                for byte in raw {
                    h ^= UInt64(byte)
                    h = h &* 0x100000001b3
                }
                hash = h
            }
        }
        // v12.11.0：欄位照字母順序輸出。沒指定的話同樣的內容兩次輸出的欄位順序可能不同，
        // 指紋就不一樣（自動測試抓到的），「內容沒變就不重複存歷史版本」會失效
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let json = try? encoder.encode(copy) { mix(json) }
        for page in plan.pages {
            autoreleasepool {
                mix(Data(page.id.uuidString.utf8))
                if let tiles = page.files.first.map({ BoardTiles.dir(forDrawing: $0) }), BoardTiles.isFolder(tiles) {
                    for tile in BoardTiles.allData(folder: tiles) {   // 分區儲存的頁：每一格的檔名和內容
                        mix(Data(tile.name.utf8))
                        mix(tile.data)
                    }
                    return
                }
                for url in page.files {
                    if let data = try? Data(contentsOf: url) {
                        mix(data)
                        break
                    }
                }
            }
        }
        return String(hash, radix: 16)
    }

    static func historyDir(_ id: UUID) -> URL {
        notebookDir(id).appendingPathComponent("歷史版本", isDirectory: true)
    }

    static func snapshots(_ id: UUID) -> [SnapshotInfo] { snapshots(in: historyDir(id)) }

    private static func snapshots(in history: URL) -> [SnapshotInfo] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: history, includingPropertiesForKeys: nil)) ?? []
        var list: [SnapshotInfo] = []
        for folder in folders {
            if var info = decode(SnapshotInfo.self, folder.appendingPathComponent("info.json")) {
                info.id = folder.lastPathComponent
                list.append(info)
            }
        }
        return list.sorted { (a: SnapshotInfo, b: SnapshotInfo) -> Bool in a.date > b.date }
    }

    /// 存一份歷史版本。v12.17.69：哪一頁沒複製成功（空間滿）就整份不要，回傳 nil；以前會留一份缺頁的，恢復時那幾頁變空白
    @discardableResult
    static func makeSnapshot(_ notebook: NotebookData, id: UUID, manual: Bool, reason: String,
                             trim: Bool = true) -> SnapshotInfo? {
        finishPendingSaves()                                   // 還在排隊的筆跡先寫進檔案
        return makeSnapshot(snapshotPlan(notebook, id: id), manual: manual, reason: reason, trim: trim, print: nil)
    }

    private static func makeSnapshot(_ plan: SnapshotPlan, manual: Bool, reason: String, trim: Bool,
                                     print known: String?) -> SnapshotInfo? {
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        let now = Date()
        var name = formatter.string(from: now) + (manual ? " 手動" : " 自動")
        if exists(plan.history.appendingPathComponent(name)) { name += " \(UUID().uuidString.prefix(4))" }
        let folder = plan.history.appendingPathComponent(name, isDirectory: true)
        let drawings = folder.appendingPathComponent("筆跡", isDirectory: true)
        do {
            try fm.createDirectory(at: drawings, withIntermediateDirectories: true)
            for page in plan.pages {
                let file = "page-\(page.id.uuidString)"
                if let tiles = page.files.first.map({ BoardTiles.dir(forDrawing: $0) }), BoardTiles.isFolder(tiles) {
                    // 分區儲存的頁：整個格子資料夾複製一份
                    guard BoardTiles.copyFolder(from: tiles, to: drawings.appendingPathComponent(file + ".tiles")) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    continue
                }
                for src in page.files where exists(src) {
                    try fm.copyItem(at: src, to: drawings.appendingPathComponent(file + ".drawing"))
                    break
                }
            }
            try json(plan.notebook.opened(plan.history.deletingLastPathComponent().appendingPathComponent("圖片", isDirectory: true))).write(to: folder.appendingPathComponent("notebook.json"), options: .atomic)
            var info = SnapshotInfo(id: name, date: now, manual: manual, reason: reason, pageCount: plan.pages.count)
            info.fingerprint = known ?? fingerprint(plan)
            try JSONEncoder().encode(info).write(to: folder.appendingPathComponent("info.json"), options: .atomic)
            if !manual && trim { trimAutoSnapshots(in: plan.history, protecting: nil) }
            return info
        } catch {
            try? fm.removeItem(at: folder)                     // 沒存完整的那一份（剛剛自己做的）
            reportWriteFailure(error)
            return nil
        }
    }

    /// 每天第一次打開那一本時存一份（等於上一次用完的樣子）；內容沒變就不存。
    /// v12.17.69：整個丟到背景。以前打開時在主執行緒把整本的筆跡檔讀一遍算指紋、再一個一個複製，大本會停住。
    /// 排在存檔的佇列裡：打開之後才寫的字，要等這一份做完才會寫進檔案，存到的一定是打開時的樣子
    static func dailySnapshotLater(_ notebook: NotebookData, id: UUID) {
        let plan = snapshotPlan(notebook, id: id)
        snapshotChecked[id] = Calendar.current.startOfDay(for: Date())
        saveQueue.async {
            let list = snapshots(in: plan.history)
            if let last = list.first(where: { !$0.manual }), Calendar.current.isDateInToday(last.date) { return }
            let now = fingerprint(plan)
            if let latest = list.first, latest.fingerprint == now { return }
            _ = makeSnapshot(plan, manual: false, reason: "每日自動", trim: true, print: now)
        }
    }

    private static let snapshotChecked = LockedMap<UUID, Date>()
    /// 這一本今天（這次開 App 之後）已經看過要不要存了
    static func snapshotCheckedToday(_ id: UUID) -> Bool {
        snapshotChecked[id].map { Calendar.current.isDateInToday($0) } ?? false
    }

    /// 自動保存最多留 10 份，舊的刪掉（手動保存不動）；protecting：這一份不刪
    static func trimAutoSnapshots(_ id: UUID, protecting: String? = nil) {
        trimAutoSnapshots(in: historyDir(id), protecting: protecting)
    }

    private static func trimAutoSnapshots(in history: URL, protecting: String?) {
        let autos = snapshots(in: history).filter { !$0.manual && $0.id != protecting }
        for old in autos.dropFirst(autoSnapshotLimit) {
            try? FileManager.default.removeItem(at: history.appendingPathComponent(old.id))
        }
    }

    /// 改標題、摘要
    static func updateSnapshot(_ snapshot: SnapshotInfo, notebook id: UUID) {
        encode(snapshot, to: historyDir(id).appendingPathComponent(snapshot.id).appendingPathComponent("info.json"))
    }

    /// 預覽用：讀出那個版本的頁面結構（現在已經刪掉的頁也找得到它的 PDF、圖片）
    static func snapshotNotebook(_ snapshot: SnapshotInfo, notebook id: UUID) -> NotebookData? {
        let url = historyDir(id).appendingPathComponent(snapshot.id).appendingPathComponent("notebook.json")
        guard let data = decode(NotebookData.self, url)?.folded(imagesFolder(id)) else { return nil }
        register(data, id: id)
        return data
    }

    static func snapshotDrawing(_ snapshot: SnapshotInfo, notebook id: UUID, pageID: UUID) -> PKDrawing {
        let url = historyDir(id).appendingPathComponent(snapshot.id).appendingPathComponent("筆跡", isDirectory: true)
            .appendingPathComponent("page-\(pageID.uuidString).drawing")
        let tiles = BoardTiles.dir(forDrawing: url)             // 那個版本是分區儲存的（v12.11.0）
        if BoardTiles.isFolder(tiles) { return BoardTiles.loadAll(folder: tiles, remember: false) }
        if let data = try? Data(contentsOf: url), let drawing = try? PKDrawing(data: data) { return drawing }
        return PKDrawing()
    }

    static func deleteSnapshot(_ snapshot: SnapshotInfo, notebook id: UUID) {
        try? FileManager.default.removeItem(at: historyDir(id).appendingPathComponent(snapshot.id))
    }

    /// 把歷史版本的頁面結構和筆跡放回去，回傳讀出來的筆記本。
    /// v12.17.69：先把每一頁要換的檔案準備在旁邊，全部好了才一次換上去；哪一頁失敗（空間滿、讀不出來）就整個不換，
    /// 現在的筆跡原封不動（以前是先刪再複製，中途失敗那幾頁就不見）
    static func restoreSnapshot(_ snapshot: SnapshotInfo, notebook id: UUID) -> NotebookData? {
        finishPendingSaves()
        let fm = FileManager.default
        let folder = historyDir(id).appendingPathComponent(snapshot.id)
        guard let data = decode(NotebookData.self, folder.appendingPathComponent("notebook.json"))?.folded(imagesFolder(id)) else { return nil }
        register(data, id: id)
        let saved = folder.appendingPathComponent("筆跡", isDirectory: true)
        var ready: [(temp: URL?, target: URL)] = []            // temp 沒有值：那時候是空白的頁
        var tiled: [(page: UUID, folder: URL?, drawing: PKDrawing)] = []
        func giveUp() -> NotebookData? {
            for item in ready { if let temp = item.temp { try? fm.removeItem(at: temp) } }
            return nil
        }
        for page in data.rows.flatMap({ $0.pages }) {
            let target = drawingURL(page.id)
            ensureDir(target.deletingLastPathComponent())
            let src = saved.appendingPathComponent("page-\(page.id.uuidString).drawing")
            // 分區儲存（v12.11.0）：這一頁現在用哪一種存法，恢復之後還是那一種
            let srcTiles = BoardTiles.dir(forDrawing: src)
            let snapTiled = BoardTiles.isFolder(srcTiles)
            if BoardTiles.isTiled(page.id) {
                if snapTiled {
                    tiled.append((page.id, srcTiles, PKDrawing()))
                } else {                                        // 那個版本是單一檔（或空白）：內容換成它，拆成格子存
                    switch readDrawing(src) {
                    case .missing: tiled.append((page.id, nil, PKDrawing()))
                    case .value(let old): tiled.append((page.id, nil, old))
                    case .unreadable: return giveUp()
                    }
                }
                continue
            }
            guard snapTiled || exists(src) else {
                ready.append((nil, target))
                continue
            }
            let temp = target.appendingPathExtension("restore")
            try? fm.removeItem(at: temp)
            do {
                if snapTiled {                                  // 那個版本是分區的、現在是單一檔：合起來寫成單一檔
                    try BoardTiles.loadAll(folder: srcTiles, remember: false).dataRepresentation().write(to: temp)
                } else {
                    try fm.copyItem(at: src, to: temp)
                }
                ready.append((temp, target))
            } catch {
                ready.append((temp, target))
                reportWriteFailure(error)
                return giveUp()
            }
        }
        for item in tiled {
            if let source = item.folder {
                guard BoardTiles.replaceFolder(item.page, with: source) else { return giveUp() }
            } else {
                BoardTiles.forget(item.page)
                guard BoardTiles.writeChanged(item.drawing, folder: BoardTiles.dir(item.page)) != nil else { return giveUp() }
            }
        }
        onQueue {
            for page in data.rows.flatMap({ $0.pages }) { dropPending(page.id) }   // 沒存進去、還在等重試的：不要之後又蓋回來
            for item in ready {
                _ = keepAside(item.target)                     // 現在這個是讀不出來的檔：改名留著
                if let temp = item.temp {
                    if rename(temp.path, item.target.path) != 0 { reportWriteFailure(CocoaError(.fileWriteUnknown)) }
                } else {
                    try? fm.removeItem(at: item.target)        // 那時候是空白的頁：清掉現在的筆跡
                }
            }
        }
        saveNotebook(data, id: id)
        return data
    }

    private static func dropPending(_ pageID: UUID) {
        saveLock.lock()
        pendingSaves[pageID] = nil
        saveLock.unlock()
    }

    static func deleteDrawing(_ pageID: UUID) {
        let files = [drawingURL(pageID), legacyDrawingURL(pageID)]
        onQueue {
            dropPending(pageID)                                 // 還在排隊的也不要再寫出來（v12.17.69）
            BoardTiles.remove(pageID)                           // 分區儲存的格子檔（v12.11.0）
            for url in files { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// 一頁的筆跡檔複製給另一頁（複製筆記本、把頁面移到別本）。分區儲存的頁：格子資料夾也一起複製。
    /// 沒複製成功回傳 false（v12.17.69；以前不吭聲，移到別本之後那一頁變空白、原本的又刪掉了）
    static func copyDrawingFiles(from old: UUID, to new: UUID) -> Bool {
        for src in [drawingURL(old), legacyDrawingURL(old)] where exists(src) {
            let dst = drawingURL(new)
            ensureDir(dst.deletingLastPathComponent())
            do { try FileManager.default.copyItem(at: src, to: dst) } catch {
                reportWriteFailure(error)
                return false
            }
            break
        }
        return !BoardTiles.isTiled(old) || BoardTiles.copy(from: old, to: new)
    }

    // MARK: 圖片

    /// 原圖的記憶體快取。v12.17.44（閃退報告：Image IO 用到 4.6 GB）：以前是沒上限的字典，
    /// 首頁封面、匯出、選取讀過的每張原圖都永遠留著；現在超過 200 MB 自動丟掉舊的，要用再從檔案讀
    nonisolated(unsafe) static let imageCache = ImageMemory(limitMB: 200)

    static func imagesDir(_ pageID: UUID) -> URL {
        guard let owner = pageOwner[pageID] else { return dir.appendingPathComponent("圖片", isDirectory: true) }
        return notebookDir(owner).appendingPathComponent("圖片", isDirectory: true)
    }

    /// 存一張圖片到那一頁所屬筆記本的「圖片」資料夾，回傳檔名。
    /// v12.17.69：編碼和寫檔丟到背景（一張照片在主執行緒編碼要好幾百毫秒，一次放很多張畫面會停住）；
    /// 還沒寫好之前要讀的都先拿記憶體這一份（loadImage、waitingImage）
    static func saveImage(_ image: UIImage, pageID: UUID) -> String? {
        var hasAlpha = false
        if let info = image.cgImage?.alphaInfo {
            hasAlpha = !(info == .none || info == .noneSkipFirst || info == .noneSkipLast)
        }
        let name = "img-\(UUID().uuidString)" + (hasAlpha ? ".png" : ".jpg")
        let url = imagesDir(pageID).appendingPathComponent(name)
        guard image.cgImage != nil else {                       // 特殊格式（不是一般的點陣圖）：當場編碼，編不了就算了
            guard let bytes = image.jpegData(compressionQuality: 0.9) else { return nil }
            ensureDir(url.deletingLastPathComponent())
            do { try bytes.write(to: url, options: .atomic) } catch {
                reportWriteFailure(error)
                return nil
            }
            imageCache[name] = image
            return name
        }
        queueImage(image, name: name, url: url)
        return name
    }

    /// 同一個檔名換成新的圖（白板卡片的封面更新；v12.12.0）
    static func overwriteImage(_ image: UIImage, file: String, pageID: UUID) {
        ImageDisplay.forget(file)
        queueImage(image, name: file, url: imagesDir(pageID).appendingPathComponent(file))
    }

    nonisolated(unsafe) private static var pendingImages: [String: (generation: Int, image: UIImage, url: URL, bytes: Int)] = [:]

    private static func queueImage(_ image: UIImage, name: String, url: URL) {
        let bytes = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        saveLock.lock()
        saveGeneration += 1
        pendingImages[name] = (saveGeneration, image, url, bytes)
        let waiting = pendingImages.values.reduce(0) { $0 + $1.bytes }
        saveLock.unlock()
        imageCache[name] = image
        // 一次放很多張：還沒寫好的原圖都要留在記憶體，超過 160 MB 就等前面的寫完再繼續
        if waiting > 160 * 1_048_576 { finishPendingSaves() } else { saveQueue.async { writePendingImage(name) } }
    }

    private static func writePendingImage(_ name: String) {
        saveLock.lock()
        let job = pendingImages[name]
        saveLock.unlock()
        guard let job = job else { return }
        let ok: Bool = autoreleasepool {
            let data: Data? = name.hasSuffix(".png") ? job.image.pngData() : job.image.jpegData(compressionQuality: 0.9)
            guard let bytes = data else { return false }
            ensureDir(job.url.deletingLastPathComponent())
            do {
                try bytes.write(to: job.url, options: .atomic)
                return true
            } catch {
                reportWriteFailure(error)
                return false
            }
        }
        guard ok else { return retryLater(name) { writePendingImage(name) } }
        saveLock.lock()
        if pendingImages[name]?.generation == job.generation { pendingImages[name] = nil }
        saveLock.unlock()
    }

    /// 還沒寫進檔案的圖（背景要讀檔的先問這裡）
    static func waitingImage(_ file: String) -> UIImage? {
        saveLock.lock()
        defer { saveLock.unlock() }
        return pendingImages[file]?.image
    }

    static func loadImage(_ file: String, pageID: UUID) -> UIImage? {
        if let image = imageCache[file] ?? waitingImage(file) { return image }
        let url = imagesDir(pageID).appendingPathComponent(file)
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        imageCache[file] = image
        return image
    }

    // MARK: PDF

    static func pdfURL(_ file: String) -> URL {
        if let owner = pdfOwner[file] {
            let url = notebookDir(owner).appendingPathComponent(file)
            if exists(url) { return url }
        }
        return dir.appendingPathComponent(file)
    }

    /// 把使用者選的 PDF 複製進某本筆記本的資料夾，回傳檔名
    static func importPDF(from url: URL, notebook id: UUID) -> String? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let name = "pdf-\(UUID().uuidString).pdf"
        let folder = notebookDir(id)
        ensureDir(folder)
        do {
            try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent(name))
            pdfOwner[name] = id
            return name
        } catch {
            return nil
        }
    }

    /// 把幾列頁面複製到另一本筆記本的最後面（移出頁面用；原本那本自己再刪掉）。
    /// at：插在目的地第幾列前面（v12.15.10，使用者：400 多頁不要都放最後面）；nil＝最後面。
    /// v12.17.69：筆跡、圖片、PDF 有一樣沒複製成功（空間滿）就整個不做、回傳 false；
    /// 以前永遠回傳 true，呼叫的地方接著把原本的頁刪掉，那幾頁就不見了
    @discardableResult
    static func transferRows(_ rows: [PageRow], to target: UUID, at: Int? = nil) -> Bool {
        var dest = loadNotebook(target)
        guard let added = cloneRows(rows, to: target) else { return false }
        if let at = at {
            dest.rows.insert(contentsOf: added, at: min(max(at, 0), dest.rows.count))
        } else {
            dest.rows.append(contentsOf: added)
        }
        saveNotebook(dest, id: target)
        return true
    }

    /// 把幾列頁面做成一份新的，檔案都放進 target 那一本；還沒插進去，插在哪裡由叫的人決定（搬到別本、貼上拷貝的頁）。
    /// 每一頁換新的編號；筆跡、圖片跟著複製；PDF 只取用到的那幾頁另存成一個小 PDF（不會把整本課本複製過去），
    /// 本來就在那一本裡的 PDF 直接用。ink：筆跡用這一份（拷貝那一刻的），沒給的照檔案。
    /// 有一樣沒存成功（空間滿）就整個不做、做到一半的收掉，回傳 nil
    static func cloneRows(_ rows: [PageRow], to target: UUID, ink: [UUID: PKDrawing] = [:]) -> [PageRow]? {
        finishPendingSaves()                                   // 還在排隊的先寫進檔案，才複製得到最新的
        let fm = FileManager.default
        var added: [PageRow] = []
        let targetDir = notebookDir(target)
        ensureDir(targetDir)
        var made: [URL] = []                                   // 這次做出來的檔案：中途失敗就收掉
        func giveUp(_ error: Error) -> [PageRow]? {
            for url in made { try? fm.removeItem(at: url) }
            reportWriteFailure(error)
            return nil
        }

        // PDF：每個來源檔只取用到的頁
        var needed: [String: Set<Int>] = [:]
        for row in rows {
            for page in row.pages {
                if let pdf = page.pdf { needed[pdf.file, default: []].insert(pdf.index) }
            }
        }
        var pdfMap: [String: (file: String, index: [Int: Int])] = [:]
        for (file, indexSet) in needed {
            if pdfOwner[file] == target, exists(targetDir.appendingPathComponent(file)) { continue }     // 本來就在這一本裡（v12.17.85）
            let indices = indexSet.sorted()
            let newName = "pdf-\(UUID().uuidString).pdf"
            let src = pdfURL(file)
            guard exists(src) else { continue }                // 原本就找不到這個 PDF：頁面照抄，不要因此不能搬
            let newURL = targetDir.appendingPathComponent(newName)
            if let document = PDFDocument(url: src) {
                let out = PDFDocument()
                var map: [Int: Int] = [:]
                for i in indices {
                    if let page = document.page(at: i)?.copy() as? PDFPage {
                        out.insert(page, at: out.pageCount)
                        map[i] = out.pageCount - 1
                    }
                }
                if out.pageCount == indices.count, out.write(to: newURL) {
                    pdfOwner[newName] = target
                    pdfMap[file] = (newName, map)
                    made.append(newURL)
                    continue
                }
                try? fm.removeItem(at: newURL)                 // 寫到一半的
            }
            // 取頁失敗：整個檔案複製過去，頁碼不變
            do { try fm.copyItem(at: src, to: newURL) } catch { return giveUp(error) }
            made.append(newURL)
            pdfOwner[newName] = target
            var same: [Int: Int] = [:]
            for i in indices { same[i] = i }
            pdfMap[file] = (newName, same)
        }

        var ids: [UUID: UUID] = [:]                            // 舊的頁 → 新的頁
        for page in rows.flatMap(\.pages) { ids[page.id] = UUID() }
        for original in rows {
            var row = original
            row.id = UUID()
            for p in row.pages.indices {
                let old = row.pages[p].id
                let new = ids[old] ?? UUID()
                row.pages[p].id = new
                pageOwner[new] = target                          // 先登記，筆跡、圖片才會放進目的地的資料夾
                // 跳到同一本的捷徑（v12.17.85）：一起過去的改指到新的那一頁，沒有一起過去的記下是哪一本，不然到了別本會找不到
                let home = pageOwner[old]
                func redirect(_ t: inout TextBox) {
                    guard var jump = t.jump, jump.notebook == nil || jump.notebook == home else { return }
                    if let moved = ids[jump.page] {
                        jump = PageJump(notebook: nil, page: moved, pin: jump.pin, frame: jump.frame)
                    } else if home != target {
                        jump.notebook = home
                    }
                    t.jump = jump
                }
                for t in (row.pages[p].texts ?? []).indices { redirect(&row.pages[p].texts![t]) }
                for i in (row.pages[p].images ?? []).indices { row.pages[p].images![i].eachPacked(text: redirect) }
                if let pdf = row.pages[p].pdf, let m = pdfMap[pdf.file], let ni = m.index[pdf.index] {
                    row.pages[p].pdf = PDFRef(file: m.file, index: ni)
                }
                made.append(drawingURL(new))
                made.append(BoardTiles.dir(new))
                if let drawing = ink[old] {
                    if !drawing.strokes.isEmpty {
                        let dst = drawingURL(new)
                        ensureDir(dst.deletingLastPathComponent())
                        do { try drawing.dataRepresentation().write(to: dst, options: .atomic) } catch { return giveUp(error) }
                    }
                } else if !copyDrawingFiles(from: old, to: new) {
                    return giveUp(CocoaError(.fileWriteUnknown))
                }
                for file in ImageBox.files(row.pages[p].images ?? []) {        // 收在小標籤裡的也要（v12.19.0）
                    let src = imagesDir(old).appendingPathComponent(file)
                    let folder = imagesDir(new)
                    ensureDir(folder)
                    let dst = folder.appendingPathComponent(file)
                    guard exists(src) && !exists(dst) else { continue }
                    do { try fm.copyItem(at: src, to: dst) } catch { return giveUp(error) }
                    made.append(dst)
                }
            }
            added.append(row)
        }
        return added
    }

    static func deleteNotebook(_ id: UUID) {
        finishPendingSaves()
        let notebook = loadNotebook(id)
        let folder = notebookDir(id).path + "/"
        let cards = Set(notebook.rows.flatMap(\.pages).flatMap { ImageBox.everything($0.images ?? []) }.compactMap { HTMLCard.parse($0.url)?.id })
        if !cards.isEmpty { Task { @MainActor in HTMLSweep.dropped(cards); HTMLSweep.soon() } }     // HTML 卡片的原始碼：別的地方沒在用就清掉（v12.17.81）
        saveLock.lock()
        pendingNotebooks[id] = nil
        // 沒存進去、還在等重試的也不要了，不然之後會把刪掉的資料夾又寫出來（v12.17.69）
        for (page, job) in pendingSaves where job.url.path.hasPrefix(folder) { pendingSaves[page] = nil }
        for (name, job) in pendingImages where job.url.path.hasPrefix(folder) { pendingImages[name] = nil }
        saveLock.unlock()
        for row in notebook.rows {
            for page in row.pages {
                try? FileManager.default.removeItem(at: legacyDrawingURL(page.id))
                if let pdf = page.pdf { try? FileManager.default.removeItem(at: dir.appendingPathComponent(pdf.file)) }
            }
        }
        try? FileManager.default.removeItem(at: legacyNotebookURL(id))
        try? FileManager.default.removeItem(at: notebookDir(id))
    }

    /// 改名或搬動後：把舊的資料夾搬到新的位置。搬不動回傳 false（v12.17.69；以前不吭聲，
    /// 首頁的清單卻已經指到新的位置，那一本打開就是空白的）
    @discardableResult
    static func moveDirectory(from old: URL, to new: URL) -> Bool {
        guard old.standardizedFileURL != new.standardizedFileURL else { return true }
        finishPendingSaves()                                   // 排隊中的存檔先寫進舊位置，再整個搬走
        guard exists(old) else { return true }                 // 還沒有東西可以搬（剛建好的空資料夾）
        let fm = FileManager.default
        ensureDir(new.deletingLastPathComponent())
        if exists(new) {
            // 那裡已經有同名的（以前沒刪乾淨的、使用者自己建的）：改個名字放旁邊，不蓋掉也不刪
            var k = 2
            var aside = new
            repeat {
                aside = new.deletingLastPathComponent().appendingPathComponent("\(new.lastPathComponent)（舊的 \(k)）", isDirectory: true)
                k += 1
            } while exists(aside)
            do { try fm.moveItem(at: new, to: aside) } catch {
                reportWriteFailure(error)
                return false
            }
        }
        do { try fm.moveItem(at: old, to: new) } catch {
            reportWriteFailure(error)
            return false
        }
        repath(from: old, to: new)
        return true
    }

    /// 還沒寫進檔案的（空間滿、在等重試）記的是舊的位置：跟著改成新的，不然會寫進重新冒出來的舊資料夾（v12.17.69）
    private static func repath(from old: URL, to new: URL) {
        let head = old.path + "/"
        func moved(_ url: URL) -> URL? {
            guard url.path.hasPrefix(head) else { return nil }
            return new.appendingPathComponent(String(url.path.dropFirst(head.count)))
        }
        saveLock.lock()
        for (id, job) in pendingSaves { if let url = moved(job.url) { pendingSaves[id]?.url = url } }
        for (id, job) in pendingNotebooks { if let url = moved(job.url) { pendingNotebooks[id]?.url = url } }
        for (name, job) in pendingImages { if let url = moved(job.url) { pendingImages[name]?.url = url } }
        saveLock.unlock()
    }

    // MARK: 舊版（全部檔案擺在一起）整理成新版

    static var needsMigration: Bool { exists(legacyLibraryURL) }

    /// 舊版擺在最外層的檔案
    static func isLegacyDataFile(_ name: String) -> Bool {
        if name.hasPrefix("notebook-") { return true }
        if name.hasPrefix("page-") { return true }
        return name.hasPrefix("pdf-")
    }

    /// 整理前先把舊檔案完整複製一份到 _App資料/整理前的備份
    static func migrate(_ library: LibraryData) -> LibraryData {
        let fm = FileManager.default
        let backup = systemDir.appendingPathComponent("整理前的備份", isDirectory: true)
        ensureDir(backup)
        let rootItems = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for item in rootItems {
            let name: String = item.lastPathComponent
            guard name == "library.json" || isLegacyDataFile(name) else { continue }
            let target = backup.appendingPathComponent(name)
            if !exists(target) { try? fm.copyItem(at: item, to: target) }
        }

        // 每個資料夾、筆記本取一個資料夾名稱
        var lib = library
        for i in lib.folders.indices where lib.folders[i].dirName == nil {
            lib.folders[i].dirName = uniqueDirName(lib.folders[i].name, parent: lib.folders[i].parentID,
                                                   excluding: lib.folders[i].id, in: lib)
        }
        for i in lib.notebooks.indices where lib.notebooks[i].dirName == nil {
            lib.notebooks[i].dirName = uniqueDirName(lib.notebooks[i].title, parent: lib.notebooks[i].folderID,
                                                     excluding: lib.notebooks[i].id, in: lib)
        }
        saveLibrary(lib)

        // 搬進各自的資料夾
        for f in lib.folders { ensureDir(folderPath(f.id)) }
        for m in lib.notebooks {
            let folder = notebookDir(m.id)
            ensureDir(folder)
            let oldJSON = legacyNotebookURL(m.id)
            if exists(oldJSON) && !exists(notebookURL(m.id)) { try? fm.moveItem(at: oldJSON, to: notebookURL(m.id)) }
            let notebook = loadNotebook(m.id)
            for row in notebook.rows {
                for page in row.pages {
                    let old = legacyDrawingURL(page.id)
                    let new = drawingURL(page.id)
                    if exists(old) && !exists(new) {
                        ensureDir(new.deletingLastPathComponent())
                        try? fm.moveItem(at: old, to: new)
                    }
                    if let pdf = page.pdf {
                        let oldPDF = dir.appendingPathComponent(pdf.file)
                        let newPDF = folder.appendingPathComponent(pdf.file)
                        if exists(oldPDF) && !exists(newPDF) { try? fm.moveItem(at: oldPDF, to: newPDF) }
                    }
                }
            }
        }

        // 剩下沒有用到的舊檔案收進 _App資料
        let leftovers = systemDir.appendingPathComponent("沒用到的舊檔案", isDirectory: true)
        let remaining = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for item in remaining {
            let name: String = item.lastPathComponent
            guard isLegacyDataFile(name) else { continue }
            ensureDir(leftovers)
            try? fm.moveItem(at: item, to: leftovers.appendingPathComponent(name))
        }
        try? fm.removeItem(at: legacyLibraryURL)          // 已經存到 _App資料/library.json
        return lib
    }

    // MARK: 資料位置

    /// 開 App 時：找回上次選的資料夾
    static func restoreDataFolder() {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return }
        _ = url.startAccessingSecurityScopedResource()          // 一直保持可以存取
        customDir = url
        if stale, let fresh = try? url.bookmarkData() {
            UserDefaults.standard.set(fresh, forKey: bookmarkKey)
        }
    }

    /// 這個資料夾裡有沒有筆記資料
    static func hasLibrary(at folder: URL) -> Bool {
        exists(folder.appendingPathComponent(systemFolderName).appendingPathComponent("library.json"))
            || exists(folder.appendingPathComponent("library.json"))
    }

    /// 把一個資料夾裡的東西整個複製到另一個資料夾（同名的會被取代）
    static func copyAll(from source: URL, to target: URL) -> Bool {
        finishPendingSaves()
        let fm = FileManager.default
        var ok = true
        // 讀不到來源（資料夾不見了、沒有權限）：以前當成「沒有東西要複製」＝成功，換過去就變成空的（v12.17.69）
        guard let items = try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) else { return false }
        for item in items {
            let dest = target.appendingPathComponent(item.lastPathComponent)
            // v12.17.69：先複製到旁邊，好了才換掉舊的（以前先刪再複製，空間滿的話兩份都沒有）
            let temp = target.appendingPathComponent("." + UUID().uuidString)
            do {
                try fm.copyItem(at: item, to: temp)
                if exists(dest) { try fm.removeItem(at: dest) }
                try fm.moveItem(at: temp, to: dest)
            } catch {
                ok = false
                try? fm.removeItem(at: temp)
                reportWriteFailure(error)
            }
        }
        return ok
    }

    /// 改用某個資料夾（nil：改回 App 自己的資料夾）
    static func useFolder(_ folder: URL?) {
        finishPendingSaves()                                   // 換資料夾前，排隊中的存檔先寫進舊的
        if let folder = folder {
            _ = folder.startAccessingSecurityScopedResource()
            customDir = folder
            if let data = try? folder.bookmarkData() {
                UserDefaults.standard.set(data, forKey: bookmarkKey)
            }
        } else {
            customDir = nil
            UserDefaults.standard.removeObject(forKey: bookmarkKey)
        }
        pageOwner.removeAll()
        pdfOwner.removeAll()
        settingsSaved = nil
        BoardTiles.resetMemory()                                // 分區儲存記在記憶體裡的指紋（v12.11.0）
    }
}
