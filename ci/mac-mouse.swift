// 雲端 Mac 上用真的滑鼠、鍵盤事件操作 Notee，看 App 有沒有反應（只給 .github/workflows/mac.yml 用）。
// 用法：swift ci/mac-mouse.swift <App 印出來的紀錄檔> <截圖資料夾>
import AppKit
import CoreGraphics

let logPath = CommandLine.arguments[1], shots = CommandLine.arguments[2]
var report: [String] = []
func note(_ s: String) { print(s); fflush(stdout); report.append(s) }
func log() -> [String] { ((try? String(contentsOfFile: logPath, encoding: .utf8)) ?? "").components(separatedBy: "\n") }
func nap(_ s: Double) { usleep(UInt32(s * 1_000_000)) }
func numbers(_ line: String) -> [Double] {
    line.split(whereSeparator: { !"-0123456789.".contains($0) }).compactMap { Double($0) }
}
func state() -> String { nap(2.8); return log().last { $0.contains("[狀態]") } ?? "（沒有狀態）" }
func field(_ s: String, _ key: String) -> String {
    guard let r = s.range(of: key + "=") else { return "" }
    return String(s[r.upperBound...].prefix { $0 != " " })
}

var startLine: String?, boxLine: String?
for _ in 0 ..< 60 {
    startLine = log().last { $0.contains("[滑鼠測試] window=") }
    boxLine = log().last { $0.contains("[滑鼠測試] box=") }
    if startLine != nil, boxLine != nil { break }
    nap(1)
}
guard let startLine, let boxLine else { note("✗ App 沒有準備好"); exit(1) }
note("輔助使用權限：\(AXIsProcessTrusted())")
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
guard let mine = windows.filter({ ($0[kCGWindowOwnerName as String] as? String) == "Notee" && ($0[kCGWindowLayer as String] as? Int) == 0 }).first,
      let b = mine[kCGWindowBounds as String] as? [String: Double] else { note("✗ 找不到視窗"); exit(1) }
let frame = CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!)
let n = numbers(startLine), bn = numbers(boxLine)
let win = CGSize(width: n[0], height: n[1])
let k = frame.width / win.width
note("視窗 \(frame) App 座標 \(win) 倍率 \(k)")
func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: frame.minX + x * k, y: frame.maxY - (win.height - y) * k) }
let center = at(n[2], n[3]), box = at(bn[0], bn[1])
let blank = CGPoint(x: center.x, y: center.y + 170)

let src = CGEventSource(stateID: .hidSystemState)
func mouse(_ t: CGEventType, _ p: CGPoint, _ b: CGMouseButton = .left, clicks: Int64 = 1) {
    let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: b)
    e?.setIntegerValueField(.mouseEventClickState, value: clicks)
    e?.post(tap: .cghidEventTap)
}
func move(_ p: CGPoint) { mouse(.mouseMoved, CGPoint(x: p.x - 3, y: p.y)); nap(0.05); mouse(.mouseMoved, p); nap(0.15) }
func click(_ p: CGPoint) { move(p); mouse(.leftMouseDown, p); nap(0.06); mouse(.leftMouseUp, p) }
func doubleClick(_ p: CGPoint) {
    click(p); nap(0.08)
    mouse(.leftMouseDown, p, clicks: 2); nap(0.05); mouse(.leftMouseUp, p, clicks: 2)
}
func drag(_ a: CGPoint, _ b: CGPoint) {
    move(a); mouse(.leftMouseDown, a); nap(0.1)
    for i in 1 ... 20 {
        let t = Double(i) / 20
        mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)); nap(0.02)
    }
    nap(0.1); mouse(.leftMouseUp, b)
}
func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
        nap(0.05)
    }
}
func type(_ s: String) {
    for c in s {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
            var u = Array(String(c).utf16)
            e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: &u)
            e?.post(tap: .cghidEventTap)
            nap(0.04)
        }
    }
}
func wheel(_ p: CGPoint, _ dy: Int32, _ dx: Int32 = 0, _ flags: CGEventFlags = []) {
    move(p)
    for _ in 0 ..< 12 {
        let e = CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
        nap(0.02)
    }
}
func shot(_ name: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-t", "jpg", "\(shots)/mouse-\(name).jpg"]
    try? p.run(); p.waitUntilExit()
}
func check(_ name: String, _ ok: Bool, _ detail: String) { note((ok ? "✓ " : "✗ ") + name + "｜" + detail) }

var before = state()
note("開始：" + before)
click(box); var now = state()
check("點一下方塊＝選取", field(now, "選取") == "文字", now); shot("1選取")
let count0 = Int(field(now, "方塊")) ?? 0
key(8, .maskCommand); nap(0.4); move(blank); key(9, .maskCommand); now = state()
check("⌘C、⌘V", Int(field(now, "方塊")) == count0 + 1, now); shot("2貼上")
key(6, .maskCommand); now = state()
check("⌘Z", Int(field(now, "方塊")) == count0, now)

// 不動滑鼠、只按鍵盤連貼兩次：上一步一次只能退一個
click(box); nap(0.4); key(8, .maskCommand); nap(0.4); move(blank)
key(9, .maskCommand); nap(0.3); key(9, .maskCommand); now = state()
check("連貼兩次", Int(field(now, "方塊")) == count0 + 2, now)
key(6, .maskCommand); now = state()
check("上一步只退一次", Int(field(now, "方塊")) == count0 + 1, now)
key(6, .maskCommand); now = state()
check("再上一步", Int(field(now, "方塊")) == count0, now)

click(box); before = state()
drag(box, CGPoint(x: box.x + 60, y: box.y + 60)); now = state()
check("拖方塊移動", field(before, "位置") != field(now, "位置"), "\(field(before, "位置")) → \(field(now, "位置"))"); shot("2拖方塊")
key(6, .maskCommand); now = state()
check("⌘Z 回到原本的位置", field(before, "位置") == field(now, "位置"), field(now, "位置"))
key(53); nap(0.4)

before = state()
wheel(blank, -40); now = state()
check("滾輪往下捲", field(before, "左上") != field(now, "左上") && field(before, "寬") == field(now, "寬"), "\(field(before, "左上")) → \(field(now, "左上"))")
wheel(blank, 40); before = state()
wheel(blank, 0, -40); now = state()
check("左右捲", field(before, "左上") != field(now, "左上"), "\(field(before, "左上")) → \(field(now, "左上"))")
wheel(blank, 0, 40); before = state()
wheel(blank, 12, 0, .maskCommand); now = state()
check("⌘＋滾輪縮放", field(before, "寬") != field(now, "寬"), "寬 \(field(before, "寬")) → \(field(now, "寬"))")
wheel(blank, -12, 0, .maskCommand); now = state()
note("　縮回來：寬 " + field(now, "寬"))
key(24, .maskCommand); now = state(); note("　⌘＋：寬 " + field(now, "寬"))
key(27, .maskCommand); now = state(); note("　⌘－：寬 " + field(now, "寬"))

move(box); mouse(.rightMouseDown, box, .right); nap(0.06); mouse(.rightMouseUp, box, .right); nap(1.2)
shot("3右鍵方塊"); key(53); nap(0.6); key(53); nap(0.4)
move(blank); mouse(.rightMouseDown, blank, .right); nap(0.06); mouse(.rightMouseUp, blank, .right); nap(1.2)
shot("3右鍵空白"); key(53); nap(0.6)

let c1 = Int(field(state(), "方塊")) ?? 0
before = state(); doubleClick(blank); nap(1); type("hello mac"); nap(1); now = state()
check("點兩下空白處打字", field(now, "打字") == "是" && now.lowercased().contains("hello mac"), now); shot("4打字")
check("開始打字時畫面不跳", field(before, "左上") == field(now, "左上"), "\(field(before, "左上")) → \(field(now, "左上"))")
key(51); now = state()
check("打字中按刪除鍵只刪一個字", now.lowercased().contains("hello ma") && !now.lowercased().contains("hello mac"), now)
key(53); now = state()
check("Esc 離開打字", field(now, "打字") == "否", now)
note("　方塊 \(c1) → \(field(now, "方塊"))")

let c2 = Int(field(now, "方塊")) ?? 0
key(51); now = state()
check("選取後按刪除鍵", Int(field(now, "方塊")) == c2 - 1, now); shot("5刪除")

key(35, [.maskCommand, .maskAlternate]); nap(0.8)
let s0 = Int(field(state(), "筆跡")) ?? 0
drag(CGPoint(x: blank.x - 160, y: blank.y - 20), CGPoint(x: blank.x + 160, y: blank.y + 50)); now = state()
check("用滑鼠畫一筆", (Int(field(now, "筆跡")) ?? 0) == s0 + 1, now); shot("6用滑鼠畫")
key(35, [.maskCommand, .maskAlternate]); nap(0.8)
before = state()
drag(blank, CGPoint(x: blank.x + 120, y: blank.y - 60)); now = state()
check("關掉後拖曳＝移動畫面、不會畫", field(now, "筆跡") == field(before, "筆跡"), now)
key(3, .maskCommand); nap(1.5); shot("7尋找")
try? report.joined(separator: "\n").write(toFile: "\(shots)/mouse.txt", atomically: true, encoding: .utf8)
