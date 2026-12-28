import SwiftUI
import UIKit

// MovieCloud.swift（v12.17.80）：影片的備份。每部影片在雲端只放一份（檔名「影片-編號-名稱」，跟筆記的備份放在同一個資料夾），
// 不放進每天的 zip。筆記的 zip 傳好之後才一部一部傳還沒傳過的；雲端空間不夠就跳提示、不傳，舊的都不刪（跟 zip 同一套規則）。
// 不在這台 iPad 的影片（重裝過、還原舊的筆記、自己刪掉省空間），點卡片會問要不要從備份拿回來。

@MainActor
final class MovieCloud: ObservableObject {
    static let shared = MovieCloud()
    nonisolated static let prefix = "影片-"
    private let key = "movieCloud"                             // 編號 → 雲端上的檔案編號

    @Published private(set) var known: [String: String]
    @Published private(set) var uploading: String?             // 正在傳哪一部
    @Published var progress = 0.0
    private var automatic = true                               // App 重開後收到的，當作自動的（只用 Wi-Fi）
    private var checking = false
    private var skipped = Set<String>()                        // 這次開 App 傳不上去的，不要一直重試

    private init() { known = UserDefaults.standard.dictionary(forKey: "movieCloud") as? [String: String] ?? [:] }

    private func remember(_ map: [String: String]) {
        known = map
        UserDefaults.standard.set(map, forKey: key)
    }

    nonisolated static func fileName(_ i: MovieInfo) -> String { prefix + i.id + "-" + String(Store.sanitize(i.name).prefix(60)) + "." + i.ext }

    /// 「影片-編號-名稱.mp4」的編號
    nonisolated static func id(_ name: String) -> String? {
        guard name.hasPrefix(prefix) else { return nil }
        let id = String(name.dropFirst(prefix.count).prefix(24))
        return HTMLCard.isID(id) ? id : nil
    }

    /// 在這台 iPad 上、還沒傳過的
    func pending() -> [MovieInfo] {
        Movies.all().filter { known[$0.id] == nil && !skipped.contains($0.id) && Movies.local($0.id, $0.ext) != nil }
    }

    // MARK: 傳上去

    /// 打開 App 一陣子之後：上次沒傳完的接著傳
    func schedule() {
        // 筆記比影片重要：今天的筆記備份好了才傳影片
        guard BackupManager.shared.auto, GoogleDrive.shared.connected, let last = BackupManager.shared.lastDate, Date().timeIntervalSince(last) < 24 * 3600 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) {
            guard UIApplication.shared.applicationState == .active, !BackupManager.shared.running, GoogleDrive.shared.progress == nil else { return }
            Task { await MovieCloud.shared.sync(automatic: true) }
        }
    }

    func sync(automatic: Bool) async {
        guard GoogleDrive.shared.connected, uploading == nil, !checking else { return }
        self.automatic = automatic
        if !automatic { skipped = [] }
        guard !pending().isEmpty else { return }
        checking = true
        defer { checking = false }
        if automatic, await BackupManager.onMobileData() { return }
        guard await !GoogleDrive.shared.sendingMovie() else { return }          // 上次開 App 時交給系統的還在傳
        guard await look() else { return }
        await next()
    }

    /// 問雲端上有哪幾部（重裝過、自己在雲端刪掉的，都以雲端為準）；問不到回 false
    @discardableResult
    func look() async -> Bool {
        guard GoogleDrive.shared.connected, let list = try? await GoogleDrive.shared.movies() else { return false }
        var map: [String: String] = [:]
        for f in list { if let id = Self.id(f.name) { map[id] = f.id } }
        remember(map)
        return true
    }

    private func next() async {
        guard let i = pending().first, let url = Movies.local(i.id, i.ext) else { uploading = nil; return }
        uploading = i.id
        progress = 0
        do { try await GoogleDrive.shared.upload(movie: i, file: url, wifiOnly: automatic) } catch {
            uploading = nil
            skipped.insert(i.id)
            let e = error as? DriveError
            tell(i, e?.message ?? error.localizedDescription, noSpace: e?.noSpace == true)
            if e?.noSpace == true { await next() }             // 後面比較小的可能放得下
        }
    }

    /// 背景上傳做完了（App 重開過也會收到）
    func uploaded(_ id: String, file: String?, why: String, noSpace: Bool) {
        uploading = nil
        if let f = file {
            var map = known
            map[id] = f
            remember(map)
        } else {
            skipped.insert(id)
            if let i = Movies.info(id) { tell(i, why, noSpace: noSpace) }
        }
        Task { await next(); if uploading == nil { await GoogleDrive.shared.refreshCloud() } }
    }

    private func tell(_ i: MovieInfo, _ why: String, noSpace: Bool) {
        BackupManager.shared.movieFailed("影片「\(i.name)」沒有備份到。\(why)", automatic: automatic, noSpace: noSpace)
    }

    /// 只有一部影片放不下時的說明
    nonisolated static func noSpaceText(need: Int64, left: Int64) -> String {
        "這部要 \(BackupManager.sizeText(need))，雲端只剩 \(BackupManager.sizeText(max(left, 0)))（要留 \(BackupManager.sizeText(GoogleDrive.spare)) 給 Gmail）。筆記的備份不受影響，雲端上原本的都沒有刪。"
    }

    // MARK: 拿回來

    /// 點了卡片，但影片不在這台 iPad 上
    func offer(_ id: String, _ ext: String, then: @escaping @MainActor () -> Void) {
        let info = Movies.info(id)
        let name = info.map { "「\($0.name)」" } ?? "這部影片", size = info.map { "，要下載 \(BackupManager.sizeText($0.bytes))" } ?? ""
        guard GoogleDrive.shared.connected || BackupManager.shared.resolveFolder() != nil else {
            MovieImporter.say("影片不在這台 iPad 上", "\(name)的檔案不見了，也沒有連上備份的地方。連上 Google 雲端硬碟（設定 → 備份）之後再點一次，會去那裡找。")
            return
        }
        let alert = UIAlertController(title: "影片不在這台 iPad 上", message: "\(name)可以從備份拿回來\(size)。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "拿回來", style: .default) { _ in
            MovieImporter.shared.add {
                do {
                    try await self.bring(id, ext, info)
                    then()
                } catch {
                    if !Task.isCancelled, !(error is CancellationError) { MovieImporter.say("沒有拿回來", MovieImporter.words(error)) }
                }
            }
        })
        alert.addAction(UIAlertAction(title: "先不要", style: .cancel))
        Presenter.present(alert)
    }

    /// 備份的資料夾裡有就用那一份，沒有再從雲端下載；核對過才放好
    func bring(_ id: String, _ ext: String, _ old: MovieInfo?) async throws {
        let text = "拿回「\(old?.name ?? "影片")」…"
        MovieImporter.shared.show(text)
        try Movies.prepareFolder()
        let half = Movies.folder.appendingPathComponent("下載中-" + id + "." + ext)
        defer { try? FileManager.default.removeItem(at: half) }
        try? FileManager.default.removeItem(at: half)
        let folder = BackupManager.shared.resolveFolder()
        let near = try await Task.detached(priority: .userInitiated) { try Self.copyBack(id, from: folder, to: half) }.value
        if !near {
            guard GoogleDrive.shared.connected else { throw MovieProblem(message: "備份的資料夾裡沒有這一部") }
            guard let f = try await GoogleDrive.shared.movies().first(where: { Self.id($0.name) == id }) else { throw MovieProblem(message: "雲端上沒有這一部。它可能還沒傳上去，或是被刪掉了") }
            try MovieImporter.room(f.size, "下載這部影片")
            MovieImporter.shared.show(text, 0)
            try await GoogleDrive.shared.download(f, to: half, progress: MovieImporter.shared.meter(text))
            var map = known
            map[id] = f.id
            remember(map)
        }
        MovieImporter.shared.show("核對中…")
        let same = try await Task.detached(priority: .userInitiated) { try Movies.hash(half) == id }.value
        guard same else { throw MovieProblem(message: "拿回來的檔案跟原本的不一樣（可能壞了），沒有放進去") }
        let to = Movies.folder.appendingPathComponent(id + "." + ext)
        try? FileManager.default.removeItem(at: to)
        try FileManager.default.moveItem(at: half, to: to)
        if Movies.info(id) == nil {
            let p = try await Movies.probe(to)
            try Movies.saveInfo(MovieInfo(id: id, ext: ext, name: "影片", seconds: p.seconds, width: p.width, height: p.height, bytes: Movies.size(to)))
        }
    }

    // MARK: 「檔案」裡的備份資料夾

    nonisolated private static func copyBack(_ id: String, from folder: URL?, to: URL) throws -> Bool {
        guard let folder = folder else { return false }
        let ok = folder.startAccessingSecurityScopedResource()
        defer { if ok { folder.stopAccessingSecurityScopedResource() } }
        let dir = folder.appendingPathComponent("影片", isDirectory: true)
        guard let f = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .first(where: { Self.id($0.lastPathComponent) == id }) else { return false }
        try MovieImporter.room(Movies.size(f), "拿回這部影片")
        var outer: NSError?, inner: Error?
        NSFileCoordinator().coordinate(readingItemAt: f, options: [], error: &outer) { real in
            do { try FileManager.default.copyItem(at: real, to: to) } catch { inner = error }
        }
        if let e: Error = inner ?? outer { throw e }
        return true
    }

    /// 還沒放過的影片抄一份到備份資料夾的「影片」裡（folder 已經借好了）。回傳抄了幾部、有沒有問題
    nonisolated static func copyOut(to folder: URL) -> (made: Int, why: String?) {
        let list = Movies.all().compactMap { i in Movies.local(i.id, i.ext).map { (i, $0) } }
        guard !list.isEmpty else { return (0, nil) }
        let dir = folder.appendingPathComponent("影片", isDirectory: true)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch { return (0, error.localizedDescription) }
        let there = Set(((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).compactMap { id($0.lastPathComponent) })
        var made = 0
        for (i, url) in list where !there.contains(i.id) {
            // 先用別的名字抄，抄完才改成正式的名字：抄到一半斷掉的不會被當成好的
            let to = dir.appendingPathComponent(fileName(i)), half = dir.appendingPathComponent("沒抄完-" + i.file)
            var outer: NSError?, inner: Error?
            NSFileCoordinator().coordinate(writingItemAt: to, options: [.forReplacing], error: &outer) { dest in
                do {
                    try? FileManager.default.removeItem(at: half)
                    try FileManager.default.copyItem(at: url, to: half)
                    try FileManager.default.moveItem(at: half, to: dest)
                } catch { inner = error }
            }
            if let e: Error = inner ?? outer {
                try? FileManager.default.removeItem(at: half)
                return (made, e.localizedDescription)
            }
            made += 1
        }
        return (made, nil)
    }

    /// 雲端那一份也刪掉（使用者在影片那一頁自己按的）
    func deleteCloud(_ id: String) async -> Bool {
        guard let f = known[id] else { return true }
        guard await GoogleDrive.shared.deleteMovie(f) else { return false }
        var map = known
        map[id] = nil
        remember(map)
        return true
    }
}

extension Movies {
    /// 刪掉這台 iPad 上的檔案。note：連名稱、長度的小檔也刪（完全不要了）
    static func remove(_ i: MovieInfo, note: Bool) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(i.file))
        if note { for dir in [folder, notes] { try? FileManager.default.removeItem(at: dir.appendingPathComponent(i.id + ".json")) } }
    }

    /// 每部影片用在哪幾本（只看現在的筆記本；歷史版本、最近刪除不算）
    static func places() -> [String: [String]] {
        Store.finishPendingSaves()
        var out: [String: [String]] = [:]
        for m in Store.libraryCache.notebooks where m.deletedAt == nil {
            guard let d = try? Data(contentsOf: Store.notebookDir(m.id).appendingPathComponent("notebook.json")),
                  d.range(of: Data(prefix.utf8)) != nil, let text = String(data: d, encoding: .utf8) else { continue }
            var seen = Set<String>()
            for part in text.components(separatedBy: prefix).dropFirst() {
                let id = String(part.prefix(24))
                if HTMLCard.isID(id), seen.insert(id).inserted { out[id, default: []].append(m.title) }
            }
        }
        return out
    }
}

/// 設定 → 影片：有哪幾部、多大、用在哪裡、傳上雲端了沒；刪掉省空間
struct MoviesPage: View {
    @ObservedObject private var cloud = MovieCloud.shared
    @ObservedObject private var drive = GoogleDrive.shared
    @State private var list: [MovieInfo] = []
    @State private var here = Set<String>()
    @State private var places: [String: [String]] = [:]
    @State private var ready = false
    @State private var asking: MovieInfo?

    var body: some View {
        Form {
            Section {
                if list.isEmpty { Text(ready ? "還沒放過影片" : "讀取中…").foregroundStyle(.secondary) }
                ForEach(list) { row($0) }
            } header: {
                if !here.isEmpty { Text("這台 iPad 上 \(here.count) 部，共 \(BackupManager.sizeText(list.filter { here.contains($0.id) }.reduce(0) { $0 + $1.bytes }))") }
            } footer: {
                Text("白板、筆記本裡：從相簿、「檔案」選影片，或直接拖進去。刪掉卡片不會刪影片（可能還要按上一步，或別本也在用），要省空間在這裡刪。\n\n備份時每部影片只傳一次，放在雲端硬碟的「\(GoogleDrive.folderName)」，不會跟著每天的備份重複傳。「只刪這台 iPad 上的」之後，點卡片可以再下載回來。")
            }
            if drive.connected, let id = cloud.uploading, let i = list.first(where: { $0.id == id }) {
                Section { ProgressView(value: cloud.progress) { Text("正在備份「\(i.name)」\(Int(cloud.progress * 100))%").font(.footnote) } }
            } else if drive.connected, !cloud.pending().isEmpty, ready {
                Section { Button("現在就備份影片") { Task { await cloud.sync(automatic: false) } } }
            }
        }
        .navigationTitle("影片")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .confirmationDialog(asking.map { "「\($0.name)」" } ?? "", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), titleVisibility: .visible, presenting: asking) { i in
            if here.contains(i.id), cloud.known[i.id] != nil { Button("只刪這台 iPad 上的，雲端留著") { drop(i, all: false) } }
            Button(cloud.known[i.id] != nil ? "iPad 和雲端的都刪掉" : "永久刪掉", role: .destructive) { drop(i, all: true) }
            Button("取消", role: .cancel) {}
        } message: { i in
            Text((places[i.id].map { "還用在：\($0.joined(separator: "、"))。刪掉之後卡片還在，但不能播。" } ?? "現在沒有筆記本在用。") + (cloud.known[i.id] == nil ? "Google 雲端上沒有這一部，刪掉就沒辦法復原。" : "全部刪掉就沒辦法復原。"))
        }
    }

    private func row(_ i: MovieInfo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: here.contains(i.id) ? "film" : "icloud").foregroundStyle(.secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(i.name).lineLimit(2)
                Text("\(YouTube.timeText(Int(i.seconds)))・\(BackupManager.sizeText(i.bytes))・" + (here.contains(i.id) ? (cloud.known[i.id] != nil ? "雲端也有" : "雲端還沒有") : "只在備份裡"))
                    .font(.footnote).foregroundStyle(.secondary)
                Text(places[i.id].map { "用在：" + $0.joined(separator: "、") } ?? "沒有筆記本在用").font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button(role: .destructive) { asking = i } label: { Image(systemName: "trash") }.buttonStyle(.bordered).accessibilityLabel("刪掉")
        }
    }

    private func load() async {
        let got = await Task.detached(priority: .userInitiated) { () -> ([MovieInfo], Set<String>, [String: [String]]) in
            let all = Movies.all()
            return (all, Set(all.filter { Movies.local($0.id, $0.ext) != nil }.map(\.id)), Movies.places())
        }.value
        (list, here, places) = got
        ready = true
        await cloud.look()
    }

    private func drop(_ i: MovieInfo, all: Bool) {
        Task {
            if all, await !cloud.deleteCloud(i.id) {
                MovieImporter.say("沒有刪掉", "雲端那一份刪不掉，先檢查網路再試一次。iPad 上的也還留著。")
                return
            }
            Movies.remove(i, note: all)
            await load()
        }
    }
}

/// 設定裡的那一列
struct MoviesSection: View {
    var body: some View {
        Section {
            NavigationLink { MoviesPage() } label: { Label("影片", systemImage: "film") }
        } footer: {
            Text("放進白板、筆記本的影片：佔多少空間、備份了沒、刪掉。")
        }
    }
}
