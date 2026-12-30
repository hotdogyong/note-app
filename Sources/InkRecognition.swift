import ObjectiveC
import PencilKit

// InkRecognition.swift（v12.17.85）：系統在背景做的手寫辨識，這個 App 用不到就不要做
// （筆記 App 的一部分；版本號與檔案清單在 ContentView.swift 開頭）
//
// 系統的手寫畫布（PencilKit）每次打開、捲動、縮放、寫一筆，都會在背景把看得到的筆跡重新分群、認成文字
// （備忘錄的「選取手寫、搜尋手寫」用的）。Notee 的選取、搜尋手寫都是自己做的，從來不看它的結果，
// 但它要花一整條核心，iPad 因此比較燙、比較耗電。
//
// 系統沒有公開的開關：這裡在 App 一打開時，把「把筆跡交給辨識」那個方法換成不做事。
// 以後 iPadOS 改版，找不到那個方法、或參數跟預期的不一樣，就整個不動，照系統原本的。設定 → 螢幕和省電 可以關掉。

enum InkRecognition {
    static let key = "skipInkRecognition"
    /// 開著＝不做。換的時候馬上算數（下一次系統要辨識就照新的）
    static var skip: Bool {
        get { lock.withLock { skipping } }
        set { lock.withLock { skipping = newValue }; UserDefaults.standard.set(newValue, forKey: key) }
    }
    /// 有沒有換成功（沒有＝這一版 iPadOS 長得不一樣，照系統原本的）
    nonisolated(unsafe) private(set) static var installed = false
    /// 擋下幾次（耗電紀錄、自動測試看）
    static var skipped: Int { lock.withLock { count } }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var skipping = true
    nonisolated(unsafe) private static var count = 0

    /// App 一打開叫一次（MyApp.init），要在第一張畫布建起來之前
    static func install() {
        guard !installed else { return }
        skipping = UserDefaults.standard.object(forKey: key) as? Bool ?? true
        typealias Give = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Void
        let name = NSSelectorFromString("setDrawing:withVisibleOnscreenStrokes:")
        guard let owner = NSClassFromString("PKRecognitionSessionManager"),
              let method = class_getInstanceMethod(owner, name),
              let type = method_getTypeEncoding(method).map({ String(cString: $0) }),
              type.filter({ !$0.isNumber }) == "v@:@@" else { return }
        let old = unsafeBitCast(method_getImplementation(method), to: Give.self)
        let new: @convention(block) (AnyObject, AnyObject?, AnyObject?) -> Void = { me, drawing, strokes in
            let skip = lock.withLock { () -> Bool in
                if skipping { count += 1 }
                return skipping
            }
            if !skip { old(me, name, drawing, strokes) }
        }
        method_setImplementation(method, imp_implementationWithBlock(new))
        installed = true
    }
}
