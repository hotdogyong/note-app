import UIKit
import WebKit

// Video.swift（v12.17.11，使用者：貼 YouTube 連結變成影片卡片，點了在 App 裡浮動播放，邊看邊寫）
// ・長按 →「貼上」剪貼簿是 YouTube 連結（watch、youtu.be、shorts）→ 一張圖片卡片（縮圖＋播放鈕＋標題；ImageBox.url 記網址）。
//   標題、縮圖用 oEmbed 查；沒網路就畫一張只有網址的卡片。
// ・點卡片：浮動播放視窗（WKWebView 嵌入 youtube-nocookie，inline 播放），可以拖、拉大小，記住看到第幾秒。
//   YouTube 嵌入要有正確的來源（loadHTMLString 給 https 的 baseURL），不然會出錯誤 150／153；
//   影片本身禁止嵌入（101、150…）→ 自動改開 YouTube App。
// ・視窗上的 ⏱：在畫面中間插一個「⏱ 12:34」時間戳記（TextBox.url = youtu.be/ID?t=秒），點了跳到那一秒。

enum YouTube {
    /// 網址裡的影片編號；不是 YouTube 影片就 nil
    static func videoID(_ url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        var id: String?
        if host.hasSuffix("youtu.be") {
            id = parts.first
        } else if host.hasSuffix("youtube.com") || host.hasSuffix("youtube-nocookie.com") {
            if let first = parts.first, ["shorts", "embed", "live", "v"].contains(first), parts.count >= 2 {
                id = parts[1]
            } else {
                id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
            }
        }
        guard let v = id, v.count >= 6, v.count <= 20,
              v.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        return v
    }

    /// 網址裡的開始時間（t=754、t=12m34s、start=754）
    static func startSeconds(_ url: URL) -> Int? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let raw = items.first(where: { $0.name == "t" || $0.name == "start" })?.value else { return nil }
        if let n = Int(raw.trimmingCharacters(in: CharacterSet(charactersIn: "s"))) { return n }
        var total = 0
        var number = ""
        for ch in raw {
            if ch.isNumber { number.append(ch); continue }
            let n = Int(number) ?? 0
            number = ""
            switch ch {
            case "h": total += n * 3600
            case "m": total += n * 60
            case "s": total += n
            default: break
            }
        }
        return total > 0 ? total : nil
    }

    static func timeText(_ seconds: Int) -> String {
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func watchURL(_ id: String, at seconds: Int? = nil) -> URL {
        var s = "https://www.youtube.com/watch?v=\(id)"
        if let t = seconds, t > 0 { s += "&t=\(t)s" }
        return URL(string: s)!
    }

    /// 上次看到第幾秒
    static func savedTime(_ id: String) -> Int { UserDefaults.standard.integer(forKey: "videoTime." + id) }
    static func saveTime(_ id: String, _ t: Int) { UserDefaults.standard.set(t, forKey: "videoTime." + id) }

    /// oEmbed：標題、縮圖（最多等 6 秒；沒網路就 nil）
    static func info(_ url: URL) async -> (title: String, thumb: UIImage?)? {
        // v12.17.13（使用者實測：補習班、課程影片常常禁止嵌入，oEmbed 回 401 → 卡片沒有縮圖、標題）：
        // 縮圖直接拿 i.ytimg.com；標題先試 oEmbed，不行就讀 watch 頁的 <title>
        guard let id = videoID(url) else { return nil }
        async let thumbData: Data? = fetch("https://i.ytimg.com/vi/\(id)/hqdefault.jpg")
        var title: String?
        var comps = URLComponents(string: "https://www.youtube.com/oembed")!
        comps.queryItems = [URLQueryItem(name: "url", value: watchURL(id).absoluteString), URLQueryItem(name: "format", value: "json")]
        if let api = comps.url?.absoluteString, let data = await fetch(api),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            title = json["title"] as? String
        }
        if title == nil, let data = await fetch(watchURL(id).absoluteString), let html = String(data: data, encoding: .utf8) {
            title = pageTitle(html)
        }
        let thumb = await thumbData.flatMap { UIImage(data: $0) }
        if title == nil && thumb == nil { return nil }
        return (title ?? "YouTube 影片", thumb)
    }

    nonisolated static func fetch(_ s: String) async -> Data? {
        guard let u = URL(string: s) else { return nil }
        var r = URLRequest(url: u)
        r.timeoutInterval = 6
        r.setValue("zh-TW,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        guard let (data, resp) = try? await URLSession.shared.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    /// watch 頁的標題（og:title 優先，再看 <title>，去掉「 - YouTube」）
    static func pageTitle(_ html: String) -> String? {
        var raw: String?
        if let r = html.range(of: "<meta property=\"og:title\" content=\""),
           let end = html[r.upperBound...].firstIndex(of: "\"") {
            raw = String(html[r.upperBound ..< end])
        } else if let r = html.range(of: "<title>"), let e = html.range(of: "</title>", range: r.upperBound ..< html.endIndex) {
            raw = String(html[r.upperBound ..< e.lowerBound])
        }
        guard var t = raw else { return nil }
        for (k, v) in [("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">")] {
            t = t.replacingOccurrences(of: k, with: v)
        }
        if t.hasSuffix(" - YouTube") { t = String(t.dropLast(10)) }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t == "YouTube" ? nil : t
    }

    /// 卡片的圖：上面縮圖（裁成 16:9）＋中間紅色播放鈕，下面深色一條寫標題
    @MainActor
    static func cardImage(title: String?, thumb: UIImage?, url: URL) -> UIImage {
        let w: CGFloat = 640, videoH: CGFloat = 360, barH: CGFloat = 92
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: videoH + barH), format: format).image { ctx in
            let cg = ctx.cgContext
            UIColor(white: 0.12, alpha: 1).setFill()
            cg.fill(CGRect(x: 0, y: 0, width: w, height: videoH + barH))
            if let t = thumb {
                // hqdefault 是 4:3 有黑邊：裁成 16:9 填滿
                let scale = max(w / t.size.width, videoH / t.size.height)
                let size = CGSize(width: t.size.width * scale, height: t.size.height * scale)
                cg.saveGState()
                cg.clip(to: CGRect(x: 0, y: 0, width: w, height: videoH))
                t.draw(in: CGRect(x: (w - size.width) / 2, y: (videoH - size.height) / 2, width: size.width, height: size.height))
                cg.restoreGState()
            } else {
                let text = "YouTube" as NSString
                let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 40, weight: .bold),
                                                            .foregroundColor: UIColor(white: 0.5, alpha: 1)]
                let s = text.size(withAttributes: attrs)
                text.draw(at: CGPoint(x: (w - s.width) / 2, y: videoH * 0.22), withAttributes: attrs)
            }
            // 播放鈕
            let button = CGRect(x: w / 2 - 50, y: videoH / 2 - 35, width: 100, height: 70)
            UIColor(red: 0.93, green: 0.11, blue: 0.14, alpha: 0.95).setFill()
            UIBezierPath(roundedRect: button, cornerRadius: 18).fill()
            let tri = UIBezierPath()
            tri.move(to: CGPoint(x: button.midX - 13, y: button.midY - 18))
            tri.addLine(to: CGPoint(x: button.midX + 20, y: button.midY))
            tri.addLine(to: CGPoint(x: button.midX - 13, y: button.midY + 18))
            tri.close()
            UIColor.white.setFill()
            tri.fill()
            // 標題
            let label = (title?.isEmpty == false ? title! : url.absoluteString) as NSString
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 26, weight: .semibold),
                                                        .foregroundColor: UIColor.white, .paragraphStyle: para]
            label.draw(with: CGRect(x: 20, y: videoH + 12, width: w - 40, height: barH - 20),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs, context: nil)
        }
    }
}

/// 浮動播放視窗：上面一條（拖著移動；⏱ 時間戳記、↗ 用 YouTube 開、✕ 關），下面影片，右下角拉大小（維持 16:9）
final class VideoPlayerPanel: UIView {
    let videoID: String
    var onTimestamp: ((String, Int) -> Void)?
    var onClose: (() -> Void)?
    var onCannotEmbed: ((String, Int) -> Void)?
    private let web: WKWebView
    private let bar = UIView()
    private let grip = UIImageView(image: UIImage(systemName: "arrow.up.left.and.arrow.down.right"))
    private(set) var current = 0
    private(set) var ready = false
    static let barHeight: CGFloat = 40
    nonisolated static let origin = "https://com.yuan.noteapp"

    init(videoID: String, start: Int) {
        self.videoID = videoID
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        // v12.17.20（使用者：按 YouTube 的全螢幕鈕跳「瀏覽器不支援全螢幕」）：打開元素全螢幕、子母畫面
        config.preferences.isElementFullscreenEnabled = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = true
        config.websiteDataStore = .default()                 // 網頁模式可以登入 YouTube，登入一次會記住
        // 網頁模式（v12.17.13）：watch 頁只留播放器，頁首、留言、推薦藏起來（window.__noteappFull＝顯示完整網頁，要登入時用）
        // v12.17.18（使用者：只想看影片，標題那些不要）：播放器固定填滿整個視窗，其他都看不到；人像鈕＝顯示完整網頁（登入用）
        let css = "#masthead-container,#secondary,#below,#comments,ytm-mobile-topbar-renderer,header,.mobile-topbar-header"
            + "{display:none!important}"
            + " html,body{background:#000!important;overflow:hidden!important}"
            + " #movie_player,#player-container-id,.player-container,#player.ytd-watch-flexy,#full-bleed-container"
            + "{position:fixed!important;top:0!important;left:0!important;width:100vw!important;height:100vh!important;"
            + "max-height:none!important;min-height:0!important;margin:0!important;padding:0!important;z-index:2147483646!important;background:#000!important}"
            + " #movie_player video,.player-container video{width:100vw!important;height:100vh!important;left:0!important;top:0!important;object-fit:contain!important}"
        let hide = WKUserScript(source: """
        (function(){ try {
          if (location.pathname.indexOf('/watch') !== 0) return;
          var s = document.createElement('style'); s.id = 'noteapp-style'; s.textContent = '\(css)';
          (document.head || document.documentElement).appendChild(s);
          if (window.__noteappFull) s.disabled = true;
        } catch (e) {} })();
        """, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        config.userContentController.addUserScript(hide)
        web = WKWebView(frame: .zero, configuration: config)
        super.init(frame: .zero)
        backgroundColor = .black
        layer.cornerRadius = 12
        layer.masksToBounds = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 14
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.layer.cornerRadius = 0
        web.clipsToBounds = true
        addSubview(web)
        bar.backgroundColor = UIColor(white: 0.14, alpha: 1)
        bar.layer.cornerRadius = 12
        bar.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        addSubview(bar)
        bar.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragPanel(_:))))
        let handle = UIImageView(image: UIImage(systemName: "line.3.horizontal"))
        handle.tintColor = UIColor(white: 0.6, alpha: 1)
        handle.frame = CGRect(x: 12, y: 10, width: 22, height: 20)
        handle.contentMode = .scaleAspectFit
        bar.addSubview(handle)
        let buttons: [(String, Selector)] = [("xmark", #selector(closeTapped)),
                                             ("arrow.up.forward.app", #selector(openTapped)),
                                             ("timer", #selector(stampTapped)),
                                             ("person.crop.circle", #selector(fullTapped)),   // 網頁模式：顯示完整網頁（登入）
                                             ("arrow.up.left.and.arrow.down.right", #selector(zoomTapped))]   // 放大到整個筆記本畫面／回原本大小
        for (i, item) in buttons.enumerated() {
            let b = UIButton(type: .system)
            b.setImage(UIImage(systemName: item.0), for: .normal)
            b.tintColor = .white
            b.tag = 100 + i
            b.addTarget(self, action: item.1, for: .touchUpInside)
            bar.addSubview(b)
        }
        grip.tintColor = UIColor(white: 1, alpha: 0.85)
        grip.backgroundColor = UIColor(white: 0, alpha: 0.45)
        grip.layer.cornerRadius = 8
        grip.contentMode = .center
        grip.isUserInteractionEnabled = true
        grip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resize(_:))))
        addSubview(grip)
        watchFullscreen()
        load(start: start)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 直接打開 YouTube 的嵌入網頁，帶 Referer（YouTube 2025 起要求 App 裡的嵌入要說明來源，不然出錯誤 152／153）
    private func load(start: Int) {
        var comps = URLComponents(string: "https://www.youtube-nocookie.com/embed/\(videoID)")!
        comps.queryItems = [URLQueryItem(name: "playsinline", value: "1"), URLQueryItem(name: "autoplay", value: "1"),
                            URLQueryItem(name: "rel", value: "0"), URLQueryItem(name: "start", value: "\(start)"),
                            URLQueryItem(name: "origin", value: Self.origin)]
        var r = URLRequest(url: comps.url!)
        r.setValue(Self.origin + "/", forHTTPHeaderField: "Referer")
        current = start
        web.load(r)
    }

    /// 網頁模式（v12.17.13）：這部影片禁止嵌入 → 同一個視窗改開 YouTube 自己的網頁（沒有嵌入限制，可以登入）
    private(set) var webMode = false
    private var fullPage = false

    func switchToWebPage() {
        guard !webMode else { return }
        webMode = true
        setNeedsLayout()
        var r = URLRequest(url: URL(string: "https://m.youtube.com/watch?v=\(videoID)&t=\(current)s")!)
        r.setValue("zh-TW,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        web.scrollView.isScrollEnabled = true
        web.load(r)
    }

    @objc private func fullTapped() {
        fullPage.toggle()
        let on = fullPage
        web.evaluateJavaScript("window.__noteappFull = \(on); var s = document.getElementById('noteapp-style'); if (s) { s.disabled = \(on); }", completionHandler: nil)
        bar.viewWithTag(103)?.tintColor = on ? .systemYellow : .white
    }

    /// 每 1.5 秒問一次網頁：看到第幾秒、有沒有錯誤（不用訊息通道，Swift 6 比較單純）
    private var poll: Timer?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        poll?.invalidate()
        poll = nil
        guard window != nil else { return }
        poll = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let panel = self else { return }
            Task { @MainActor in panel.ask() }
        }
    }

    private var reportedError = false

    private func ask() {
        let js = """
        var v = document.querySelector('video'); var e = document.querySelector('.ytp-error'); var code = 0;
        var shown = e && getComputedStyle(e).display !== 'none' && (e.innerText || '').trim().length > 0;
        var body = (document.body ? document.body.innerText : '') || '';
        if (!shown && /禁止在其他網站|無法播放影片|Video unavailable|Playback on other websites|not available/i.test(body) && location.host.indexOf('youtube-nocookie') >= 0) { shown = true; e = document.body; }
        if (shown) { var m = (e.innerText || '').match(/(\\d{3})/); code = m ? parseInt(m[1]) : 150; }
        return [v ? v.currentTime : 0, code, (e ? e.innerText : '').slice(0, 80)];
        """
        web.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { result in
            var t: Double = 0
            var err = 0
            var text = ""
            if case .success(let value) = result, let arr = value as? [Any], arr.count == 3 {
                t = (arr[0] as? NSNumber)?.doubleValue ?? 0
                err = (arr[1] as? NSNumber)?.intValue ?? 0
                text = arr[2] as? String ?? ""
            }
            let time = t
            let code = err
            let msg = text
            Task { @MainActor [weak self] in
                self?.errorText = msg
                self?.update(time: time, error: code)
            }
        }
    }

    private func update(time: Double, error code: Int) {
        if time > 0 {
            if Int(time) != current { StudyCenter.shared.moved() }   // 影片在播：看影片也算在念（v12.17.76）
            current = Int(time)
            ready = true
            YouTube.saveTime(videoID, current)
        }
        // 101、150、152、153：這部影片不能嵌入（或來源被擋）→ 改開 YouTube App
        if code != 0, !reportedError, !webMode, [101, 150, 152, 153].contains(code) {
            reportedError = true
            onCannotEmbed?(videoID, current)
            switchToWebPage()                                   // 同一個視窗改用 YouTube 網頁
        }
        lastError = code
    }

    private(set) var lastError = 0
    var errorText = ""

    func seek(to seconds: Int) {
        web.evaluateJavaScript("var v=document.querySelector('video'); if(v){ v.currentTime=\(seconds); v.play(); }", completionHandler: nil)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = Self.barHeight
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
        web.frame = CGRect(x: 0, y: h, width: bounds.width, height: bounds.height - h)
        bar.viewWithTag(103)?.isHidden = !webMode
        // 由右往左排；人像鈕只有網頁模式才有，藏起來時不佔位置
        var slot = 0
        for tag in [100, 101, 102, 104, 103] {
            guard let b = bar.viewWithTag(tag), !b.isHidden else { continue }
            slot += 1
            b.frame = CGRect(x: bounds.width - CGFloat(slot) * 44, y: 0, width: 44, height: h)
        }
        grip.frame = CGRect(x: bounds.width - 34, y: bounds.height - 34, width: 30, height: 30)
    }

    @objc private func dragPanel(_ g: UIPanGestureRecognizer) {
        guard let sv = superview else { return }
        let d = g.translation(in: sv)
        g.setTranslation(.zero, in: sv)
        var f = frame.offsetBy(dx: d.x, dy: d.y)
        f.origin.x = min(max(f.origin.x, -f.width + 80), sv.bounds.width - 80)
        f.origin.y = min(max(f.origin.y, 0), sv.bounds.height - Self.barHeight)
        frame = f
    }

    @objc private func resize(_ g: UIPanGestureRecognizer) {
        guard let sv = superview else { return }
        let d = g.translation(in: sv)
        g.setTranslation(.zero, in: sv)
        let w = min(max(frame.width + d.x, 240), sv.bounds.width)
        frame.size = CGSize(width: w, height: w * 9 / 16 + Self.barHeight)
    }

    /// 放大前的位置大小（nil＝沒有放大）
    private var frameBeforeZoom: CGRect?
    private var fullscreenWatch: NSKeyValueObservation?
    private var frameBeforeFullscreen: CGRect?

    /// 關掉（停播放、存秒數）
    func close() { closeTapped() }

    @objc private func zoomTapped() {
        guard let sv = superview else { return }
        let button = bar.viewWithTag(104) as? UIButton
        UIView.animate(withDuration: 0.25) {
            if let old = self.frameBeforeZoom {
                self.frame = old
                self.frameBeforeZoom = nil
                button?.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
            } else {
                self.frameBeforeZoom = self.frame
                // 放大＝填滿整個畫面（最上層，上面的標題列一定看得到，按 ✕ 或縮小鈕回來）
                self.frame = sv.bounds.inset(by: UIEdgeInsets(top: max(sv.safeAreaInsets.top, 20), left: 0, bottom: 0, right: 0))
                button?.setImage(UIImage(systemName: "arrow.down.right.and.arrow.up.left"), for: .normal)
            }
            self.layoutIfNeeded()
        }
    }

    /// 系統全螢幕進出：進去前記位置和秒數，出來後放回原本的位置
    func watchFullscreen() {
        fullscreenWatch = web.observe(\.fullscreenState, options: [.new]) { [weak self] web, _ in
            let state = web.fullscreenState
            Task { @MainActor in
                guard let self = self else { return }
                switch state {
                case .enteringFullscreen, .inFullscreen:
                    // v12.17.22（使用者：進了全螢幕跳不出來）：不用系統的全螢幕，改成自己的「放大到整個畫面」
                    // （最上層、標題列看得到，✕ 或縮小鈕就能回來）
                    if self.current > 0 { YouTube.saveTime(self.videoID, self.current) }
                    self.web.closeAllMediaPresentations { }
                    if self.frameBeforeZoom == nil { self.zoomTapped() }
                case .notInFullscreen:
                    if let f = self.frameBeforeFullscreen {
                        self.frame = f
                        self.frameBeforeFullscreen = nil
                        self.setNeedsLayout()
                    }
                    if self.current > 0 { YouTube.saveTime(self.videoID, self.current) }
                default: break
                }
            }
        }
    }

    @objc private func closeTapped() {
        if current > 0 { YouTube.saveTime(videoID, current) }
        // v12.17.18（使用者：關掉了還繼續播）：先停掉網頁裡的播放、換成空白頁，再拿掉視窗
        poll?.invalidate()
        poll = nil
        web.evaluateJavaScript("document.querySelectorAll('video,audio').forEach(function(v){ try { v.pause(); v.src=''; } catch(e){} });", completionHandler: nil)
        web.pauseAllMediaPlayback(completionHandler: nil)
        web.closeAllMediaPresentations(completionHandler: nil)
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
        onClose?()
    }

    override func removeFromSuperview() {
        web.pauseAllMediaPlayback(completionHandler: nil)
        super.removeFromSuperview()
    }

    @objc private func openTapped() {
        UIApplication.shared.open(YouTube.watchURL(videoID, at: current))
    }

    @objc private func stampTapped() {
        onTimestamp?(videoID, current)
    }
}
