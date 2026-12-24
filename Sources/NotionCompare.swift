import SwiftUI
import UIKit

// NotionCompare.swift：原文改過的時候，看新舊兩份再決定要不要換（Notion 匯入分支）
//   - 兩份都用白板上那套排版（公式、表格照樣），不一樣的段落標底色（哪幾段不一樣：NotionDiff.swift）
//   - 「保留我的」：這一版不再提醒，原文再改才會又出現；「換成新的」：可以按上一步

struct NotionCompareRequest: Identifiable {
    let id = UUID()
    var boxes: [UUID]
}

extension NotebookView {
    /// 方塊小字列的橘色「原文有更新」：看新舊兩份
    func showNotionUpdate(_ tv: TextBoxView) {
        guard !readOnly, tv.box.notion?.newer != nil else { return }
        endTextSelection()
        model.notionCompare = NotionCompareRequest(boxes: [tv.box.id])
    }
}

struct NotionCompareSheet: View {
    let host: NotebookView
    let boxes: [UUID]
    @State private var index = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var box: TextBox? {
        guard boxes.indices.contains(index), let id = host.model.notebook.rows.first?.pages.first?.id else { return nil }
        return host.model.texts(of: id).first { $0.id == boxes[index] }
    }

    var body: some View {
        let now = box
        NavigationStack {
            Group {
                if let now, let new = now.notion?.newer {
                    NotionCompareView(box: now, new: new)
                        .id(now.id)
                        .safeAreaInset(edge: .bottom, spacing: 0) { choices(now.id) }
                } else {
                    ContentUnavailableView("這個方塊已經不用比了", systemImage: "checkmark.circle",
                                           description: Text("可能換過了，或已經從白板上刪掉。"))
                }
            }
            .navigationTitle(boxes.count > 1 ? "原文有更新（\(index + 1)／\(boxes.count)）" : "原文有更新")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("關閉") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let text = now?.notion?.url, let url = URL(string: text) {
                        Button("打開 Notion") { openURL(url) }
                    }
                    if index + 1 < boxes.count {
                        Button("下一個") { next() }
                    }
                }
            }
        }
        .presentationSizing(.page)
    }

    private func choices(_ id: UUID) -> some View {
        HStack(spacing: 14) {
            Button {
                host.keepNotionMine(id)
                next()
            } label: {
                Text("保留我的").fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            Button {
                host.takeNotionUpdate(id)
                next()
            } label: {
                Text("換成新的").fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .frame(maxWidth: 560)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func next() {
        if index + 1 < boxes.count {
            withAnimation(.snappy(duration: 0.25)) { index += 1 }
        } else {
            dismiss()
        }
    }
}

/// 左邊白板上的、右邊 Notion 現在的；窄的時候上下排
private struct NotionCompareView: View {
    let box: TextBox
    let new: NotionUpdate
    private let mine: [NotionDiff.Piece]
    private let theirs: [NotionDiff.Piece]

    init(box: TextBox, new: NotionUpdate) {
        self.box = box
        self.new = new
        (mine, theirs) = NotionDiff.split(box.text, new.text)
    }

    /// 放進來之後自己改過字
    private var edited: Bool { box.notion?.stamp != nil && box.notion?.stamp != NotionText.stamp(box.text) }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > 640
            let width = wide ? (geo.size.width - 40 - 16) / 2 : geo.size.width - 40
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if edited {
                        Label("你在白板上改過這塊的字，換成新的會蓋掉你改的（換了還可以按上一步）", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if wide {
                        HStack(alignment: .top, spacing: 16) {
                            left(width)
                            right(width)
                        }
                    } else {
                        right(width)
                        left(width)
                    }
                }
                .padding(20)
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    private func left(_ width: CGFloat) -> some View {
        NotionColumn(title: edited ? "白板上的（你改過）" : "白板上的", note: "", small: box.notion?.note ?? "", pieces: mine, tint: .red, width: width)
    }

    private func right(_ width: CGFloat) -> some View {
        var ref = NotionRef(page: "")
        ref.tags = new.tags
        ref.images = new.images
        let time = NotionDate.short(new.edited, time: true)
        return NotionColumn(title: "Notion 現在的", note: time.isEmpty ? "剛剛改的" : time + " 改的", small: ref.note, pieces: theirs, tint: .green, width: width)
    }
}

private struct NotionColumn: View {
    let title: String
    let note: String
    let small: String                    // 標籤、圖片幾張（方塊最下面那行小字）
    let pieces: [NotionDiff.Piece]
    let tint: Color
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer(minLength: 8)
                Text(note).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(pieces) { p in piece(p) }
                if !small.isEmpty {
                    Text(small)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 6)
            .frame(width: width, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        }
        .frame(width: width)
    }

    private func piece(_ p: NotionDiff.Piece) -> some View {
        NotionRendered(text: p.text, width: width - 36)
            .padding(.horizontal, 12)
            .padding(.vertical, p.changed ? 7 : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if p.changed { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.13)) }
            }
            .overlay(alignment: .leading) {
                if p.changed { Capsule().fill(tint.opacity(0.8)).frame(width: 3).padding(.vertical, 5).padding(.leading, 3) }
            }
    }
}

/// 一段字用白板那套排版顯示。還沒排好、排不出來（第一次用又沒有網路）就先顯示原文
private struct NotionRendered: View {
    let text: String
    let width: CGFloat
    @Environment(\.colorScheme) private var scheme
    @State private var image: UIImage?
    @State private var failed = false

    private struct Key: Hashable {
        var text: String
        var width: CGFloat
        var dark: Bool
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: image.size.width / MathRenderer.scaleFactor, height: image.size.height / MathRenderer.scaleFactor)
                    .accessibilityLabel(text)
            } else {
                Text(text)
                    .font(.system(size: 16))
                    .foregroundStyle(failed ? Color.primary : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: Key(text: text, width: width, dark: scheme == .dark)) { await render() }
    }

    private func render() async {
        guard width > 60 else { return }
        var box = TextBox()
        box.text = text
        box.markdown = true
        box.fontSize = 17
        box.fixedWidth = width.rounded(.down)
        box.width = width.rounded(.down)
        box.rgba = scheme == .dark ? [0.96, 0.96, 0.96, 1] : [0.08, 0.08, 0.08, 1]
        let request = MathRenderer.request(for: box, pageWidth: width)
        let made: UIImage? = await withCheckedContinuation { c in
            MathRenderer.shared.render(request) { c.resume(returning: $0) }
        }
        guard !Task.isCancelled else { return }
        image = made
        failed = made == nil
    }
}
