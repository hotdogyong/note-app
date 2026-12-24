import CoreGraphics
import Foundation
struct RNG: RandomNumberGenerator { var s: UInt64 = 7; mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s } }
var g = RNG()
var bad = 0
func ck(_ ok: Bool, _ s: String) { if !ok { bad += 1 }; print((ok ? "✅ " : "❌ ") + s) }
func test(_ counts: [Int], framed: Bool = true) {
  let groups = counts.map { n in (0..<n).map { _ in CGSize(width: 286, height: CGFloat.random(in: 60...220, using: &g)) } }
  var look = NotionLayout.Look(width: 286); look.framed = framed
  let t = Date()
  let r = NotionLayout.arrange(groups, look: look)
  let ms = Date().timeIntervalSince(t) * 1000
  var boxes: [CGRect] = []; var inside = true
  for (i, p) in r.placed.enumerated() { for (j, o) in p.origins.enumerated() { let b = CGRect(origin: o, size: groups[i][j]); boxes.append(b); if framed, !p.frame.insetBy(dx: 17.9, dy: 17.9).contains(b) { inside = false } } }
  var hit = 0
  for i in boxes.indices { for j in boxes.indices where j > i { if boxes[i].insetBy(dx: 1, dy: 1).intersects(boxes[j].insetBy(dx: 1, dy: 1)) { hit += 1 } } }
  var fh = 0, title = 0
  for i in r.placed.indices { for j in r.placed.indices where j != i { let a = r.placed[i].frame, b = r.placed[j].frame; if framed, j > i, a.intersects(b) { fh += 1 }; if framed, CGRect(x: a.minX, y: a.minY - 70, width: a.width, height: 70).intersects(b) { title += 1 } } }
  let used = r.placed.reduce(0) { $0 + $1.frame.width * $1.frame.height } / (r.size.width * r.size.height)
  ck(hit == 0 && inside && fh == 0 && title == 0, "\(counts) 重疊 \(hit) 區塊重疊 \(fh) 標題被壓 \(title) 都在區塊裡 \(inside) 大小 \(Int(r.size.width))×\(Int(r.size.height)) 比例 \(String(format: "%.2f", r.size.width / r.size.height)) 用到 \(Int(used * 100))% \(String(format: "%.0f", ms)) ms")
  if counts.count < 9 { for p in r.placed { print("    ", Int(p.frame.minX), Int(p.frame.minY), Int(p.frame.width), Int(p.frame.height), "欄", Set(p.origins.map { Int($0.x) }).count) } }
}
test([24], framed: false); test([1]); test([6, 8, 5, 5]); test([20, 3, 1, 2, 7]); test([1, 1, 1, 1, 1, 1]); test([40, 35, 60, 12, 9, 3, 1, 1, 20]); test([300]); test(Array(repeating: 6, count: 40))
// 放在空地
let page = CGRect(x: 0, y: 0, width: 84200, height: 59500)
var taken = (0..<900).map { i in CGRect(x: 41000 + CGFloat(i % 30) * 330, y: 29000 + CGFloat(i / 30) * 240, width: 300, height: 200) }
let t = Date()
let p = NotionLayout.room(for: CGSize(width: 2400, height: 1600), near: CGPoint(x: 45000, y: 32000), in: page, avoiding: taken, margin: 60)
let ms = Date().timeIntervalSince(t) * 1000
if let p { let r = CGRect(origin: p, size: CGSize(width: 2400, height: 1600)); ck(!taken.contains { $0.insetBy(dx: -40, dy: -40).intersects(r) } && page.contains(r), "空地 \(Int(p.x)),\(Int(p.y)) \(String(format: "%.0f", ms)) ms") } else { ck(false, "找不到空地") }
ck(NotionLayout.room(for: CGSize(width: 800, height: 600), near: CGPoint(x: 10000, y: 10000), in: page, avoiding: taken, margin: 60) == CGPoint(x: 9600, y: 9700), "空的地方直接放正中間")
ck(NotionLayout.room(for: CGSize(width: 800, height: 600), near: CGPoint(x: 10, y: 10), in: page, avoiding: [], margin: 60) == .zero, "靠邊不會跑出去")
taken = [page]
ck(NotionLayout.room(for: CGSize(width: 800, height: 600), near: CGPoint(x: 10, y: 10), in: page, avoiding: taken, margin: 60) == nil, "整張滿了")
let small = CGRect(x: 0, y: 0, width: 842, height: 595)
ck(NotionLayout.room(for: CGSize(width: 300, height: 200), near: CGPoint(x: 421, y: 297), in: small, avoiding: [CGRect(x: 300, y: 200, width: 200, height: 200)], margin: 10) != nil, "小白板也找得到")
print(NotionLayout.sides(CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 20, y: 0, width: 10, height: 10)), NotionLayout.sides(CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 5, y: 20, width: 10, height: 10)))
print(bad == 0 ? "全部通過" : "\(bad) 項不對")
