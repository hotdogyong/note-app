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
        var comps = URLComponents(string: "https://www.youtube.com/oembed")!
        comps.queryItems = [URLQueryItem(name: "url", value: url.absoluteString), URLQueryItem(name: "format", value: "json")]
        guard let api = comps.url else { return nil }
        var request = URLRequest(url: api)
        request.timeoutInterval = 6
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let title = json["title"] as? String ?? "YouTube 影片"
        var thumb: UIImage?
        if let id = videoID(url), let t = URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg") ?? (json["thumbnail_url"] as? String).flatMap(URL.init) {
            var r = URLRequest(url: t)
            r.timeoutInterval = 6
            if let (img, _) = try? await URLSession.shared.data(for: r) { thumb = UIImage(data: img) }
        }
        return (title, thumb)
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
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = true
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
                                             ("timer", #selector(stampTapped))]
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
        load(start: start)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func load(start: Int) {
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <style>html,body{margin:0;padding:0;background:#000;height:100%;overflow:hidden}#p{position:absolute;left:0;top:0;width:100%;height:100%}</style>
        </head><body><div id="p"></div>
        <script>
        var player=null;
        window.__t=0; window.__err=0;
        function onYouTubeIframeAPIReady(){
          player=new YT.Player('p',{host:'https://www.youtube-nocookie.com',videoId:'\(videoID)',
            playerVars:{playsinline:1,start:\(start),rel:0,origin:'\(Self.origin)'},
            events:{onReady:function(e){ e.target.playVideo(); },
                    onError:function(e){ window.__err=e.data; }}});
          setInterval(function(){ if(player&&player.getCurrentTime){ window.__t=player.getCurrentTime(); } },1000);
        }
        function seekTo(s){ if(player&&player.seekTo){ player.seekTo(s,true); player.playVideo(); } }
        </script>
        <script src="https://www.youtube.com/iframe_api"></script>
        </body></html>
        """
        current = start
        web.loadHTMLString(html, baseURL: URL(string: Self.origin + "/"))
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
        web.callAsyncJavaScript("return [window.__t || 0, window.__err || 0];", arguments: [:], in: nil, in: .page) { result in
            var t: Double = 0
            var err = 0
            if case .success(let value) = result, let arr = value as? [Any], arr.count == 2 {
                t = (arr[0] as? NSNumber)?.doubleValue ?? 0
                err = (arr[1] as? NSNumber)?.intValue ?? 0
            }
            let time = t
            let code = err
            Task { @MainActor [weak self] in self?.update(time: time, error: code) }
        }
    }

    private func update(time: Double, error code: Int) {
        if time > 0 {
            current = Int(time)
            ready = true
            YouTube.saveTime(videoID, current)
        }
        // 101、150、152、153：這部影片不能嵌入（或來源被擋）→ 改開 YouTube App
        if code != 0, !reportedError, [101, 150, 152, 153].contains(code) {
            reportedError = true
            onCannotEmbed?(videoID, current)
        }
        lastError = code
    }

    private(set) var lastError = 0

    func seek(to seconds: Int) {
        web.evaluateJavaScript("seekTo(\(seconds))", completionHandler: nil)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = Self.barHeight
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
        web.frame = CGRect(x: 0, y: h, width: bounds.width, height: bounds.height - h)
        for i in 0 ..< 3 {
            bar.viewWithTag(100 + i)?.frame = CGRect(x: bounds.width - CGFloat(i + 1) * 44, y: 0, width: 44, height: h)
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

    @objc private func closeTapped() {
        if current > 0 { YouTube.saveTime(videoID, current) }
        onClose?()
    }

    @objc private func openTapped() {
        UIApplication.shared.open(YouTube.watchURL(videoID, at: current))
    }

    @objc private func stampTapped() {
        onTimestamp?(videoID, current)
    }
}
