import UIKit
import WebKit
import CryptoKit

// HTMLCard.swift（v12.17.66，使用者：白板可以貼上 Claude 對話回覆的 HTML）
// ・貼上（長按 →「貼上」）的是 HTML 原始碼（對話裡的圖解、互動小工具、artifact 的 HTML、SVG）→ 排版好的卡片。
//   卡片就是一張圖（ImageBox，url = "htmlcard:<編號>"，深色版後面多 "#d"），可以移動、拉大小、複製、跟別的東西一起匯出。
// ・點卡片＝選取（移動、改名、換顏色）；點右下角（v12.17.81）：開一個浮動視窗，裡面是真的網頁，按鈕、滑桿都能操作；相機鈕把操作後的樣子換到卡片上。
// ・原始碼存在 _App資料/HTML卡片/<編號>.html（編號 = 內容的雜湊），全部筆記本共用：複製、搬卡片、歷史版本都不用另外搬檔案。
// ・Claude 的小工具只有一小段（沒有 <html>），顏色、按鈕樣子、c-blue 這些類別、箭頭都靠它的外殼給 → 這裡補一份一樣的外殼。
// ・安全：網頁讀不到筆記；只能從幾個常用的函式庫網站載入程式，不能自己跳到別的網頁；資料不留在 App 裡。

enum HTMLCard {
    static let prefix = "htmlcard:"
    /// 小工具的版面寬（Claude 的小工具照 680 點寬設計，左右各 16）
    static let widgetWidth: CGFloat = 712
    static let documentWidth: CGFloat = 900
    static let baseURL = URL(string: "https://card.noteapp.invalid/")!

    // MARK: 存、讀

    static var folder: URL { Store.systemDir.appendingPathComponent("HTML卡片", isDirectory: true) }

    /// 卡片的編號、是不是深色版；不是 HTML 卡片就 nil
    static func parse(_ url: String?) -> (id: String, dark: Bool)? {
        guard let url = url, url.hasPrefix(prefix) else { return nil }
        var id = String(url.dropFirst(prefix.count))
        let dark = id.hasSuffix("#d")
        if dark { id = String(id.dropLast(2)) }
        guard isID(id) else { return nil }
        return (id, dark)
    }

    static func link(_ id: String, dark: Bool) -> String { prefix + id + (dark ? "#d" : "") }

    static func isID(_ s: String) -> Bool { s.count == 24 && s.allSatisfy { $0.isHexDigit } }

    /// 存原始碼，回傳編號；寫不進去（空間不夠）回 nil
    static func save(_ source: String) -> String? {
        let data = Data(source.utf8)
        let id = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
        let file = folder.appendingPathComponent(id + ".html")
        if FileManager.default.fileExists(atPath: file.path) { return id }
        Store.ensureDir(folder)
        do {
            try data.write(to: file, options: .atomic)
            return id
        } catch {
            Store.reportWriteFailure(error)
            return nil
        }
    }

    static func source(_ id: String) -> String? {
        guard isID(id) else { return nil }
        return try? String(contentsOf: folder.appendingPathComponent(id + ".html"), encoding: .utf8)
    }

    // MARK: 認出 HTML

    private static let knownTags: Set<String> = [
        "html", "head", "body", "div", "svg", "style", "section", "main", "article", "script", "table", "h1", "h2", "h3", "h4",
        "p", "span", "ul", "ol", "dl", "button", "canvas", "figure", "header", "footer", "nav", "aside", "form", "label",
        "details", "input", "link", "meta", "title", "img", "pre", "blockquote", "center", "fieldset"
    ]

    /// 剪貼簿的字是不是一整段 HTML／SVG 原始碼；是的話回傳去掉 ``` 外殼的原始碼。
    /// 要整段都是（開頭是認得的標籤、結尾是 >），一般文字裡夾幾個標籤的不算
    static func source(from text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("\u{FEFF}") { s.removeFirst() }
        if s.hasPrefix("```") {
            guard s.hasSuffix("```"), let nl = s.firstIndex(of: "\n") else { return nil }
            let lang = s[s.index(s.startIndex, offsetBy: 3) ..< nl].trimmingCharacters(in: .whitespaces).lowercased()
            guard ["", "html", "svg", "xml"].contains(lang) else { return nil }
            let body = s[s.index(after: nl)...].dropLast(3)
            guard !body.contains("\n```") else { return nil }              // 好幾段程式：不是一整段 HTML
            s = body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard s.count >= 40, s.utf8.count < 4_000_000, s.hasPrefix("<"), s.hasSuffix(">"), s.contains("</") else { return nil }
        // 前面可以有 <?xml …?>、註解、<!DOCTYPE …>
        var rest = Substring(s)
        while true {
            rest = rest.drop(while: { $0.isWhitespace })
            if rest.hasPrefix("<!--"), let e = rest.range(of: "-->") { rest = rest[e.upperBound...]; continue }
            if rest.hasPrefix("<?"), let e = rest.range(of: "?>") { rest = rest[e.upperBound...]; continue }
            if rest.prefix(12).lowercased().hasPrefix("<!doctype"), let e = rest.firstIndex(of: ">") { rest = rest[rest.index(after: e)...]; continue }
            break
        }
        guard rest.first == "<" else { return nil }
        let tag = rest.dropFirst().prefix(while: { $0.isLetter || $0.isNumber }).lowercased()
        guard knownTags.contains(tag) else { return nil }
        return s
    }

    /// 一則回覆拆開的一段：文字，或 HTML（raw＝連 ``` 的原文）
    enum Part { case text(String), html(String, raw: String) }

    /// 整則回覆裡夾著 ```html／svg 程式碼 → 照順序拆成文字和 HTML；沒有夾就 nil
    static func split(_ text: String) -> [Part]? {
        guard text.contains("```") else { return nil }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var parts: [Part] = []
        var words: [String] = []
        var found = false
        func flush() {
            let t = HTMLListText.tidyBlankLines(words.joined(separator: "\n")).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { parts.append(.text(t)) }
            words = []
        }
        var i = 0
        while i < lines.count {
            let head = lines[i].trimmingCharacters(in: .whitespaces)
            if head.hasPrefix("```"),
               let end = lines[(i + 1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "```" }) {
                let raw = ([head] + lines[(i + 1) ..< end] + ["```"]).joined(separator: "\n")
                if let source = source(from: raw) {
                    flush()
                    parts.append(.html(source, raw: raw))
                    found = true
                } else {
                    words += lines[i ... end]                        // 別的程式碼：留在文字裡
                }
                i = end + 1
                continue
            }
            words.append(lines[i])
            i += 1
        }
        flush()
        return found ? parts : nil
    }

    /// 完整的網頁（有自己的 <html>／<body>）；不是的話是一小段，要套外殼
    static func isDocument(_ source: String) -> Bool {
        source.range(of: "<!doctype html|<html[\\s>]|<body[\\s>]", options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func title(_ source: String) -> String {
        for tag in ["title", "h1", "h2", "h3"] {
            guard let r = source.range(of: "<\(tag)(\\s[^>]*)?>[\\s\\S]*?</\(tag)>", options: [.regularExpression, .caseInsensitive]) else { continue }
            var t = source[r].replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            for (k, v) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
                t = t.replacingOccurrences(of: k, with: v)
            }
            t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { return String(t.prefix(60)) }
        }
        // 沒有標題（v12.17.81）：用網頁裡第一段看得到的字
        let plain = source.replacingOccurrences(of: "<(script|style|head)[\\s>][\\s\\S]*?</\\1>|<!--[\\s\\S]*?-->", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]*>|&[a-z#0-9]+;", with: "\n", options: [.regularExpression, .caseInsensitive])
        for line in plain.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.count >= 2, t.contains(where: { $0.isLetter }) { return String(t.prefix(30)) }
        }
        return "HTML 卡片"
    }

    // MARK: 組成網頁

    private static let hosts = "https://cdnjs.cloudflare.com https://cdn.jsdelivr.net https://unpkg.com https://esm.sh"
        + " https://fonts.googleapis.com https://fonts.gstatic.com https://code.jquery.com https://cdn.tailwindcss.com"
        + " https://cdn.plot.ly https://d3js.org"

    private static var headExtras: String {
        """
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' blob: \(hosts); \
        style-src 'unsafe-inline' \(hosts); font-src data: \(hosts); img-src data: blob: https:; media-src data: blob: https:; \
        connect-src data: blob: \(hosts); worker-src blob:; form-action 'none'">
        <script>
        window.sendPrompt = function (t) { location.href = 'noteapp-prompt:' + encodeURIComponent(String(t == null ? '' : t)); };
        window.openLink = function (u) { location.href = 'noteapp-link:' + encodeURIComponent(String(u == null ? '' : u)); };
        </script>
        """
    }

    /// 不連外面的函式庫（v12.17.68：網路卡住時的最後一招）：外面的檔案直接擋掉，網頁才不會一直等
    static func offlinePage(_ source: String, dark: Bool) -> String {
        let mark = "<meta http-equiv=\"Content-Security-Policy\""
        let html = page(source, dark: dark)
        guard let r = html.range(of: mark) else { return html }
        let block = mark + " content=\"default-src 'unsafe-inline' 'unsafe-eval' data: blob:\">"
        return html.replacingCharacters(in: r, with: block + mark)
    }

    static func page(_ source: String, dark: Bool) -> String {
        let hasViewport = source.range(of: "name=[\"']?viewport", options: [.regularExpression, .caseInsensitive]) != nil
        let viewport = hasViewport ? "" : "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
        if isDocument(source) {
            let extra = viewport + headExtras
            for pattern in ["<head(\\s[^>]*)?>", "<html(\\s[^>]*)?>", "<!doctype[^>]*>"] {
                if let r = source.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                    return source[..<r.upperBound] + extra + source[r.upperBound...]
                }
            }
            return "<!DOCTYPE html>" + extra + source
        }
        var body = source
        if let r = body.range(of: "^\\s*<\\?xml[^>]*\\?>", options: .regularExpression) { body.removeSubrange(r) }
        let icons = body.contains("ti-")
            ? "<link rel=\"stylesheet\" href=\"https://cdn.jsdelivr.net/npm/@tabler/icons-webfont@3/dist/tabler-icons.min.css\">" : ""
        return """
        <!DOCTYPE html><html lang="zh-Hant" data-mode="\(dark ? "dark" : "light")"><head><meta charset="utf-8">
        \(viewport)\(headExtras)\(icons)<style>\(shellCSS(dark: dark))</style></head><body><div id="__w">
        \(body)
        </div>
        <svg width="0" height="0" style="position:absolute" aria-hidden="true"><defs><marker id="arrow" viewBox="0 0 10 10" refX="8" refY="5" \
        markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M2 1L8 5L2 9" fill="none" stroke="var(--s)" stroke-width="1.5" \
        stroke-linecap="round" stroke-linejoin="round"/></marker></defs></svg>
        <script>\(arrowJS)</script></body></html>
        """
    }

    /// 箭頭的顏色跟著線：照每條線的顏色各做一個箭頭
    private static let arrowJS = """
    (function () {
      function fix() {
        var base = document.getElementById('arrow'); if (!base) return;
        document.querySelectorAll('[marker-end="url(#arrow)"],[marker-start="url(#arrow)"]').forEach(function (el) {
          var c = getComputedStyle(el).stroke; if (!c || c === 'none') return;
          var id = 'arrow-' + c.replace(/[^a-z0-9]/gi, '');
          if (!document.getElementById(id)) {
            var m = base.cloneNode(true); m.id = id;
            m.querySelectorAll('path').forEach(function (p) { p.setAttribute('stroke', c); });
            base.parentNode.appendChild(m);
          }
          ['marker-end', 'marker-start'].forEach(function (a) { if (el.getAttribute(a) === 'url(#arrow)') el.setAttribute(a, 'url(#' + id + ')'); });
        });
      }
      fix(); setTimeout(fix, 400);
    })();
    """

    /// 顏色：50、100、200、600、800
    private static let ramps: [(String, String, String, String, String, String)] = [
        ("purple", "#EEEDFE", "#CECBF6", "#AFA9EC", "#534AB7", "#3C3489"),
        ("teal", "#E1F5EE", "#9FE1CB", "#5DCAA5", "#0F6E56", "#085041"),
        ("coral", "#FAECE7", "#F5C4B3", "#F0997B", "#993C1D", "#712B13"),
        ("pink", "#FBEAF0", "#F4C0D1", "#ED93B1", "#993556", "#72243E"),
        ("gray", "#EFEFEF", "#D1D1D1", "#B3B3B3", "#5E5E5E", "#444444"),
        ("blue", "#E6F1FB", "#B5D4F4", "#85B7EB", "#185FA5", "#0C447C"),
        ("green", "#EAF3DE", "#C0DD97", "#97C459", "#3B6D11", "#27500A"),
        ("amber", "#FAEEDA", "#FAC775", "#EF9F27", "#854F0B", "#633806"),
        ("red", "#FCEBEB", "#F7C1C1", "#F09595", "#A32D2D", "#791F1F")
    ]

    private static func shellCSS(dark: Bool) -> String {
        let vars = dark ? """
        color-scheme:dark;--surface-0:#0b0b0b;--surface-1:#191919;--surface-2:#262626;--surface-3:#2c2c2c;--surface-popover:#303030;--surface-panel:#262626;
        --bg-neutral:rgba(255,255,255,.08);--bg-accent:#0C447C;--bg-danger:#501313;--bg-success:#173404;--bg-warning:#412402;--bg-pro:#26215C;
        --text-primary:rgba(255,255,255,.93);--text-secondary:rgba(255,255,255,.62);--text-muted:#9a9a9a;--text-disabled:rgba(255,255,255,.35);
        --text-accent:#85B7EB;--text-danger:#F09595;--text-success:#97C459;--text-warning:#EF9F27;--text-pro:#AFA9EC;
        --border:rgba(255,255,255,.12);--border-strong:rgba(255,255,255,.24);--border-stronger:rgba(255,255,255,.4);
        --border-accent:#378ADD;--border-danger:#E24B4A;--border-success:#639922;--border-warning:#BA7517;
        --fill-primary:#efefef;--fill-primary-hover:#d7d7d7;--on-primary:#191919;--fill-secondary:rgba(255,255,255,.15);--fill-secondary-hover:rgba(255,255,255,.21);
        --fill-ghost-hover:rgba(255,255,255,.075);--fill-ghost-selected:rgba(255,255,255,.15);--fill-field:rgba(255,255,255,.06);--fill-control:rgba(255,255,255,.12);
        --s:#b8b8b8;--page:#1c1c1c;
        """ : """
        color-scheme:light;--surface-0:#f5f5f4;--surface-1:#fafaf9;--surface-2:#ffffff;--surface-3:#ffffff;--surface-popover:#ffffff;--surface-panel:#ffffff;
        --bg-neutral:rgba(11,11,11,.05);--bg-accent:#E6F1FB;--bg-danger:#FCEBEB;--bg-success:#EAF3DE;--bg-warning:#FAEEDA;--bg-pro:#EEEDFE;
        --text-primary:rgba(11,11,11,.92);--text-secondary:rgba(11,11,11,.62);--text-muted:#7b7b7b;--text-disabled:rgba(11,11,11,.35);
        --text-accent:#185FA5;--text-danger:#A32D2D;--text-success:#3B6D11;--text-warning:#854F0B;--text-pro:#534AB7;
        --border:rgba(11,11,11,.1);--border-strong:rgba(11,11,11,.22);--border-stronger:rgba(11,11,11,.4);
        --border-accent:#378ADD;--border-danger:#E24B4A;--border-success:#639922;--border-warning:#BA7517;
        --fill-primary:#191919;--fill-primary-hover:#3c3c3c;--on-primary:#ffffff;--fill-secondary:rgba(11,11,11,.05);--fill-secondary-hover:rgba(11,11,11,.08);
        --fill-ghost-hover:rgba(11,11,11,.05);--fill-ghost-selected:rgba(11,11,11,.1);--fill-field:rgba(11,11,11,.03);--fill-control:rgba(11,11,11,.08);
        --s:#5a5a5a;--page:#ffffff;
        """
        var colors = ""
        for (name, c50, c100, c200, c600, c800) in ramps {
            let g = "c-" + name
            let shapes = ["rect", "circle", "ellipse"].map { ".\(g)>\($0),\($0).\(g)" }.joined(separator: ",")
            colors += "\(shapes){fill:\(dark ? c800 : c50);stroke:\(dark ? c200 : c600)}"
            colors += ".\(g)>.t,.\(g)>.th{fill:\(dark ? c100 : c800)}.\(g)>.ts{fill:\(dark ? c200 : c600)}"
            colors += "text.\(g){fill:\(dark ? c100 : c800)}"
        }
        return ":root{" + vars + """
        --bg2:var(--surface-1);--p:var(--text-primary);--t:var(--text-muted);--b:var(--border-strong);
        --fill-accent:#378ADD;--fill-accent-hover:#185FA5;--on-accent:#fff;--fill-danger:#E24B4A;--on-danger:#fff;--fill-success:#639922;--on-success:#fff;
        --fill-warning:#EF9F27;--on-warning:#412402;--fill-brand:#D97757;--on-brand:#fff;--fill-pro:#7F77DD;--on-pro:#fff;
        --font-sans:"anthropic-sans",-apple-system,"PingFang TC",sans-serif;--font-voice:"New York","Songti TC",serif;--font-mono:ui-monospace,Menlo,monospace;
        --radius:8px;--h-control:36px;--pad-sm:8px;--pad-md:12px;--pad-lg:16px;--pad-xl:24px;--gap-xs:4px;--gap-sm:8px;--gap-md:12px;--gap-lg:16px;--gap-xl:24px;
        --font-size-caption:12px;--font-size-footnote:13px;--font-size-body:14px;--font-size-prose:16px;--font-size-code:13px;--font-size-heading:16px;--font-size-title:18px;--font-size-display:28px;
        --shadow-sm:0 1px 2px rgba(0,0,0,.08);--shadow-md:0 2px 8px rgba(0,0,0,.1);--shadow-lg:0 8px 24px rgba(0,0,0,.14);--shadow-popover:0 8px 24px rgba(0,0,0,.12);
        --dur-fast:.1s;--dur-snap:.15s;--dur-base:.2s;--ease-out:ease-out}
        *{box-sizing:border-box}
        html,body{margin:0;background:var(--page);color:var(--text-primary);font:400 16px/1.7 var(--font-sans);-webkit-text-size-adjust:100%}
        #__w{padding:16px;display:flow-root}
        #__w>svg{display:block;max-width:100%}
        h1,h2,h3,h4{font-weight:500;color:var(--text-primary);line-height:1.35;margin:0 0 .6em}h1{font-size:22px}h2{font-size:18px}h3{font-size:16px}h4{font-size:15px}
        a{color:var(--text-accent)}code,pre{font-family:var(--font-mono);font-size:.88em}
        table{border-collapse:collapse}
        .sr-only{position:absolute;width:1px;height:1px;overflow:hidden;clip-path:inset(50%);white-space:nowrap}
        button{font:400 14px/1.4 var(--font-sans);color:var(--text-primary);background:transparent;border:.5px solid var(--border-strong);border-radius:var(--radius);padding:7px 14px;cursor:pointer}
        button:active{transform:scale(.98)}button:disabled{opacity:.5}
        input,select,textarea{font:400 14px/1.4 var(--font-sans);color:var(--text-primary)}
        input:not([type]),input[type=text],input[type=number],input[type=search],input[type=email],input[type=date],input[type=time],select{height:36px;padding:0 10px;
        background:var(--surface-2);border:.5px solid var(--border-strong);border-radius:var(--radius)}
        textarea{padding:8px 10px;background:var(--surface-2);border:.5px solid var(--border-strong);border-radius:var(--radius)}
        input[type=range]{-webkit-appearance:none;appearance:none;height:22px;background:transparent;padding:0;margin:0}
        input[type=range]::-webkit-slider-runnable-track{height:4px;border-radius:2px;background:var(--border-strong)}
        input[type=range]::-webkit-slider-thumb{-webkit-appearance:none;width:18px;height:18px;margin-top:-7px;border-radius:50%;background:var(--surface-2);border:.5px solid var(--border-stronger);box-shadow:0 1px 3px rgba(0,0,0,.25)}
        svg text{font-family:var(--font-sans)}
        .t{font-size:14px;fill:var(--text-primary)}.th{font-size:14px;font-weight:500;fill:var(--text-primary)}.ts{font-size:12px;fill:var(--text-secondary)}
        .box{fill:var(--surface-1);stroke:var(--border-strong)}.node{cursor:pointer}
        .arr{stroke:var(--s);stroke-width:1.5;fill:none}.leader{stroke:var(--text-muted);stroke-width:.5;stroke-dasharray:3 3;fill:none}
        """ + colors
    }

    // MARK: 網頁

    /// 一個關得緊緊的網頁：不留資料，不能自己換頁
    @MainActor
    static func makeWebView(dark: Bool, frame: CGRect) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame: frame, configuration: config)
        web.overrideUserInterfaceStyle = dark ? .dark : .light
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.insetsLayoutMarginsFromSafeArea = false
        web.scrollView.topEdgeEffect.isHidden = true
        web.scrollView.bottomEdgeEffect.isHidden = true
        web.allowsLinkPreview = false
        return web
    }

    /// 存成卡片的圖：圓角、淡淡的邊
    static func rounded(_ image: UIImage, dark: Bool) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = false
        let rect = CGRect(origin: .zero, size: image.size)
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            UIBezierPath(roundedRect: rect, cornerRadius: 12).addClip()
            image.draw(in: rect)
            let line = UIBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 11.5)
            line.lineWidth = 1
            (dark ? UIColor(white: 1, alpha: 0.18) : UIColor(white: 0, alpha: 0.14)).setStroke()
            line.stroke()
        }
    }
}

/// 等一件事做完，超過時間就算了（網頁裡的程式可能卡死）
@MainActor
private final class OnceWait<T: Sendable> {
    private var cont: CheckedContinuation<T?, Never>?
    func finish(_ value: T?) {
        cont?.resume(returning: value)
        cont = nil
    }
    func wait(_ seconds: Double, start: () -> Void) async -> T? {
        await withCheckedContinuation { c in
            cont = c
            start()
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { self.finish(nil) }
        }
    }
}

/// 網頁只能停在卡片這一頁：連結、sendPrompt、openLink 交給外面決定，其他換頁一律不准
@MainActor
final class HTMLCardGate: NSObject, WKNavigationDelegate {
    private(set) var finished = false
    private(set) var failed = false
    private(set) var blocked: [String] = []
    private var started = false
    var onLink: ((URL, Bool) -> Void)?                 // 網址、是不是使用者自己點的連結
    var onPrompt: ((String) -> Void)?
    var onCrash: (() -> Void)?

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        let main = action.targetFrame?.isMainFrame ?? true
        if main, !started {                                          // 第一次一定是我們自己載入的
            started = true
            return decisionHandler(.allow)
        }
        if main, url.fragment != nil, url.absoluteString.hasPrefix(HTMLCard.baseURL.absoluteString + "#") {
            return decisionHandler(.allow)                           // 同一頁裡跳段落
        }
        if !main, url.scheme == "about" { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        blocked.append(url.absoluteString)
        let raw = url.absoluteString
        if raw.hasPrefix("noteapp-prompt:") {
            onPrompt?(String(raw.dropFirst("noteapp-prompt:".count)).removingPercentEncoding ?? "")
        } else if raw.hasPrefix("noteapp-link:") {
            if let u = URL(string: String(raw.dropFirst("noteapp-link:".count)).removingPercentEncoding ?? "") { onLink?(u, false) }
        } else if action.navigationType == .linkActivated {
            onLink?(url, true)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finished = true }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if !finished { failed = true }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failed = true
        onCrash?()
    }
}

/// 在看不到的地方把 HTML 排好、拍成圖（一次一張）
@MainActor
final class HTMLCardRenderer {
    static let shared = HTMLCardRenderer()
    private var busy = false
    private var queue: [CheckedContinuation<Void, Never>] = []
    private(set) var steps: [String] = []               // 每一步花多久（自動測試看）
    private(set) var lastBlocked: [String] = []         // 自動測試看：網頁想跳去哪裡被擋下來

    var pretendTimeouts = 0                             // 自動測試：假裝前幾次逾時

    /// 排版拍照。v12.17.68：第一次常常只是網頁還沒啟動好（或網路卡住），以前就直接放棄、整段變成原始碼。
    /// 現在逾時、拍不到就換一個新的網頁再試；第三次不等外面的函式庫，至少版面和圖會出來
    func snapshot(_ source: String, dark: Bool) async -> UIImage? {
        if busy { await withCheckedContinuation { queue.append($0) } }
        busy = true
        defer {
            if queue.isEmpty { busy = false } else { queue.removeFirst().resume() }
        }
        steps = []
        for (i, limit) in [10.0, 12.0, 8.0].enumerated() {
            if i > 0 { steps.append(i == 1 ? "再試一次" : "不等函式庫再試") }
            if let image = await attempt(source, dark: dark, limit: limit, first: i == 0, offline: i == 2) { return image }
        }
        return nil
    }

    private func attempt(_ source: String, dark: Bool, limit seconds: Double, first: Bool, offline: Bool) async -> UIImage? {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first else { return nil }
        let document = HTMLCard.isDocument(source)
        var width = document ? HTMLCard.documentWidth : HTMLCard.widgetWidth
        let web = HTMLCard.makeWebView(dark: dark, frame: CGRect(x: 0, y: 160, width: width, height: document ? 700 : 400))
        web.isUserInteractionEnabled = false
        web.scrollView.isScrollEnabled = false
        let gate = HTMLCardGate()
        web.navigationDelegate = gate
        window.insertSubview(web, at: 0)                 // 最底層：被 App 畫面蓋住
        defer {
            lastBlocked = gate.blocked
            web.stopLoading()
            web.navigationDelegate = nil
            web.removeFromSuperview()
        }
        let t0 = CACurrentMediaTime()
        func step(_ name: String) { steps.append(String(format: "%@ %.1f 秒", name, CACurrentMediaTime() - t0)) }
        web.loadHTMLString(offline ? HTMLCard.offlinePage(source, dark: dark) : HTMLCard.page(source, dark: dark), baseURL: HTMLCard.baseURL)
        let limit = Date().addingTimeInterval(seconds)   // 函式庫載入太慢：第一次逾時就重來，之後照現在的樣子拍
        while !gate.finished, !gate.failed, Date() < limit { try? await Task.sleep(nanoseconds: 80_000_000) }
        step(gate.failed ? "載入失敗" : (gate.finished ? "載入好" : "載入逾時"))
        if gate.failed { return nil }
        if pretendTimeouts > 0 { pretendTimeouts -= 1; step("假裝逾時"); return nil }
        if first, !gate.finished { return nil }
        guard var size = await measure(web, settle: 1200) else { step("量不到"); return nil }
        if size.width > width + 4 {                      // 內容比較寬：放寬再排一次
            width = min(size.width, 1400)
            web.frame.size.width = width
            guard let again = await measure(web, settle: 300) else { return nil }
            size = again
        }
        step("量好 \(Int(size.width))×\(Int(size.height))")
        let height = min(max(size.height, 40), 4000)
        web.frame.size.height = height
        _ = await measure(web, settle: 250)
        if gate.failed { return nil }
        guard let image = await Self.shoot(web) else { step("拍不到"); return nil }
        step("拍好")
        return HTMLCard.rounded(image, dark: dark)
    }

    /// 等字型、圖表畫好，量內容多大
    private func measure(_ web: WKWebView, settle: Int) async -> CGSize? {
        let js = """
        await Promise.race([document.fonts ? document.fonts.ready : 0, new Promise(function (r) { setTimeout(r, 2500); })]);
        await new Promise(function (r) { setTimeout(r, \(settle)); });
        var w = document.getElementById('__w'), de = document.documentElement, h = 0;
        if (w) { h = w.getBoundingClientRect().bottom; }
        else if (document.body) {
          var b = document.body, cs = getComputedStyle(b);
          h = b.getBoundingClientRect().bottom + (parseFloat(cs.marginBottom) || 0);
          Array.prototype.forEach.call(b.children, function (c) { h = Math.max(h, c.getBoundingClientRect().bottom); });
        }
        if (de.scrollHeight > window.innerHeight + 1) h = Math.max(h, w ? h : de.scrollHeight);
        return [Math.ceil(de.scrollWidth), Math.ceil(h)];
        """
        let once = OnceWait<CGSize>()
        return await once.wait(8) {
            web.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { result in
                var size: CGSize?
                if case .success(let value) = result, let a = value as? [NSNumber], a.count == 2 {
                    size = CGSize(width: a[0].doubleValue, height: a[1].doubleValue)
                }
                let found = size
                Task { @MainActor in once.finish(found) }
            }
        }
    }

    /// 拍現在看得到的樣子
    static func shoot(_ web: WKWebView) async -> UIImage? {
        let once = OnceWait<UIImage>()
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        return await once.wait(8) {
            web.takeSnapshot(with: config) { image, _ in
                Task { @MainActor in once.finish(image) }
            }
        }
    }
}

/// 點卡片打開的浮動視窗：真的網頁，可以操作。上面一條拖著移動，右下角拉大小
final class HTMLCardPanel: UIView {
    let imageID: UUID
    private(set) var dark: Bool
    private let source: String
    private var web: WKWebView
    private var gate = HTMLCardGate()
    private let bar = UIView()
    private let titleLabel = UILabel()
    private let grip = UIImageView(image: UIImage(systemName: "arrow.up.left.and.arrow.down.right"))
    private var frameBeforeZoom: CGRect?
    private var crashed = false
    static let barHeight: CGFloat = 40
    var onClose: (() -> Void)?
    var onUpdate: ((UIImage, Bool) -> Void)?             // 相機：把現在的樣子換到卡片上
    var onMessage: ((String, String) -> Void)?

    init(imageID: UUID, source: String, dark: Bool, title: String) {
        self.imageID = imageID
        self.source = source
        self.dark = dark
        web = HTMLCard.makeWebView(dark: dark, frame: .zero)
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.14, alpha: 1)
        layer.cornerRadius = 12
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 14
        bar.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragPanel(_:))))
        addSubview(bar)
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .white
        bar.addSubview(titleLabel)
        let buttons: [(String, String, Selector)] = [
            ("xmark", "關閉", #selector(closeTapped)),
            ("arrow.up.left.and.arrow.down.right", "放大", #selector(zoomTapped)),
            ("camera", "把現在的樣子換到卡片上", #selector(shootTapped)),
            ("circle.lefthalf.filled", "深色／淺色", #selector(themeTapped)),
            ("doc.on.doc", "拷貝原始碼", #selector(copyTapped)),
            ("arrow.clockwise", "重新載入", #selector(reload))
        ]
        for (i, item) in buttons.enumerated() {
            let b = UIButton(type: .system)
            b.setImage(UIImage(systemName: item.0), for: .normal)
            b.accessibilityLabel = item.1
            b.tintColor = .white
            b.tag = 100 + i
            b.addTarget(self, action: item.2, for: .touchUpInside)
            bar.addSubview(b)
        }
        grip.tintColor = UIColor(white: 1, alpha: 0.85)
        grip.backgroundColor = UIColor(white: 0, alpha: 0.45)
        grip.layer.cornerRadius = 8
        grip.contentMode = .center
        grip.isUserInteractionEnabled = true
        grip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resize(_:))))
        addSubview(grip)
        load()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func load() {
        crashed = false
        gate = HTMLCardGate()
        gate.onLink = { [weak self] url, tapped in self?.open(url, tapped: tapped) }
        gate.onPrompt = { [weak self] text in self?.prompt(text) }
        gate.onCrash = { [weak self] in
            self?.crashed = true
            self?.onMessage?("exclamationmark.triangle", "這張卡片的網頁停住了，按重新載入")
        }
        web.navigationDelegate = gate
        web.layer.cornerRadius = 12
        web.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        web.clipsToBounds = true
        if web.superview == nil { insertSubview(web, belowSubview: grip) }
        web.loadHTMLString(HTMLCard.page(source, dark: dark), baseURL: HTMLCard.baseURL)
    }

    func selfTestShoot() { shootTapped() }

    /// 自動測試：在卡片的網頁裡跑一段程式，回傳文字
    func selfTestRun(_ js: String) async -> String? {
        let once = OnceWait<String>()
        return await once.wait(5) { [web] in
            web.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { result in
                let text = (try? result.get()).map { "\($0)" }
                Task { @MainActor in once.finish(text) }
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = Self.barHeight
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
        web.frame = CGRect(x: 0, y: h, width: bounds.width, height: max(bounds.height - h, 0))
        // 視窗窄的時候，不常用的按鈕先收起來
        let fits = max(Int((bounds.width - 110) / 42), 3)
        for i in 0 ..< 6 {
            guard let b = bar.viewWithTag(100 + i) else { continue }
            b.isHidden = i >= fits
            b.frame = CGRect(x: bounds.width - CGFloat(i + 1) * 42 - 2, y: 0, width: 42, height: h)
        }
        titleLabel.frame = CGRect(x: 14, y: 0, width: max(bounds.width - CGFloat(min(fits, 6)) * 42 - 26, 0), height: h)
        grip.frame = CGRect(x: bounds.width - 32, y: bounds.height - 32, width: 28, height: 28)
        grip.isHidden = frameBeforeZoom != nil
    }

    @objc private func dragPanel(_ g: UIPanGestureRecognizer) {
        guard let sv = superview, frameBeforeZoom == nil else { return }
        let d = g.translation(in: sv)
        g.setTranslation(.zero, in: sv)
        var f = frame.offsetBy(dx: d.x, dy: d.y)
        f.origin.x = min(max(f.origin.x, -f.width + 120), sv.bounds.width - 80)
        f.origin.y = min(max(f.origin.y, sv.safeAreaInsets.top), sv.bounds.height - Self.barHeight)
        frame = f
    }

    @objc private func resize(_ g: UIPanGestureRecognizer) {
        guard let sv = superview else { return }
        let d = g.translation(in: sv)
        g.setTranslation(.zero, in: sv)
        frame.size = CGSize(width: min(max(frame.width + d.x, 260), sv.bounds.width),
                            height: min(max(frame.height + d.y, 180), sv.bounds.height))
    }

    @objc private func zoomTapped() {
        guard let sv = superview else { return }
        let button = bar.viewWithTag(101) as? UIButton
        UIView.animate(withDuration: 0.25) {
            if let old = self.frameBeforeZoom {
                self.frame = old
                self.frameBeforeZoom = nil
            } else {
                self.frameBeforeZoom = self.frame
                self.frame = sv.bounds.inset(by: UIEdgeInsets(top: max(sv.safeAreaInsets.top, 20), left: 0, bottom: 0, right: 0))
            }
            self.setNeedsLayout()
            self.layoutIfNeeded()
        }
        button?.setImage(UIImage(systemName: frameBeforeZoom == nil ? "arrow.up.left.and.arrow.down.right"
                                                                    : "arrow.down.right.and.arrow.up.left"), for: .normal)
    }

    @objc private func shootTapped() {
        guard !crashed else { return }
        let isDark = dark
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            if let image = await HTMLCardRenderer.shoot(self.web) {
                self.onUpdate?(HTMLCard.rounded(image, dark: isDark), isDark)
            } else {
                self.onMessage?("exclamationmark.triangle", "拍不下來，再試一次")
            }
        }
    }

    @objc private func themeTapped() {
        dark.toggle()
        reload()
    }

    @objc private func copyTapped() {
        UIPasteboard.general.string = source
        onMessage?("doc.on.doc", "已拷貝這張卡片的 HTML 原始碼")
    }

    /// 換一個新的網頁（舊的可能卡死了）
    @objc private func reload() {
        web.stopLoading()
        web.navigationDelegate = nil
        web.removeFromSuperview()
        web = HTMLCard.makeWebView(dark: dark, frame: .zero)
        load()
        setNeedsLayout()
    }

    @objc private func closeTapped() { close() }

    func close() {
        web.stopLoading()
        web.navigationDelegate = nil
        web.pauseAllMediaPlayback(completionHandler: nil)
        web.removeFromSuperview()
        removeFromSuperview()
        onClose?()
    }

    private func open(_ url: URL, tapped: Bool) {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return }
        if tapped {
            UIApplication.shared.open(url)
            return
        }
        let alert = UIAlertController(title: "打開這個網址？", message: String(url.absoluteString.prefix(300)), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "打開", style: .default) { _ in UIApplication.shared.open(url) })
        Presenter.present(alert)
    }

    /// 卡片上「問 Claude」的按鈕：這裡沒有對話框，把問題拷貝起來讓使用者貼過去
    private func prompt(_ text: String) {
        guard !text.isEmpty else { return }
        let alert = UIAlertController(title: "這個按鈕是要問 Claude", message: String(text.prefix(600)), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "拷貝這句話", style: .default) { [weak self] _ in
            UIPasteboard.general.string = text
            self?.onMessage?("doc.on.doc", "已拷貝，到 Claude 的對話貼上")
        })
        Presenter.present(alert)
    }
}

// MARK: - 筆記本、白板上

extension NotebookView {
    /// 貼上 HTML 原始碼：背景排版好再放卡片（通常 2～3 秒；要載入函式庫的久一點）
    func placeHTMLCard(_ source: String, at p: CGPoint?) {
        guard !readOnly else { return }
        let point = p ?? CGPoint(x: bounds.midX, y: bounds.midY)
        guard let pv = pageViews.values.first(where: { $0.bounds.contains($0.convert(point, from: self)) })
                ?? pageViews.values.first(where: { $0.frame.width > 0 && isBoard }) else { return }
        guard let id = HTMLCard.save(source) else {
            showMessage("exclamationmark.triangle", "這張卡片存不進去（iPad 空間不夠？）")
            return
        }
        HTMLSweep.keep(id)                                       // 剛刪掉過同樣的：不要清（v12.17.81）
        let page = pv.page
        let s = max(pv.bounds.width / max(page.spec.width, 1), 0.0001)
        let local = pv.convert(point, from: self)
        let anchor = CGPoint(x: local.x / s, y: local.y / s)
        let seen = CGSize(width: bounds.width / s, height: bounds.height / s)
        let dark = page.isDarkBackground
        showMessage("chevron.left.forwardslash.chevron.right", "正在排版 HTML…")
        Task { @MainActor [weak self] in
            let image = await HTMLCardRenderer.shared.snapshot(source, dark: dark)
            if SelfTest.scene != nil { print("放 HTML 卡片：\(image.map { "拍到 \($0.size)" } ?? "沒拍到") \(HTMLCardRenderer.shared.steps)") }
            guard let self = self, await self.stillOpen() else {
                Store.tell("剛剛的 HTML 沒有放進去", "排版還沒好就離開了那一本，請回去再放一次。", always: true)
                return
            }
            guard let image = image.map({ HTMLCard.dress($0, title: HTMLCard.title(source), strip: HTMLCard.defaultStrip) }) else {
                self.showMessage("exclamationmark.triangle", "這段 HTML 排不出來，沒有放上去（剪貼簿裡還在）")
                return
            }
            let size = HTMLCard.cardSize(image, page: page.spec, seen: seen)
            var origin = CGPoint(x: anchor.x - size.width / 2, y: anchor.y - min(size.height / 2, seen.height * 0.4))
            origin.x = min(max(origin.x, 0), max(page.spec.width - size.width, 0))
            origin.y = min(max(origin.y, 0), max(page.spec.height - size.height, 0))
            guard self.addHTMLCard(image, id: id, dark: dark, pageID: page.id, frame: CGRect(origin: origin, size: size)) != nil else {
                self.showMessage("exclamationmark.triangle", "這張卡片存不進去（iPad 空間不夠？）")
                return
            }
            self.showMessage("chevron.left.forwardslash.chevron.right", "放好了：點一下可以移動、改名、換顏色，點右下角打開來操作")
        }
    }

    /// 真的放上去（一步復原）。image 已經接好名片（HTMLCard.dress）
    @discardableResult
    func addHTMLCard(_ image: UIImage, id: String, dark: Bool, pageID: UUID, frame: CGRect) -> UUID? {
        HTMLSweep.keep(id)
        guard model.location(of: pageID) != nil, let file = Store.saveImage(image, pageID: pageID) else { return nil }
        var box = ImageBox(file: file)
        box.x = frame.minX
        box.y = frame.minY
        box.width = frame.width
        box.height = frame.height
        box.url = HTMLCard.link(id, dark: dark)
        box.strip = HTMLCard.defaultStrip
        setImagesRecorded(model.images(of: pageID) + [box], pageID: pageID)
        return box.id
    }

    /// 點卡片右下角、工具列的「打開」：浮動視窗
    func openHTMLCard(_ box: ImageBox, pageID: UUID) {
        guard let (id, dark) = HTMLCard.parse(box.url) else { return }
        if let panel = htmlPanel, panel.superview != nil {             // 關掉、還沒釋放的不算（v12.17.81）
            if panel.imageID == box.id {
                panel.superview?.bringSubviewToFront(panel)
                return
            }
            panel.close()
        }
        guard let source = HTMLCard.source(id) else {
            showMessage("exclamationmark.triangle", "找不到這張卡片的原始碼，只剩圖片")
            return
        }
        let panel = HTMLCardPanel(imageID: box.id, source: source, dark: dark, title: HTMLCard.name(box))
        let host: UIView = window ?? self
        let area = host.convert(bounds, from: self).inset(by: UIEdgeInsets(top: safeAreaInsets.top + 60, left: 20, bottom: 30, right: 20))
        let natural = HTMLCard.isDocument(source) ? HTMLCard.documentWidth : HTMLCard.widgetWidth
        let w = min(natural, area.width)
        let h = min(max(w * box.height / max(box.width, 1) + HTMLCardPanel.barHeight + 4, 260), area.height)
        panel.frame = CGRect(x: area.midX - w / 2, y: area.minY + (area.height - h) / 2, width: w, height: h)
        panel.onClose = { [weak self] in self?.htmlPanel = nil }
        panel.onMessage = { [weak self] icon, text in self?.showMessage(icon, text) }
        let imageID = box.id
        panel.onUpdate = { [weak self] image, dark in
            self?.updateHTMLCard(imageID, pageID: pageID, image: image, id: id, dark: dark)
        }
        host.addSubview(panel)
        htmlPanel = panel
    }

    /// 相機鈕：卡片換成現在的樣子（寬度不變、高度照新的比例；一步復原）
    private func updateHTMLCard(_ imageID: UUID, pageID: UUID, image: UIImage, id: String, dark: Bool) {
        endImageSelection()
        var images = model.images(of: pageID)
        guard let i = images.firstIndex(where: { $0.id == imageID }) else {
            showMessage("exclamationmark.triangle", "這張卡片已經不在這一頁了")
            return
        }
        let strip = images[i].strip ?? HTMLCard.defaultStrip
        let image = HTMLCard.dress(image, title: HTMLCard.name(images[i]), strip: strip)
        guard let file = Store.saveImage(image, pageID: pageID) else {
            showMessage("exclamationmark.triangle", "存不進去（iPad 空間不夠？）")
            return
        }
        images[i].file = file
        images[i].height = images[i].width * image.size.height / max(image.size.width, 1)
        images[i].url = HTMLCard.link(id, dark: dark)
        images[i].strip = strip
        setImagesRecorded(images, pageID: pageID)
        showMessage("camera", "卡片換成現在的樣子了")
    }

    /// 拖進來、「檔案」選的 .html／.svg
    func placeHTMLFile(_ url: URL, at p: CGPoint?) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count < 4_000_000,
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16),
              text.contains("<") else {
            showMessage("exclamationmark.triangle", "這個檔案讀不出來，或太大（最多 4 MB）")
            return
        }
        placeHTMLCard(HTMLCard.source(from: text) ?? text, at: p)
    }
}

extension HTMLCard {
    static func isFile(_ url: URL) -> Bool { ["html", "htm", "svg"].contains(url.pathExtension.lowercased()) }

    /// 卡片在頁面上多大：跟原本的網頁一樣大；比畫面、頁面大就縮小
    static func cardSize(_ image: UIImage, page: PageSpec, seen: CGSize?) -> CGSize {
        let k = pageScaleFactor(page)
        let ratio = image.size.height / max(image.size.width, 1)
        var w = image.size.width * k
        if page.flat != true { w = min(w, page.width * 0.9) }
        if let seen = seen { w = min(w, max(seen.width * 0.85, 240 * k)) }
        if page.flat != true, w * ratio > page.height * 0.9 { w = page.height * 0.9 / ratio }
        return CGSize(width: w, height: w * ratio)
    }
}
