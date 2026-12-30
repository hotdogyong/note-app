import ObjectiveC
import PencilKit

// InkRecognition.swift（v12.17.85）：系統在背景做的手寫辨識，這個 App 用不到，不要做
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）
//
// 系統的手寫畫布（PencilKit）每次打開、捲動、縮放、寫一筆，都會在背景把看得到的筆跡重新分群、認成文字
// （備忘錄「選取手寫、搜尋手寫」用的）。Notee 的選取、認字（Vision）都是自己做的，從來不看它的結果，
// 但它停著的時候也吃掉半顆核心，iPad 因此比較燙、比較耗電（模擬器上量，關掉之後背景少七到九成）。
//
// 系統沒有公開的開關：App 一打開，就把畫布「準備辨識」那個方法換成不做事。空白的畫布本來就是還沒準備的樣子，
// 所以系統自己的程式都應付得了。以後 iPadOS 改版，找不到那個方法、或參數跟預期的不一樣，就整個不動，照系統原本的。
// 設定 → 螢幕、耗電 可以關掉（關掉＝照系統原本的）。場景 inkrec 看省多少、inkpen 看寫字正不正常。

enum InkRecognition {
    static let key = "skipInkRecognition"
    /// 換掉的是哪一個方法；nil＝這一版 iPadOS 長得不一樣，沒有換
    nonisolated(unsafe) private(set) static var blocked: String?
    /// 開著＝不做辨識。換了，下次打開筆記本就照新的
    static var skip: Bool {
        get { lock.withLock { skipping } }
        set {
            lock.withLock { skipping = newValue }
            UserDefaults.standard.set(newValue, forKey: key)
        }
    }
    /// 給 /perf 看的
    static var text: String {
        guard blocked != nil else { return "這一版 iPadOS 找不到那個方法，照系統的" }
        return lock.withLock { skipping ? "不做（擋下 \(count) 次）" : "照系統的" }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var skipping = true
    nonisolated(unsafe) private static var count = 0

    /// 這次要不要跳過
    private static func pass() -> Bool {
        lock.withLock {
            if skipping { count += 1 }
            return !skipping
        }
    }

    /// App 一打開叫一次（MyApp.init），要在第一張畫布建起來之前。
    /// 這三個方法一層叫一層，最裡面（第一個）才真的建辨識要用的東西：從最裡面找起，換掉找到的第一個就好
    static func install() {
        guard blocked == nil, let owner = NSClassFromString("PKAttachmentView") else { return }
        skipping = UserDefaults.standard.object(forKey: key) as? Bool ?? true
        let name = "_initializeRecognitionForDrawingIfNecessary:"
        let more = name + "withVisibleOnscreenStrokes:"
        for (name, type) in [(more + "createIfDrawingIfEmpty:", "v@:@@B"), (more, "v@:@@"), (name, "v@:@")] {
            let call = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(owner, call),
                  let found = method_getTypeEncoding(method).map({ String(cString: $0).filter { !$0.isNumber } }), found == type else { continue }
            let imp = method_getImplementation(method)
            let new: Any
            switch type {
            case "v@:@@B":
                let old = unsafeBitCast(imp, to: (@convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, ObjCBool) -> Void).self)
                let body: @convention(block) (AnyObject, AnyObject?, AnyObject?, ObjCBool) -> Void = { me, a, b, c in if pass() { old(me, call, a, b, c) } }
                new = body
            case "v@:@@":
                let old = unsafeBitCast(imp, to: (@convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Void).self)
                let body: @convention(block) (AnyObject, AnyObject?, AnyObject?) -> Void = { me, a, b in if pass() { old(me, call, a, b) } }
                new = body
            default:
                let old = unsafeBitCast(imp, to: (@convention(c) (AnyObject, Selector, AnyObject?) -> Void).self)
                let body: @convention(block) (AnyObject, AnyObject?) -> Void = { me, a in if pass() { old(me, call, a) } }
                new = body
            }
            method_setImplementation(method, imp_implementationWithBlock(new))
            blocked = name
            return
        }
    }
}
