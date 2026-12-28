import AVFoundation
import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// MovieImporter.swift（v12.17.80）：相簿、「檔案」、拖進來的影片 → 讀進來 → 太大的問要不要壓小 → 收好 → 放一張卡片。
// 一次一部，後面的排隊；進度在畫面下面的小條，可以取消。

/// 相簿的影片：系統會先轉存一份給我們，搬走就好
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { got in
            PickedMovie(url: try MovieImporter.take(got.file, move: !got.isOriginalFile))
        }
    }
}

enum MovieSource: Sendable {
    case photo(PhotosPickerItem)
    case file(URL)                    // 「檔案」裡的（要先跟系統借）
    case ready(URL)                   // 已經在自己的暫存夾
    case arriving(AsyncStream<Result<URL, MovieProblem>>)      // 拖進來的，系統還在交
}

@MainActor
final class MovieImporter: ObservableObject {
    static let shared = MovieImporter()

    struct Busy: Equatable {
        var text: String
        var progress: Double?
    }
    @Published private(set) var busy: Busy? {
        didSet { if (busy == nil) != (oldValue == nil) { UIApplication.shared.isIdleTimerDisabled = busy != nil } }
    }
    private var waiting: [@MainActor () async -> Void] = []
    private var task: Task<Void, Never>?
    /// 自動測試：問要不要壓的時候直接選這一個（nil＝照平常跳出來問）
    var testChoice: ((MovieProbe, Int64) -> MovieSqueezer.Plan?)?

    /// 排一件事（匯入、下載）；前面的做完才做
    func add(_ work: @escaping @MainActor () async -> Void) {
        waiting.append(work)
        guard task == nil else { return }
        next()
    }

    private func next() {
        guard !waiting.isEmpty else { task = nil; busy = nil; return }
        let work = waiting.removeFirst()
        let hold = BackgroundHold("影片")
        task = Task {
            await work()
            hold.end()
            next()
        }
    }

    func show(_ text: String, _ progress: Double? = nil) { busy = Busy(text: text, progress: progress) }

    /// 取消：正在做的這一部、排隊的都不做了
    func cancel() {
        waiting = []
        task?.cancel()
    }

    /// 在背景報進度用的
    func meter(_ text: String) -> @Sendable (Double) -> Void {
        { p in Task { @MainActor in if MovieImporter.shared.busy?.text == text { MovieImporter.shared.busy?.progress = p } } }
    }

    static func say(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .cancel))
        Presenter.present(alert)
    }

    nonisolated static func words(_ e: Error) -> String {
        switch e {
        case let e as MovieProblem: return e.message
        case let e as DownloadProblem: return e.message
        case let e as DriveError: return e.message
        default:
            let ns = e as NSError
            if ns.domain == AVFoundationErrorDomain, ns.code == AVError.Code.operationInterrupted.rawValue { return "壓到一半離開 Notee，系統就會停掉。請留在 Notee 等它壓完" }
            if ns.code == NSFileWriteOutOfSpaceError || (ns.domain == AVFoundationErrorDomain && ns.code == AVError.Code.diskFull.rawValue) { return "iPad 的空間不夠" }
            return e.localizedDescription
        }
    }

    // MARK: 拿到檔案

    nonisolated static var temp: URL { FileManager.default.temporaryDirectory.appendingPathComponent("影片匯入", isDirectory: true) }

    /// 放進自己的暫存夾（保留檔名）
    nonisolated static func take(_ url: URL, move: Bool, name: String? = nil) throws -> URL {
        let dir = temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var file = (name ?? url.lastPathComponent).replacingOccurrences(of: "/", with: "-")
        // 「第 1.2 節」這種名稱：點後面不是副檔名
        if !Movies.isMovie(URL(fileURLWithPath: file)), !url.pathExtension.isEmpty { file += "." + url.pathExtension }
        let to = dir.appendingPathComponent(file)
        do {
            if move { try FileManager.default.moveItem(at: url, to: to) } else { try FileManager.default.copyItem(at: url, to: to) }
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return to
    }

    /// 上次做到一半被關掉留下的（開 App 時清掉）
    static func sweepOnce() {
        guard !swept else { return }
        swept = true
        let old = temp.deletingLastPathComponent().appendingPathComponent("影片匯入-要刪", isDirectory: true)
        try? FileManager.default.moveItem(at: temp, to: old)   // 先換名字，剛開 App 就放影片也不會被刪到
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: old)
            // 下載到一半的
            for f in (try? FileManager.default.contentsOfDirectory(at: Movies.folder, includingPropertiesForKeys: nil)) ?? []
            where f.lastPathComponent.hasPrefix("下載中-") { try? FileManager.default.removeItem(at: f) }
        }
    }
    private static var swept = false

    nonisolated static func room(_ need: Int64, _ what: String) throws {
        if let free = Store.freeSpace(), free < need + Movies.spare {
            throw MovieProblem(message: "iPad 的空間不夠：\(what)要 \(BackupManager.sizeText(need))，現在剩 \(BackupManager.sizeText(free))，要留 \(BackupManager.sizeText(Movies.spare)) 給筆記存檔。先清一點空間再放")
        }
    }

    private func fetch(_ source: MovieSource) async throws -> URL {
        switch source {
        case .ready(let url): return url
        case .arriving(let stream):
            for await got in stream { return try got.get() }
            throw CancellationError()
        case .photo(let item):
            guard let movie = try await item.loadTransferable(type: PickedMovie.self) else { throw MovieProblem(message: "相簿沒有把影片交過來") }
            return movie.url
        case .file(let url):
            let t = Task.detached(priority: .userInitiated) { () throws -> URL in
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                var outer: NSError?
                var result: Result<URL, Error>?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &outer) { real in
                    result = Result {
                        try Self.room(Movies.size(real), "放進這部影片")
                        return try Self.take(real, move: false, name: url.lastPathComponent)
                    }
                }
                if let e = outer { throw e }
                guard let r = result else { throw MovieProblem(message: "讀不到這個檔案") }
                return try r.get()
            }
            return try await t.value
        }
    }

    // MARK: 一部

    /// 讀進來、要壓就壓、收好。取消丟 CancellationError
    func bring(_ source: MovieSource, count: String) async throws -> (info: MovieInfo, fresh: Bool, first: Bool, still: UIImage?) {
        show("讀影片\(count)…")
        let first = try await fetch(source)
        let dir = first.deletingLastPathComponent()
        defer { Task.detached { try? FileManager.default.removeItem(at: dir) } }
        try Task.checkCancellation()
        let probe = try await Movies.probe(first)
        let bytes = Movies.size(first)
        let name = Movies.title(first.lastPathComponent, date: probe.date)
        var ready = first
        let plans = MovieSqueezer.plans(probe, bytes: bytes)
        if !plans.isEmpty || testChoice != nil {
            let choice = try await ask(name, probe, bytes, plans)
            if let plan = choice {
                try Self.room(plan.bytes(probe.seconds), "壓小的這一份")
                let to = dir.appendingPathComponent("壓小-\(UUID().uuidString).mp4"), text = "壓小「\(name)」…"
                show(text, 0)
                try await MovieSqueezer.run(first, to: to, plan: plan, progress: meter(text))
                if Movies.size(to) < bytes || testChoice != nil { ready = to } else { try? FileManager.default.removeItem(at: to) }   // 壓了反而大：用原本的
            }
        }
        show("收好「\(name)」…")
        let done = try await Movies.probe(ready), file = ready
        try Self.room(0, "放好之後")
        let kept = try await Task.detached(priority: .userInitiated) { try Movies.keep(file, name: name, done) }.value
        if Task.isCancelled {
            if kept.fresh { Movies.remove(kept.info, note: kept.first) }
            throw CancellationError()
        }
        let still = await Movies.still(Movies.folder.appendingPathComponent(kept.info.file), at: Movies.posterTime(done.seconds))
        return (kept.info, kept.fresh, kept.first, still)
    }

    func ask(_ name: String, _ p: MovieProbe, _ bytes: Int64, _ plans: [MovieSqueezer.Plan]) async throws -> MovieSqueezer.Plan? {
        if let test = testChoice { return test(p, bytes) }
        let free = Store.freeSpace().map { "，iPad 還剩 \(BackupManager.sizeText($0))" } ?? ""
        let picked: Result<MovieSqueezer.Plan?, CancellationError> = await withCheckedContinuation { c in
            let alert = UIAlertController(title: "這部影片有 \(BackupManager.sizeText(bytes))", message: "「\(name)」長 \(YouTube.timeText(Int(p.seconds)))\(free)。\n壓小要花一點時間，壓的時候請留在 Notee。原本的檔案不會動。", preferredStyle: .alert)
            for plan in plans {
                alert.addAction(UIAlertAction(title: "\(plan.name)，約 \(BackupManager.sizeText(plan.bytes(p.seconds)))", style: .default) { _ in c.resume(returning: .success(plan)) })
            }
            alert.addAction(UIAlertAction(title: "照原本放", style: .default) { _ in c.resume(returning: .success(nil)) })
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in c.resume(returning: .failure(CancellationError())) })
            Presenter.present(alert)
        }
        return try picked.get()
    }
}

/// 畫面下面的小進度條
struct MovieProgressPill: View {
    @ObservedObject private var movies = MovieImporter.shared

    var body: some View {
        if let busy = movies.busy {
            HStack(spacing: 14) {
                if let p = busy.progress {
                    ProgressView(value: min(max(p, 0), 1)).frame(width: 110)
                    Text("\(Int(p * 100))%").font(.callout).monospacedDigit()
                } else {
                    ProgressView()
                }
                Text(busy.text).font(.callout).lineLimit(1).truncationMode(.middle)
                Button("取消") { movies.cancel() }.font(.callout.weight(.semibold))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Capsule().fill(.regularMaterial))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
            .frame(maxWidth: 560)
            .padding(.horizontal, 20)
            .padding(.bottom, 84)                              // 白板下面那一排按鈕的上面
        }
    }
}

// MARK: - 放到頁面上

extension NotebookView {
    /// 選好、拖進來的影片：一部一部讀進來，各放一張卡片。below：同時還有幾張照片（一列 4 張），影片放在它們下面
    func insertMovies(_ sources: [MovieSource], at spot: CGPoint? = nil, below others: Int = 0) {
        guard !readOnly, !sources.isEmpty else { return }
        let p = spot ?? insertLocation ?? CGPoint(x: bounds.midX, y: bounds.midY)
        guard let pv = pasteTarget(p) else { return }
        let pageID = pv.page.id, k = pageScaleFactor(pv.page.spec)
        var base = pagePoint(p, on: pv)
        if isBoard, others > 0 { base.y += CGFloat((others + 3) / 4) * PaperRenderer.gridUnit * 12 }
        let step = isBoard ? PaperRenderer.gridUnit * 9 : 40 * k
        for (i, source) in sources.enumerated() {
            let center = isBoard ? CGPoint(x: base.x + CGFloat(i % 4) * step, y: base.y + CGFloat(i / 4) * step)
                                 : CGPoint(x: base.x + CGFloat(i) * step, y: base.y + CGFloat(i) * step)
            let count = sources.count > 1 ? "（\(i + 1)／\(sources.count)）" : ""
            MovieImporter.shared.add { [weak self] in
                do {
                    let got = try await MovieImporter.shared.bring(source, count: count)
                    guard let self = self, await self.stillOpen(), self.model.page(pageID) != nil else {
                        if got.fresh { Movies.remove(got.info, note: got.first) }       // 剛剛自己收進來的，沒有卡片在用
                        Store.tell("剛剛選的影片沒有放進去", "影片還沒處理完就離開了那一本，請回去再選一次。", always: true)
                        return
                    }
                    let image = Movies.cardImage(got.info, still: got.still)
                    guard let file = Store.saveImage(image, pageID: pageID) else { throw MovieProblem(message: "卡片的圖存不進去，iPad 的空間可能不夠") }
                    self.placeImage(file: file, size: image.size, pageID: pageID, center: center, url: got.info.link)
                    self.showMessage("play.rectangle", "放好了：點卡片播放，長按可以移動、拉大小")
                } catch is CancellationError {
                    self?.showMessage("xmark.circle", "取消了，沒有放進去")
                } catch {
                    if Task.isCancelled { self?.showMessage("xmark.circle", "取消了，沒有放進去"); return }
                    MovieImporter.say("影片沒有放進去", MovieImporter.words(error))
                }
            }
        }
    }

    /// 點影片卡片、時間戳記：打開播放。不在這台 iPad 上的，先問要不要從備份拿
    func openMovie(_ link: String) {
        guard let (id, ext, at) = Movies.parse(link) else { return }
        if let url = Movies.local(id, ext) {
            showMovie(url, id: id, ext: ext, at: at)
            return
        }
        MovieCloud.shared.offer(id, ext) { [weak self] in
            guard let self = self, self.window != nil, let url = Movies.local(id, ext) else { return }
            self.showMovie(url, id: id, ext: ext, at: at)
        }
    }

    private func showMovie(_ url: URL, id: String, ext: String, at: Int?) {
        if let panel = moviePanel, panel.superview != nil, panel.info.id == id {      // 關掉、還沒釋放的不算
            if let t = at { panel.jump(to: Double(t), play: true) }
            panel.superview?.bringSubviewToFront(panel)
            return
        }
        moviePanel?.close()
        videoPanel?.close()
        var info = Movies.info(id) ?? MovieInfo(id: id, ext: ext, name: "影片", seconds: 0, width: 16, height: 9, bytes: 0)
        info.ext = ext
        let from = at ?? YouTube.savedTime(id)
        let panel = MoviePanel(info: info, url: url, start: Double(from))
        let host: UIView = window ?? self
        let most = CGSize(width: min(bounds.width - 40, 620), height: bounds.height * 0.6)
        let size = MoviePanel.fit(info.ratio, in: CGSize(width: min(max(bounds.width * 0.56, 340), most.width), height: most.height))
        // 右上角：在工具列下面、筆盒左邊，兩個都不要蓋到
        let pens = PenBoxModel.shared
        let side: CGFloat = pens.dock == .trailing && !pens.minimized ? 78 : 24
        let origin = host.convert(CGPoint(x: max(bounds.width - size.width - side, 12), y: safeAreaInsets.top + 118), from: self)
        panel.frame = CGRect(origin: origin, size: size)
        panel.onTimestamp = { [weak self] t in self?.insertTimestamp(link: info.link + "?t=\(t)", seconds: t) }
        panel.onRename = { [weak self] new in self?.redrawMovieCards(new) }
        host.addSubview(panel)
        moviePanel = panel
        if at == nil, from > 5 { showMessage("play.rectangle", "從上次看到的 \(YouTube.timeText(from)) 開始") }
    }

    /// 改了名稱：這一本裡同一部的卡片重畫
    private func redrawMovieCards(_ info: MovieInfo) {
        guard let url = Movies.local(info.id, info.ext) else { return }
        Task { [weak self] in
            let still = await Movies.still(url, at: Movies.posterTime(info.seconds))
            guard let self = self, await self.stillOpen() else { return }
            let image = Movies.cardImage(info, still: still)
            self.endImageSelection()
            for page in self.model.notebook.rows.flatMap(\.pages) {
                var images = self.model.images(of: page.id)
                let mine = images.indices.filter { Movies.parse(images[$0].url)?.id == info.id }
                guard !mine.isEmpty, let file = Store.saveImage(image, pageID: page.id) else { continue }
                for i in mine { images[i].file = file }
                self.setImagesRecorded(images, pageID: page.id)
            }
        }
    }
}
