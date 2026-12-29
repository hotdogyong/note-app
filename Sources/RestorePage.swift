import SwiftUI
import UIKit
import UniformTypeIdentifiers

// RestorePage.swift（v12.17.75）：設定 → 備份 → 從備份還原。
// 先選是哪一天的（雲端、備份的資料夾、自己選一個 zip）→ 看裡面有哪幾本 → 拿回一本，或整份換回去。

@MainActor
final class RestoreManager: ObservableObject {
    static let shared = RestoreManager()

    struct Busy: Equatable {
        var text: String
        var progress: Double?
    }
    struct Local: Identifiable, Hashable, Sendable {
        var id: String { url.lastPathComponent }
        let url: URL
        let size: Int64
    }
    struct Kept: Identifiable, Hashable, Sendable {
        var id: String { name }
        let name: String
        let size: Int64
        var label: String { BackupReader.dates(String(name.dropLast(2))).label }     // 名字最後面是秒
    }

    @Published var cloud: [GoogleDrive.CloudFile]?
    @Published var cloudProblem: String?
    @Published var local: [Local] = []
    @Published var kept: [Kept] = []
    @Published var opened: BackupReader?
    @Published var busy: Busy? {
        didSet { if (busy == nil) != (oldValue == nil) { UIApplication.shared.isIdleTimerDisabled = busy != nil } }   // 做到一半不要自己鎖螢幕
    }
    @Published var made: [UUID: NotebookMeta] = [:]          // 這一次放回來的（備份裡的編號 → 新的那一本）
    private var job: Task<Void, Never>?

    // MARK: 有哪些備份

    var testing = false                                      // 自動測試：清單是假的，不要去問雲端

    func refresh() async {
        guard !testing else { return }
        let folder = BackupManager.shared.resolveFolder()
        async let near = Self.list(folder)
        async let old = Self.keptList()
        if GoogleDrive.shared.connected {
            do {
                cloud = try await GoogleDrive.shared.restorable()
                cloudProblem = nil
            } catch {
                cloudProblem = Self.words(error)
            }
        } else {
            cloud = nil
        }
        local = await near
        kept = await old
    }

    nonisolated private static func list(_ folder: URL?) async -> [Local] {
        guard let folder = folder else { return [] }
        let ok = folder.startAccessingSecurityScopedResource()
        defer { if ok { folder.stopAccessingSecurityScopedResource() } }
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix(BackupManager.prefix) && $0.pathExtension == "zip" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .map { Local(url: $0, size: Int64((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)) }
    }

    nonisolated private static func keptList() async -> [Kept] {
        let home = RestoreLaunch.home
        return RestoreSwap.kept(home).map { Kept(name: $0, size: BackupManager.folderSize(home.appendingPathComponent($0))) }
    }

    nonisolated static func words(_ error: Error) -> String {
        switch error {
        case let e as ZipProblem: return e.message
        case let e as RestoreProblem: return e.message
        case let e as DownloadProblem: return e.message
        case let e as DriveError: return e.message
        case is CancellationError: return ""
        default: return error.localizedDescription
        }
    }

    // MARK: 做事

    /// 一次只做一件；失敗跳說明，按取消就安靜地停
    private func start(_ text: String, _ title: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard busy == nil else { return }
        busy = Busy(text: text)
        let hold = BackgroundHold("還原")
        job = Task { @MainActor in
            do { try await work() } catch {
                let why = Self.words(error)
                if !why.isEmpty, !Task.isCancelled { Self.say(title, why) }
            }
            busy = nil
            job = nil
            hold.end()
        }
    }

    func cancel() { job?.cancel() }

    static func say(_ title: String, _ message: String, _ more: [UIAlertAction] = []) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        for a in more { alert.addAction(a) }
        alert.addAction(UIAlertAction(title: "好", style: .cancel))
        Presenter.present(alert)
    }

    /// 進度：最多一秒更新十次
    private func meter() -> @Sendable (Double) -> Void {
        let last = LockedMap<Int, Double>()
        return { p in
            let now = Date.timeIntervalSinceReferenceDate
            guard p >= 1 || now - (last[0] ?? 0) > 0.1 else { return }
            last[0] = now
            Task { @MainActor in if RestoreManager.shared.busy != nil { RestoreManager.shared.busy?.progress = p } }
        }
    }

    /// 在背景做；按了取消，裡面的 Task.checkCancellation 會停
    private func away<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let t = Task.detached(priority: .userInitiated) { try work() }
        return try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
    }

    nonisolated private static func room(for size: Int64, _ what: String) throws {
        let need = size + 300_000_000
        if let free = Store.freeSpace(), free < need {
            throw RestoreProblem(message: "iPad 的空間不夠\(what)：要 \(BackupManager.sizeText(need))，現在剩 \(BackupManager.sizeText(free))。先清一點空間再試，筆記都沒有動。")
        }
    }

    private static var zipURL: URL { RestoreLaunch.work.appendingPathComponent("備份.zip") }

    func open(_ file: GoogleDrive.CloudFile) {
        start("下載 \(BackupReader.dates(file.name).label) 的備份…", "沒有下載成功") { [self] in
            try Self.room(for: file.size, "下載這一份")
            closeBackup()
            let to = Self.zipURL
            do { try await GoogleDrive.shared.download(file, to: to, progress: meter()) } catch {
                try? FileManager.default.removeItem(at: to)
                throw error
            }
            try await look(to, file.name)
        }
    }

    /// 備份資料夾裡的、自己選的 zip：先抄一份到自己這邊（在別的 App 的雲端裡的話，系統這時候才真的下載）
    func open(_ url: URL, folder: URL? = nil) {
        start("讀「\(url.lastPathComponent)」…", "打不開這個檔案") { [self] in
            closeBackup()
            let to = Self.zipURL
            try await away {
                let ok = (folder ?? url).startAccessingSecurityScopedResource()
                defer { if ok { (folder ?? url).stopAccessingSecurityScopedResource() } }
                try? FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                var outer: NSError?
                var inner: Error?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &outer) { real in
                    do {
                        let size = Int64((try? real.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                        try Self.room(for: size, "打開這一份")
                        try FileManager.default.copyItem(at: real, to: to)
                    } catch { inner = error }
                }
                if let e: Error = inner ?? outer { throw e }
            }
            try await look(to, url.lastPathComponent)
        }
    }

    private func look(_ url: URL, _ name: String) async throws {
        busy = Busy(text: "看裡面有哪幾本…")
        do { opened = try await away { try BackupReader(url, name: name) } } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// 看完了：下載下來的那一份不留（佔空間）
    func closeBackup() {
        opened = nil
        made = [:]
        let work = RestoreLaunch.work
        try? FileManager.default.removeItem(at: work)
    }

    // MARK: 拿回一本

    func bringBack(_ book: BackupReader.Book, library: LibraryModel, open: @escaping (NotebookMeta) -> Void = { _ in }) {
        guard let backup = opened else { return }
        start("放回「\(book.title)」…", "沒有放回來") { [self] in
            guard let meta = try await bring(book.id, backup, library) else { return }
            made[book.id] = meta
            PetCenter.shared.cheer("找回來了")
            let place = library.folder(meta.folderID ?? UUID()).map { "「\($0.name)」裡" } ?? "首頁最前面"
            Self.say("放回來了", "「\(meta.title)」在\(place)。現在的那一本沒有動。",
                     [UIAlertAction(title: "打開看看", style: .default) { _ in open(meta) }])
        }
    }

    /// 解到旁邊 → 全部好了才搬到位；有一本搬不過去就整批不要
    func bring(_ id: UUID, _ backup: BackupReader, _ library: LibraryModel) async throws -> NotebookMeta? {
        let now = library.library
        let work = RestoreLaunch.work.appendingPathComponent("一本", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }          // 失敗、取消也要清掉解到一半的
        let report = meter()
        let got = try await away {
            try? FileManager.default.removeItem(at: work)
            try Self.room(for: backup.size(of: backup.together(id, now: now)), "放回這一本")
            return try backup.unpack(id, now: now, to: work, progress: report)
        }
        var placed: [NotebookMeta] = []
        do {
            for ready in got.books { placed.append(try library.adopt(ready.meta, from: ready.dir, onHome: ready.main)) }
        } catch {
            for m in placed { library.deleteNotebook(m.id) }        // 剛剛自己放的，不是使用者的
            throw RestoreProblem(message: "檔案搬不到位（\(error.localizedDescription)）。現在的筆記沒有動")
        }
        for x in got.extras {
            let to = Store.systemDir.appendingPathComponent(x.to)
            HTMLSweep.keep(to.deletingPathExtension().lastPathComponent)
            guard !Store.exists(to) else { continue }
            Store.ensureDir(to.deletingLastPathComponent())
            try? FileManager.default.moveItem(at: x.from, to: to)     // 只是封面、HTML 卡片的原始碼，沒有也打得開
        }
        return zip(got.books, placed).first { $0.0.main }?.1
    }

    // MARK: 整份換回去

    func replaceAll() {
        guard let backup = opened else { return }
        guard Store.customDir == nil else {
            Self.say("現在不能整份換", "筆記放在你另外選的資料夾，整份換回去只支援放在「我的 iPad／Notee」的時候。可以一本一本放回來。")
            return
        }
        start("解開並核對每一個檔案…", "沒有換") { [self] in
            let home = RestoreLaunch.home, report = meter()
            try await away {
                try Self.prepareHome(home)
                try Self.room(for: backup.total, "整份還原")
                try backup.unpackAll(home: home, progress: report)
            }
            askSwap(RestoreSwap.readyName, title: "準備好了",
                    message: "\(backup.files) 個檔案都核對過，沒有壞。\n\n按「關掉並換上去」之後 Notee 會自己關掉，再點開就是 \(backup.label) 的樣子。現在的筆記會整份留著，可以再換回來。") {
                try? FileManager.default.removeItem(at: home.appendingPathComponent(RestoreSwap.readyName))
            }
        }
    }

    /// 這個資料夾不要跟著 iPad 的 iCloud 備份走（使用者的 iCloud 滿了）
    nonisolated static func prepareHome(_ url: URL) throws {
        var home = url
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? home.setResourceValues(v)
    }

    /// 最後問一次；按了才記下「下次打開要換」，馬上關掉 App（不會隔幾天才突然換掉）
    func askSwap(_ name: String, title: String, message: String, no: @escaping () -> Void = {}) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "關掉並換上去", style: .default) { _ in
            do {
                try Self.schedule(name)
                exit(0)
            } catch {
                RestoreSwap.cancel(home: RestoreLaunch.home)
                Self.say("沒有換", "\(error.localizedDescription)。筆記都沒有動。")
            }
        })
        alert.addAction(UIAlertAction(title: "先不要", style: .cancel) { _ in no() })
        Presenter.present(alert)
    }

    static func schedule(_ name: String) throws {
        Store.backupSettings()                                       // 現在的設定、排隊中的存檔都先寫完，留著的那一份才完整
        Store.finishPendingSaves()
        try RestoreSwap.schedule(name, home: RestoreLaunch.home)
        UserDefaults.standard.synchronize()
    }

    func swapBack(_ k: Kept) {
        askSwap(k.name, title: "換回這一份？", message: "Notee 會自己關掉，再點開就是 \(k.label) 換掉之前的樣子。現在的也會整份留著。")
    }

    func delete(_ k: Kept) {
        let alert = UIAlertController(title: "刪掉這一份？", message: "\(k.label) 換掉之前的整份筆記（\(BackupManager.sizeText(k.size))）會永久刪掉，沒辦法復原。現在的筆記不受影響。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "刪掉", style: .destructive) { [self] _ in
            start("刪掉…", "刪不掉") { [self] in
                let url = RestoreLaunch.home.appendingPathComponent(k.name)
                try await away { try FileManager.default.removeItem(at: url) }
                kept.removeAll { $0 == k }
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        Presenter.present(alert)
    }
}

/// 第一頁：選哪一天的
struct RestorePage: View {
    var close: () -> Void = {}
    @ObservedObject private var restore = RestoreManager.shared
    @ObservedObject private var drive = GoogleDrive.shared
    @State private var picking = false
    @State private var askMobile: GoogleDrive.CloudFile?

    var body: some View {
        Form {
            Section {
                if !drive.connected, restore.cloud == nil {
                    Text("還沒登入 Google。回上一頁按「用 Google 帳號登入」，之前放上去的備份就會列在這裡。").foregroundStyle(.secondary)
                } else if let list = restore.cloud {
                    if list.isEmpty { Text("雲端上還沒有備份").foregroundStyle(.secondary) }
                    if !list.isEmpty { days(list.map { f in (f.id, f.name, f.size, { ask(f) }) }, "icloud.and.arrow.down") }
                } else if let why = restore.cloudProblem {
                    Text(why).foregroundStyle(.secondary)
                    Button("再試一次") { Task { await restore.refresh() } }
                } else {
                    HStack { ProgressView(); Text("看雲端上有哪些…").foregroundStyle(.secondary) }
                }
            } header: {
                Text("Google 雲端硬碟上的")
            } footer: {
                Text("點一天的，會先下載下來看裡面有哪幾本，還不會動到現在的筆記。")
            }
            if !restore.local.isEmpty {
                Section("備份資料夾「\(BackupManager.shared.folderName ?? "")」裡的") {
                    days(restore.local.map { f in (f.id, f.id, f.size, { restore.open(f.url, folder: BackupManager.shared.resolveFolder()) }) }, "folder")
                }
            }
            Section {
                Button { picking = true } label: { Label("自己選一個備份檔（zip）…", systemImage: "folder") }
            }
            if !restore.kept.isEmpty {
                Section {
                    ForEach(restore.kept) { k in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(k.label) 換掉之前的")
                                Text(BackupManager.sizeText(k.size)).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("換回這一份") { restore.swapBack(k) }.buttonStyle(.bordered)
                            Button(role: .destructive) { restore.delete(k) } label: { Image(systemName: "trash") }
                                .buttonStyle(.bordered)
                                .accessibilityLabel("刪掉")
                        }
                    }
                } header: {
                    Text("還原時留著的")
                } footer: {
                    Text("整份換回去的時候，原本的會放在這裡，不會自己刪掉。確定用不到了再刪，空間才會還回來。")
                }
            }
        }
        .navigationTitle("從備份還原")
        .navigationBarTitleDisplayMode(.inline)
        .restoreBusy(restore)
        .navigationDestination(isPresented: Binding(get: { restore.opened != nil }, set: { if !$0 { restore.closeBackup() } })) {
            BackupContentsPage(close: close)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType.zip]) { result in
            if case .success(let url) = result { restore.open(url) }
        }
        .alert("現在是手機的網路", isPresented: Binding(get: { askMobile != nil }, set: { if !$0 { askMobile = nil } }), presenting: askMobile) { file in
            Button("還是要下載") { restore.open(file) }
            Button("先不要", role: .cancel) {}
        } message: { file in
            Text("這一份有 \(BackupManager.sizeText(file.size))，會用掉熱點的流量。")
        }
        .task(id: drive.connected) { await restore.refresh() }
    }

    private func ask(_ file: GoogleDrive.CloudFile) {
        Task {
            if await BackupManager.onMobileData() { askMobile = file } else { restore.open(file) }
        }
    }

    /// 一天一張月曆（v12.17.84）
    private func days(_ list: [(id: String, name: String, size: Int64, tap: () -> Void)], _ symbol: String) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: 12)], spacing: 12) {
            ForEach(list, id: \.id) { d in
                Button(action: d.tap) { BackupDay(name: d.name, size: d.size, symbol: symbol) }.buttonStyle(PressDown())
            }
        }
        .padding(.vertical, 6)
    }
}

/// 一份備份：像撕下來的月曆，上面月份、中間幾號、下面時間和大小
struct BackupDay: View {
    let name: String
    let size: Int64
    let symbol: String

    private var date: Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmm"
        let bare = (name as NSString).deletingPathExtension
        return f.date(from: String(bare.suffix(15)))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(date.map { $0.formatted(.dateTime.month(.wide).locale(Locale(identifier: "zh_TW"))) } ?? "備份")
                Image(systemName: symbol).font(.caption2.bold()).opacity(0.85)
            }
            .font(.footnote.weight(.bold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity).frame(height: 26)
            .background(Color.red.gradient)
            VStack(spacing: 2) {
                if let date {
                    Text("\(Calendar.current.component(.day, from: date))").font(.system(size: 36, weight: .semibold, design: .rounded))
                    Text(date.formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: "zh_TW"))) + " " + name.replacingOccurrences(of: ".zip", with: "").suffix(4).prefix(2) + ":" + name.replacingOccurrences(of: ".zip", with: "").suffix(2)).font(.caption)
                } else {
                    Text(BackupReader.dates(name).label).font(.footnote.weight(.medium)).lineLimit(3).multilineTextAlignment(.center).padding(.vertical, 8)
                }
                Text(BackupManager.sizeText(size)).font(.caption2).foregroundStyle(.secondary)
            }
            .foregroundStyle(Color.primary)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.7) }
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1.5)
        .contentShape(Rectangle())
    }
}

/// 第二頁：這一份裡有哪幾本
struct BackupContentsPage: View {
    var close: () -> Void = {}
    @EnvironmentObject private var library: LibraryModel
    @ObservedObject private var restore = RestoreManager.shared
    @State private var search = ""
    @AppStorage("restoreStyle") private var style = BrowserStyle.icons

    var body: some View {
        List {
            if let b = restore.opened {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(b.label) 的備份").font(.headline)
                        Text("\(b.books.count) 本、\(b.files) 個檔案，解開 \(BackupManager.sizeText(b.total))").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Button { restore.replaceAll() } label: { Label("整份換回這一天的樣子…", systemImage: "arrow.counterclockwise") }
                } footer: {
                    Text("會先把每個檔案核對過，再問你一次才換。讀書時間、寵物、設定也會一起回到那一天。現在的整份留著，所以 iPad 要多出 \(BackupManager.sizeText(b.total)) 的空間。")
                }
                Section {
                    if style == .list {
                        ForEach(shown(b)) { book in row(book, b) }
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 180), spacing: 16, alignment: .top)], spacing: 20) {
                            ForEach(shown(b)) { book in tile(book, b) }
                        }
                        .padding(.vertical, 8)
                    }
                    if shown(b).isEmpty { Text("沒有名字裡有「\(search)」的").foregroundStyle(.secondary) }
                } header: {
                    HStack {
                        Text("只拿回一本")
                        Spacer()
                        BrowserStylePicker(style: $style, styles: [.icons, .list])
                    }
                    .textCase(nil)
                } footer: {
                    Text("放成新的一本，名字後面會加「（備份\(b.tag.isEmpty ? "" : " " + b.tag)）」，現在的那一本不會動。歷史版本不會一起帶回來。")
                }
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "找哪一本")
        .navigationTitle("備份裡有什麼")
        .navigationBarTitleDisplayMode(.inline)
        .restoreBusy(restore)
        .onDisappear { if restore.opened != nil, restore.busy == nil { restore.closeBackup() } }     // 整個設定滑掉：暫存的那一份不留
    }

    private func shown(_ b: BackupReader) -> [BackupReader.Book] {
        let key = search.trimmingCharacters(in: .whitespaces)
        return key.isEmpty ? b.books : b.books.filter { $0.title.localizedCaseInsensitiveContains(key) || $0.place.localizedCaseInsensitiveContains(key) }
    }

    /// 一本一格：那一天的封面，下面一顆「放回來」（v12.17.84）
    private func tile(_ book: BackupReader.Book, _ b: BackupReader) -> some View {
        VStack(spacing: 6) {
            BackupCover(backup: b, book: book).frame(height: 136, alignment: .bottom)
            Text(book.title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
            Text("\(book.place)・\(BackupManager.sizeText(book.size))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text("\(book.modified.formatted(.dateTime.month().day().hour().minute())) 改過").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            action(book)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func action(_ book: BackupReader.Book) -> some View {
        if let meta = restore.made[book.id] {
            Button("打開") { open(meta) }.buttonStyle(.borderedProminent)
        } else {
            Button("放回來") { restore.bringBack(book, library: library, open: open) }.buttonStyle(.bordered)
        }
    }

    private func row(_ book: BackupReader.Book, _ b: BackupReader) -> some View {
        HStack(spacing: 12) {
            BackupCover(backup: b, book: book).frame(width: 44, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title).lineLimit(2)
                Text("\(book.place)・\(book.modified.formatted(.dateTime.month().day().hour().minute())) 改過・\(BackupManager.sizeText(book.size))")
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            action(book)
        }
    }

    private func open(_ meta: NotebookMeta) {
        guard let now = library.notebook(meta.id) else { return }
        close()
        restore.closeBackup()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { library.openNotebook = now }
    }
}

/// 備份裡那一本的封面；沒有存到就畫一本空的
private struct BackupCover: View {
    let backup: BackupReader
    let book: BackupReader.Book
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() } else {
                Rectangle().fill((book.isBoard ? Color.teal : Color.indigo).gradient.opacity(0.75)).aspectRatio(book.isBoard ? 1.4 : 0.72, contentMode: .fit)
                    .overlay { Image(systemName: book.isBoard ? "rectangle.on.rectangle.angled" : "book.closed.fill").foregroundStyle(.white.opacity(0.9)) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.7) }
        .shadow(color: .black.opacity(0.16), radius: 3, y: 1.5)
        .task(id: book.id) {
            let b = backup, id = book.id
            guard let data = await Task.detached(priority: .userInitiated, operation: { b.cover(id) }).value else { return }
            image = await UIImage(data: data)?.byPreparingForDisplay()
        }
    }
}

extension View {
    /// 做到一半：蓋一塊寫著在做什麼、做到哪，可以取消；這時候不能往回、不能把設定滑掉
    func restoreBusy(_ restore: RestoreManager) -> some View {
        overlay {
            if let busy = restore.busy {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    VStack(spacing: 16) {
                        Text(busy.text).font(.headline).multilineTextAlignment(.center)
                        if let p = busy.progress {
                            ProgressView(value: p)
                            Text("\(Int(p * 100))%").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        } else {
                            ProgressView()
                        }
                        Button("取消") { restore.cancel() }.buttonStyle(.bordered)
                    }
                    .padding(24)
                    .frame(width: 300)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
            }
        }
        .navigationBarBackButtonHidden(restore.busy != nil)
        .interactiveDismissDisabled(restore.busy != nil)
    }
}
