import SwiftUI
import UIKit
import Network
import UniformTypeIdentifiers

// Backup.swift（v12.17.10，使用者：希望這些東西能備份到我的 Google 雲端）
// ・每次都是整份：全部的筆記本、白板、手寫、圖片、PDF、設定（v12.17.71：畫面上以前只寫「只留最近 7 份」，會看成只備份最近幾本）。
// 不在 App 裡登入 Google：使用者在「檔案」App 的 Google 雲端硬碟（或任何位置）選一個資料夾，
// App 把整個資料夾（我的 iPad／筆記軟體）壓成一個 zip 放進去，Google 雲端硬碟 App 會自己上傳。
// ・每天自動一次（打開 App 20 秒後，離上次超過 24 小時才做）；也可以按「立即備份」。
// ・自動備份沒成功，隔 6 小時才再試（v12.17.85）：以前每次回到 App 都重新壓一整份，一直失敗的時候就一直在壓、iPad 很燙。
// ・那個資料夾留最近 7 次的整份（只動自己做的「筆記軟體備份-…zip」，別的檔案不碰）。
// ・自動備份只在 Wi-Fi 上做：使用者常用手機熱點，整份傳上去會用掉很多流量（v12.17.71）。
// ・壓縮要先在 iPad 上暫存一份 zip：剩餘空間不夠就不做、跳說明（使用者的 iPad 空間很緊）。
// ・也可以「匯出一份…」用分享選單存到任何地方（Google 雲端硬碟 App 不能選資料夾時的備案）。

@MainActor
final class BackupManager: ObservableObject {
    static let shared = BackupManager()

    private let bookmarkKey = "backupFolderBookmark"
    private let autoKey = "backupAuto"
    private let lastKey = "backupLastDate"
    private let lastInfoKey = "backupLastInfo"
    private let bytesKey = "backupLastBytes"
    private let toldKey = "backupFailTold"
    private let nextKey = "backupNextTry"
    nonisolated static let keep = 7
    nonisolated static let prefix = "筆記軟體備份-"

    @Published var folderName: String?
    @Published var auto: Bool {
        didSet { UserDefaults.standard.set(auto, forKey: autoKey) }
    }
    @Published var running = false
    @Published var status = ""
    @Published var lastInfo: String

    private init() {
        auto = UserDefaults.standard.object(forKey: autoKey) as? Bool ?? true
        lastInfo = UserDefaults.standard.string(forKey: lastInfoKey) ?? ""
        folderName = resolveFolder()?.lastPathComponent
    }

    /// 上一次壓好的 zip 多大（下次自動備份前先估放不放得下雲端，不用白壓一次）
    var lastBytes: Int64 {
        get { Int64(UserDefaults.standard.integer(forKey: bytesKey)) }
        set { UserDefaults.standard.set(Int(newValue), forKey: bytesKey) }
    }

    var lastDate: Date? { UserDefaults.standard.object(forKey: lastKey) as? Date }

    /// 自動備份最早什麼時候再試（v12.17.85）。開始做就先記 1 小時後（做到一半被關掉的話），沒成功改成 6 小時後
    private(set) var nextTry: Date? {
        get { UserDefaults.standard.object(forKey: nextKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: nextKey) }
    }

    /// 現在要不要自動備份：離上次成功超過 24 小時、而且不是剛剛才失敗
    func due(_ now: Date = Date()) -> Bool {
        if let last = lastDate, now.timeIntervalSince(last) < 24 * 3600 { return false }
        if let next = nextTry, now < next, next.timeIntervalSince(now) < 7 * 3600 { return false }   // 時間被往回調過的不管
        return true
    }

    /// /perf 看的：上次什麼時候、多大、下次最早什麼時候試
    var tryText: String {
        "上次 \(lastInfo.isEmpty ? "沒有" : lastInfo)；狀況「\(status)」" + (nextTry.map { "；最早 \($0.formatted(date: .numeric, time: .shortened)) 再試" } ?? "")
    }

    // MARK: 資料夾

    func resolveFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        if stale {
            let ok = url.startAccessingSecurityScopedResource()
            if let fresh = try? url.bookmarkData() { UserDefaults.standard.set(fresh, forKey: bookmarkKey) }
            if ok { url.stopAccessingSecurityScopedResource() }
        }
        return url
    }

    /// 「選擇資料夾」選好了
    func chooseFolder(_ url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try url.bookmarkData()
            UserDefaults.standard.set(data, forKey: bookmarkKey)
            folderName = url.lastPathComponent
            status = "已選好：之後備份會放進「\(url.lastPathComponent)」"
        } catch {
            status = "記不住這個資料夾（\(error.localizedDescription)）。可以改用「匯出一份…」"
        }
    }

    func clearFolder() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        folderName = nil
        status = ""
    }

    // MARK: 備份

    /// App 打開後：開著自動備份、選過資料夾、離上次超過 24 小時 → 20 秒後做一次
    func scheduleAutoBackup() {
        guard auto, folderName != nil || GoogleDrive.shared.connected else { return }
        guard due() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self = self, UIApplication.shared.applicationState == .active, self.due(), !self.running else { return }
            if PowerLog.hot {
                self.status = "iPad 現在很熱，等涼一點再自動備份。想現在就做可以按「立即備份」"
                return
            }
            Task { @MainActor in
                if GoogleDrive.shared.connected, await Self.onMobileData() {
                    self.status = "現在是手機的網路（熱點），等連到 Wi-Fi 再自動備份。想現在就傳可以按「立即備份」"
                    return
                }
                // 雲端明顯放不下：不用先壓一份（壓一次要好幾分鐘，還要 iPad 的空間）
                if GoogleDrive.shared.connected, self.lastBytes > 0 {
                    let source = Store.dir
                    let now = await Task.detached(priority: .utility) { Self.folderSize(source) }.value
                    if let problem = await GoogleDrive.shared.spaceProblem(for: min(self.lastBytes, now)) {
                        self.driveFailed(problem.message, automatic: true, noSpace: true)
                        return
                    }
                }
                self.nextTry = Date().addingTimeInterval(3600)
                self.backupNow(automatic: true)
            }
        }
    }

    /// 現在用的是手機熱點、行動網路，或開了低數據模式
    nonisolated static func onMobileData() async -> Bool {
        for await path in NWPathMonitor() { return path.isExpensive || path.isConstrained }
        return false
    }

    /// 這一份裡有幾本（畫面上寫給使用者看）
    private var countText: String {
        let n = Store.libraryCache.notebooks.filter { $0.deletedAt == nil && $0.draftOf == nil }.count
        return "整份（\(n) 本）"
    }

    func backupNow(automatic: Bool = false, toFolder: Bool = false) {
        guard !running else { return }
        Store.backupSettings()                           // 筆盒、模板、語音詞庫這些設定也要是最新的（v12.17.71）
        // v12.17.11：連上 Google 雲端硬碟就直接傳上去（「檔案」資料夾是備案）
        if GoogleDrive.shared.connected, !toFolder {
            guard GoogleDrive.shared.progress == nil else { return }
            running = true
            status = "正在壓縮…"
            let source = Store.dir                       // 正在存的由 makeZip 在背景先存完（v12.17.69：不在這裡等，畫面會停住）
            let hold = BackgroundHold("備份")            // 壓到一半切到別的 App：跟系統多要一點時間
            Task.detached(priority: .utility) {
                let result = Self.makeZip(source: source)
                await BackupManager.shared.driveZipReady(result, automatic: automatic)
                await hold.end()
            }
            return
        }
        guard let folder = resolveFolder() else {
            status = "還沒選備份的資料夾"
            return
        }
        running = true
        status = "正在壓縮…"
        let source = Store.dir
        let hold = BackgroundHold("備份")                // v12.17.69：時間到了會自己還給系統（以前沒還，App 會被系統關掉）
        Task.detached(priority: .utility) {
            let result = Self.makeBackup(source: source, folder: folder)
            await MainActor.run {
                let manager = BackupManager.shared
                manager.running = false
                switch result {
                case .success(let info):
                    let now = Date()
                    UserDefaults.standard.set(now, forKey: manager.lastKey)
                    let f = DateFormatter()
                    f.dateFormat = "M/d HH:mm"
                    manager.lastInfo = "\(f.string(from: now))　\(manager.countText)\(info)"
                    UserDefaults.standard.set(manager.lastInfo, forKey: manager.lastInfoKey)
                    manager.status = automatic ? "今天的自動備份完成" : "備份完成"
                    PetCenter.shared.cheer("備份好了")
                case .failure(let message):
                    manager.driveFailed(message, automatic: automatic, noSpace: false)
                }
                hold.end()
            }
        }
    }

    private(set) var driveAutomatic = false

    func driveZipReady(_ result: Result<URL, BackupError>, automatic: Bool) async {
        switch result {
        case .success(let zip):
            status = "正在連 Google 雲端硬碟…"
            driveAutomatic = automatic
            do {
                try await GoogleDrive.shared.upload(zip: zip, wifiOnly: automatic)
                running = false
                status = "上傳中…（App 到背景也會繼續傳）"
            } catch {
                try? FileManager.default.removeItem(at: zip)
                running = false
                let e = error as? DriveError
                driveFailed(e?.message ?? error.localizedDescription, automatic: automatic, noSpace: e?.noSpace == true)
            }
        case .failure(let e):
            running = false
            driveFailed(e.message, automatic: automatic, noSpace: false)
        }
    }

    func driveUploadFinished(ok: Bool, info: String, noSpace: Bool) {
        if ok {
            let now = Date()
            UserDefaults.standard.set(now, forKey: lastKey)
            let f = DateFormatter()
            f.dateFormat = "M/d HH:mm"
            lastInfo = "\(f.string(from: now))　\(countText)\(info)"
            UserDefaults.standard.set(lastInfo, forKey: lastInfoKey)
            status = driveAutomatic ? "今天的自動備份完成" : "備份完成"
            PetCenter.shared.cheer("備份好了")
        } else {
            driveFailed(info, automatic: driveAutomatic, noSpace: noSpace)
        }
    }

    /// 備份沒有成功。雲端空間不夠一定跳提示；自動備份的同一種問題一天只跳一次；隔 6 小時才再自動試一次（v12.17.85）
    func driveFailed(_ message: String, automatic: Bool, noSpace: Bool) {
        status = message
        if automatic { nextTry = Date().addingTimeInterval(6 * 3600) }
        guard shouldTell(automatic: automatic, noSpace: noSpace) else { return }
        PetCenter.shared.trouble(noSpace ? "雲端空間不夠，這次沒有備份" : "備份沒有成功")
        guard automatic || noSpace else { return }
        let title = noSpace ? "Google 雲端硬碟空間不夠" : "自動備份沒有成功"
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        if noSpace, let url = URL(string: "https://one.google.com/storage") {
            alert.addAction(UIAlertAction(title: "看空間用在哪裡", style: .default) { _ in UIApplication.shared.open(url) })
        }
        alert.addAction(UIAlertAction(title: "好", style: .cancel))
        Presenter.present(alert)
    }

    /// 影片沒有傳上去（v12.17.80）：筆記的備份是好的，分開說；自動的一天說一次
    func movieFailed(_ message: String, automatic: Bool, noSpace: Bool) {
        status = message
        let key = "movieFailTold", day = ActivityLog.dayKey(Date())
        if automatic, UserDefaults.standard.string(forKey: key) == day { return }
        UserDefaults.standard.set(day, forKey: key)
        MovieImporter.say(noSpace ? "雲端空間不夠放影片" : "影片沒有備份到", message)
    }

    /// 自己按的一定說；自動的一天說一次
    func shouldTell(automatic: Bool, noSpace: Bool) -> Bool {
        guard automatic else { return true }
        let key = ActivityLog.dayKey(Date()) + (noSpace ? "/雲端空間" : "/其他")
        guard UserDefaults.standard.string(forKey: toldKey) != key else { return false }
        UserDefaults.standard.set(key, forKey: toldKey)
        return true
    }

    /// 自動測試：當作今天還沒說過
    func testForgetTold() { UserDefaults.standard.removeObject(forKey: toldKey) }

    /// 自動測試：沒成功之後什麼時候才會再試（原本的設定做完放回去）
    func testRetry() -> [String] {
        let keys = [lastKey, nextKey, toldKey], old = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (k, v) in zip(keys, old) { UserDefaults.standard.set(v, forKey: k) } }
        let now = Date()
        func at(_ hours: Double) -> String { due(now.addingTimeInterval(hours * 3600)) ? "會" : "不會" }
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        var out = ["從來沒備份過：\(at(0))（應該會）"]
        _ = shouldTell(automatic: true, noSpace: false)        // 今天說過了，不要真的跳視窗
        driveFailed("測試：連不上", automatic: true, noSpace: false)
        out.append("剛失敗：\(at(0.01))、5 小時後 \(at(5))、6.1 小時後 \(at(6.1))（應該不會、不會、會）")
        nextTry = now.addingTimeInterval(3600)
        out.append("做到一半被關掉：半小時後 \(at(0.5))、1.1 小時後 \(at(1.1))（應該不會、會）")
        UserDefaults.standard.set(now, forKey: lastKey)
        out.append("成功之後：23 小時後 \(at(23))、25 小時後 \(at(25))（應該不會、會）")
        return out
    }

    enum Outcome: Sendable {
        case success(String)
        case failure(String)
    }

    /// 整個資料夾的大小（位元組）
    nonisolated static func folderSize(_ url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in e {
            let v = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
        }
        return total
    }

    nonisolated static func sizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    nonisolated static func fileName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmm"
        return prefix + f.string(from: Date()) + ".zip"
    }

    /// 壓成 zip（系統的檔案協調器，「準備上傳」就會給一個 zip），回傳暫存的 zip 位置
    nonisolated static func makeZip(source: URL) -> Result<URL, BackupError> { PowerLog.job("備份壓縮") { zipAll(source: source) } }

    nonisolated private static func zipAll(source: URL) -> Result<URL, BackupError> {
        Store.finishPendingSaves()                             // 排隊中的存檔先寫進去（v12.17.46）
        // 先看空間：zip 最多跟原本差不多大，再多留 300 MB
        let size = folderSize(source)
        let free = (try? source.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        if free > 0, free < size + 300_000_000 {
            return .failure(BackupError("iPad 剩餘空間不夠暫存備份（要約 \(sizeText(size + 300_000_000))，剩 \(sizeText(free))）。先清一點空間再備份"))
        }
        let ok = source.startAccessingSecurityScopedResource()
        defer { if ok { source.stopAccessingSecurityScopedResource() } }
        var made: URL?
        var copyError: Error?
        var coordError: NSError?
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(fileName())
        try? FileManager.default.removeItem(at: temp)
        // v12.17.84：先照一份不會再變的再壓（以前壓到一半剛好在存檔，系統就整個放棄：「無法打開檔案「修改紀錄.json」」）
        var still = source, box: URL?
        do {
            if let copy = try BackupSnapshot.take(source, temp: FileManager.default.temporaryDirectory) {
                still = copy
                box = copy.deletingLastPathComponent()
            }
        } catch {
            let p = error as? BackupSnapshot.Problem
            return .failure(BackupError("有檔案讀不出來，這次沒有備份：\(p.map { "「\($0.file)」\($0.why)" } ?? error.localizedDescription)"))
        }
        defer { if let box { try? FileManager.default.removeItem(at: box) } }
        NSFileCoordinator().coordinate(readingItemAt: still, options: [.forUploading], error: &coordError) { zip in
            do {
                try FileManager.default.moveItem(at: zip, to: temp)   // 這個 zip 離開這裡就會被刪掉：先搬走
                made = temp
            } catch {
                do {
                    try FileManager.default.copyItem(at: zip, to: temp)
                    made = temp
                } catch let e {
                    copyError = e
                }
            }
        }
        if let made = made { return .success(made) }
        let why = coordError?.localizedDescription ?? copyError?.localizedDescription ?? "不知道的原因"
        return .failure(BackupError("壓縮失敗：\(why)"))
    }

    struct BackupError: Error, Sendable {
        let message: String
        init(_ m: String) { message = m }
    }

    /// 壓縮 → 搬進選的資料夾 → 資料夾裡只留最近 7 份
    nonisolated static func makeBackup(source: URL, folder: URL) -> Outcome {
        let zip: URL
        switch makeZip(source: source) {
        case .success(let u): zip = u
        case .failure(let e): return .failure(e.message)
        }
        defer { try? FileManager.default.removeItem(at: zip) }
        let zipSize = (try? zip.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
        let ok = folder.startAccessingSecurityScopedResource()
        defer { if ok { folder.stopAccessingSecurityScopedResource() } }
        let target = folder.appendingPathComponent(zip.lastPathComponent)
        var coordError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: target, options: [.forReplacing], error: &coordError) { dest in
            do {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.copyItem(at: zip, to: dest)
            } catch {
                writeError = error
            }
        }
        if let e: Error = writeError ?? (coordError as Error?) {
            return .failure("放不進備份的資料夾：\(e.localizedDescription)。可以重新選資料夾，或用「匯出一份…」")
        }
        // 只留最近 7 份（只看自己做的備份檔）
        if let list = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let mine = list.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "zip" }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
            for old in mine.dropFirst(keep) {
                NSFileCoordinator().coordinate(writingItemAt: old, options: [.forDeleting], error: nil) { url in
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
        let clips = MovieCloud.copyOut(to: folder)             // 影片一部只抄一次（v12.17.80）
        let more = (clips.made > 0 ? "，新放了 \(clips.made) 部影片" : "") + (clips.why.map { "。有影片沒放進去：\($0)" } ?? "")
        return .success("\(sizeText(zipSize))，放在「\(folder.lastPathComponent)」\(more)")
    }

    /// 「匯出一份…」：壓好之後用分享選單（可以選「儲存到檔案」→ Google 雲端硬碟，或 Google 雲端硬碟 App）
    func exportOnce() {
        guard !running else { return }
        Store.backupSettings()
        running = true
        status = "正在壓縮…"
        let source = Store.dir
        Task.detached(priority: .userInitiated) {
            let result = Self.makeZip(source: source)
            await MainActor.run {
                let manager = BackupManager.shared
                manager.running = false
                switch result {
                case .success(let zip):
                    manager.status = ""
                    let share = UIActivityViewController(activityItems: [zip], applicationActivities: nil)
                    share.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: zip) }
                    if let pop = share.popoverPresentationController,
                       let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
                       let view = scene.windows.first?.rootViewController?.view {
                        pop.sourceView = view
                        pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
                        pop.permittedArrowDirections = []
                    }
                    Presenter.present(share)
                case .failure(let e):
                    manager.status = e.message
                }
            }
        }
    }
}

/// 設定裡的「備份」
struct BackupSection: View {
    /// 放回來之後「打開看看」：把設定收起來（v12.17.75）
    var close: () -> Void = {}
    @ObservedObject private var backup = BackupManager.shared
    @ObservedObject private var drive = GoogleDrive.shared
    @State private var picking = false

    var body: some View {
        GoogleDriveSection()
        Section {
            NavigationLink {
                RestorePage(close: close)
            } label: {
                Label("從備份還原…", systemImage: "clock.arrow.circlepath")
            }
        } footer: {
            Text("只拿回其中一本，或整份換回那一天的樣子。只拿回一本會放成新的一本，現在的不會被蓋掉；整份換回去時，現在的也會整份留著，可以再換回來。")
        }
        Section {
            Button {
                picking = true
            } label: {
                HStack {
                    Label("備份到的資料夾", systemImage: "externaldrive.badge.icloud")
                    Spacer()
                    Text(backup.folderName ?? "還沒選").foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if backup.folderName != nil, !drive.connected {
                Toggle("每天自動備份一次", isOn: $backup.auto)
                Button {
                    backup.backupNow(toFolder: true)
                } label: {
                    HStack {
                        Label("立即備份到這個資料夾", systemImage: "arrow.up.doc")
                        if backup.running { Spacer(); ProgressView() }
                    }
                }
                .disabled(backup.running)
            }
            Button {
                backup.exportOnce()
            } label: {
                Label("匯出一份…（分享選單）", systemImage: "square.and.arrow.up")
            }
            .disabled(backup.running)
            if !backup.lastInfo.isEmpty {
                HStack {
                    Text("上次備份")
                    Spacer()
                    Text(backup.lastInfo).foregroundStyle(.secondary).font(.footnote).multilineTextAlignment(.trailing)
                }
            }
            if !backup.status.isEmpty {
                Text(backup.status).font(.footnote).foregroundStyle(.secondary)
            }
            if backup.folderName != nil {
                Button("不要備份到這個資料夾", role: .destructive) { backup.clearFolder() }
            }
        } header: {
            Text(drive.connected ? "備案：放進「檔案」裡的資料夾（已連上 Google 時不用）" : "備案：放進「檔案」裡的資料夾")
        } footer: {
            Text("在「檔案」選 Google 雲端硬碟裡的一個資料夾（要先裝 Google 雲端硬碟 App，並在「檔案」的位置打開它）。每次都是整份：全部的筆記本、白板、手寫、圖片、PDF 和設定壓成一個 zip 放進去，Google 雲端硬碟會自己上傳。最近 \(BackupManager.keep) 次的整份都會留著，再舊的才刪。放進筆記的影片另外放在裡面的「影片」資料夾，一部只放一次。\n\n「匯出一份」不包含影片的檔案（太大），影片在「設定 → 影片」看。")
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType.folder]) { result in
            if case .success(let url) = result { backup.chooseFolder(url) }
        }
    }
}
