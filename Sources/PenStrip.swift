import SwiftUI
import UIKit

// PenStrip.swift（v12.17.87）：筆盒裡用滑的那一段（筆一段、工具一段），還有長按拖著換順序的手勢。
// 直接看得到固定幾格；後面還有就多露出一截、慢慢淡掉，看得出來可以滑。選到看不到的會自己捲過去。

enum PenCell {
    static let button: CGFloat = 40                      // 一顆按鈕多長
    static let gap: CGFloat = 4                          // 兩顆中間的縫；放不下六支筆的時候縮成 tight
    static let tight: CGFloat = 2
    static let peek: CGFloat = 26                        // 後面還有的時候多露出來的那一截
}

struct PenStrip<ID: Hashable, Content: View>: View {
    let vertical: Bool
    let ids: [ID]                                        // 一格一格是誰，照順序（跟 content 裡的編號一樣）
    let shown: Int                                       // 直接看得到幾格
    let gap: CGFloat                                     // 格子中間的縫
    let chosen: ID?                                      // 現在選的
    var moving: ID?                                      // 長按拖著換位置的
    @ViewBuilder let content: () -> Content

    /// 兩端各淡掉多少（在中間滑的時候不會變，不用每一格重畫）
    private struct Ends: Equatable {
        var head: CGFloat = 0
        var tail = PenCell.peek
    }

    /// 捲到哪裡：只給「要不要捲過去」用，變了不用重畫
    private final class Place { var offset: CGFloat = 0 }

    @State private var ends = Ends()
    @State private var place = Place()

    private var step: CGFloat { PenCell.button + gap }

    var body: some View {
        let cross: Edge.Set = vertical ? .horizontal : .vertical
        let length = CGFloat(shown) * step - gap + PenCell.peek
        let layout = vertical ? AnyLayout(VStackLayout(spacing: gap)) : AnyLayout(HStackLayout(spacing: gap))
        ScrollViewReader { proxy in
            ScrollView(vertical ? .vertical : .horizontal, showsIndicators: false) {
                layout { content() }
                    .scrollTargetLayout()
                    .padding(vertical ? .bottom : .trailing, PenCell.peek)     // 滑到最後也剛好停在整格，前面不會切掉半支
                    .padding(cross, 8)                   // 選中的會往內側突出 6 點：留位置，不會被切掉
            }
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .scrollDisabled(moving != nil)               // 長按拖著換順序的時候不要跟著捲
            .onScrollGeometryChange(for: Ends.self) { [vertical] g in
                let at = vertical ? g.contentOffset.y : g.contentOffset.x
                let over = vertical ? g.contentSize.height - g.containerSize.height : g.contentSize.width - g.containerSize.width
                return Ends(head: min(max(at, 0), 8), tail: min(max(over - at, 0), PenCell.peek))
            } action: { _, now in
                ends = now
            }
            .onScrollGeometryChange(for: CGFloat.self) { [vertical] g in
                vertical ? g.contentOffset.y : g.contentOffset.x
            } action: { [place] _, now in
                place.offset = now
            }
            .frame(width: vertical ? 56 : length, height: vertical ? length : 56)
            .mask { fade }
            .padding(cross, -8)
            .onAppear { show(chosen, proxy) }            // 剛變成要用滑的（或剛打開）：先捲到正在用的那一格
            .onChange(of: chosen) { _, id in
                withAnimation(.easeInOut(duration: 0.2)) { show(id, proxy) }
            }
            .onChange(of: ids) { _, _ in                 // 拖著換位置，拖到看不到的地方：跟過去
                guard let id = moving else { return }
                withAnimation(.easeInOut(duration: 0.15)) { show(id, proxy) }
            }
        }
    }

    /// 捲到完整看得到這一格；本來就完整看得到的不動
    private func show(_ id: ID?, _ proxy: ScrollViewProxy) {
        guard let id, let i = ids.firstIndex(of: id) else { return }
        let at = CGFloat(i) * step, anchor: UnitPoint = vertical ? .top : .leading
        if at < place.offset - 1 {
            proxy.scrollTo(id, anchor: anchor)
        } else if at > place.offset + CGFloat(shown - 1) * step + 1 {
            proxy.scrollTo(ids[max(i - shown + 1, 0)], anchor: anchor)
        }
    }

    /// 前面還有的那一端、後面還有的那一端，慢慢淡掉
    private var fade: some View {
        let line = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        let from: UnitPoint = vertical ? .top : .leading, to: UnitPoint = vertical ? .bottom : .trailing
        return line {
            LinearGradient(colors: [.clear, .black], startPoint: from, endPoint: to)
                .frame(width: vertical ? nil : ends.head, height: vertical ? ends.head : nil)
            Rectangle()
            LinearGradient(stops: [.init(color: .black, location: 0.2), .init(color: .clear, location: 1)], startPoint: from, endPoint: to)
                .frame(width: vertical ? nil : ends.tail, height: vertical ? ends.tail : nil)
        }
    }
}

/// 掛在按鈕（Button）上的長按要給它當 delegate：手指一按下去，按鈕自己的手勢就開始了，系統會把同一根手指的長按取消掉
/// （筆記本的旗子長按從 v12.17.54 起就叫不出來）。可以跟按鈕同時；跟捲動還是只能有一個
@MainActor
final class ButtonPress: NSObject, UIGestureRecognizerDelegate {
    var start = CGPoint.zero

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        !(other is UIPanGestureRecognizer)
    }
}

/// 長按一支筆，拖著換順序：用系統的長按，手指先移動就失敗、讓那一段捲動。
/// SwiftUI 的「長按接著拖」會把捲動吃掉（大綱在 v12.17.2 就遇過），筆改成只看得到六支之後一定要能滑
struct PenHold: UIGestureRecognizerRepresentable {
    let moved: (CGSize) -> Void                          // 拖了多遠（剛按住是 0）
    let ended: () -> Void                                // 放開、或被系統打斷

    func makeCoordinator(converter: CoordinateSpaceConverter) -> ButtonPress { ButtonPress() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let g = UILongPressGestureRecognizer()
        g.minimumPressDuration = 0.35
        g.allowableMovement = 10
        g.delegate = context.coordinator
        return g
    }

    func handleUIGestureRecognizerAction(_ g: UILongPressGestureRecognizer, context: Context) {
        let p = g.location(in: nil)                      // 用視窗的座標：筆自己會換位置、那一段也會捲
        switch g.state {
        case .began:
            context.coordinator.start = p
            moved(.zero)
        case .changed:
            let s = context.coordinator.start
            moved(CGSize(width: p.x - s.x, height: p.y - s.y))
        case .ended, .cancelled, .failed:
            ended()
        default:
            break
        }
    }
}
