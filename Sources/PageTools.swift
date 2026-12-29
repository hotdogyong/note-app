import SwiftUI
import UIKit
import Vision

// PageTools.swift（v12.15.11）：跳轉捷徑的選擇畫面、辨識文字（OCR）

/// 辨識出來的文字（顯示在一個可以選、可以拷貝的視窗）
struct OCRResult: Identifiable {
    let id = UUID()
    let title: String
    let text: String
}

/// 長按空白處「跳轉」：要在哪裡放捷徑
struct JumpPick: Identifiable {
    let id = UUID()
    let point: CGPoint
}

/// 用 iPad 內建的文字辨識（Vision）：繁中、英文，不用網路
enum TextRecognizer {
    static func recognize(_ image: CGImage) async -> String {
        await Task.detached(priority: .userInitiated) { () -> String in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hant", "en-US"]
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return ""
            }
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return lines.joined(separator: "\n")
        }.value
    }
}

/// 辨識結果：可以選一段拷貝，或整份拷貝
struct OCRSheet: View {
    let result: OCRResult
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var copied = false

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .font(.body)
                .padding(12)
                .navigationTitle("辨識出來的文字（\(result.title)）")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("關閉") { dismiss() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(copied ? "已拷貝" : "全部拷貝") {
                            UIPasteboard.general.string = text
                            copied = true
                        }
                        .bold()
                    }
                }
        }
        .onAppear { text = result.text }
    }
}

/// 跳轉捷徑：先選哪一本（這一本或別本），再選哪一頁
struct JumpPickerSheet: View {
    @ObservedObject var library: LibraryModel
    let currentID: UUID
    let currentTitle: String
    let currentRows: [PageRow]
    var isBoard = false                        // 白板（v12.15.12）：「這一本」換成這張白板的區塊、圖釘
    var frames: [BoardFrame] = []
    var pins: [BoardPin] = []
    let done: (PageJump, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var target: (meta: NotebookMeta?, title: String, rows: [PageRow])?

    var body: some View {
        if let target = target {
            NavigationStack {
                PageChoicePicker(title: target.title, rows: target.rows) { index in
                    let row = target.rows[index]
                    let page = row.pages.indices.contains(row.mainIndex) ? row.pages[row.mainIndex] : row.pages[0]
                    let label = target.meta == nil ? "→ 第 \(index + 1) 頁" : "→ \(target.title) 第 \(index + 1) 頁"
                    done(PageJump(notebook: target.meta?.id, page: page.id), label)
                    dismiss()
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            self.target = nil
                        } label: {
                            Label("換一本", systemImage: "chevron.left")
                        }
                    }
                }
            }
        } else {
            NavigationStack {
                VStack(spacing: 0) {
                    here
                    Divider()
                    NoteBrowser(library: library, allow: { $0.id != currentID && $0.boardID == nil }, picked: .constant([]), search: search, choose: { meta in
                        let rows = Store.loadNotebook(meta.id).rows
                        if rows.isEmpty { return }
                        target = (meta, meta.title, rows)
                    })
                }
                .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜尋別本")
                .navigationTitle("跳到哪裡？")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("取消") { dismiss() }
                    }
                }
            }
        }
    }
}

extension JumpPickerSheet {
    /// 最上面那一條：這一本的某一頁；白板是這張白板的區塊、圖釘
    var here: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if isBoard {
                    let boardPage = currentRows.first?.pages.first?.id ?? UUID()
                    let shownPins = pins.filter { $0.pageID == nil }
                    if frames.isEmpty && shownPins.isEmpty {
                        Label("這張白板還沒有區塊、圖釘", systemImage: "rectangle.dashed").font(.subheadline).foregroundStyle(.secondary).frame(height: 56)
                    }
                    ForEach(frames) { f in
                        card(f.name, "區塊", "rectangle.dashed", Color(uiColor: BoardFrame.uiColor(f.color))) {
                            done(PageJump(notebook: nil, page: boardPage, frame: f.id), "→ " + f.name)
                            dismiss()
                        }
                    }
                    ForEach(shownPins) { pin in
                        card(pin.name, "圖釘", "mappin", pinColor(pin)) {
                            done(PageJump(notebook: nil, page: boardPage, pin: pin.id), "→ " + pin.name)
                            dismiss()
                        }
                    }
                } else {
                    card(currentTitle, "這一本，\(currentRows.count) 頁", "book.closed.fill", .accentColor) {
                        target = (nil, currentTitle, currentRows)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func pinColor(_ pin: BoardPin) -> Color {
        let hex = PinStyle.palette[min(max(pin.colorIndex, 0), PinStyle.palette.count - 1)]
        return Color(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }

    private func card(_ name: String, _ kind: String, _ symbol: String, _ color: Color, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 38, height: 38).background(RoundedRectangle(cornerRadius: 10).fill(color.gradient))
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(kind).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 190, alignment: .leading)
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground)))
        }
        .buttonStyle(PressDown())
    }
}

/// 選一頁（跳轉捷徑的目的地）：一格一頁，點了就選它
struct PageChoicePicker: View {
    let title: String
    let rows: [PageRow]
    let confirm: (Int) -> Void
    @State private var chosen = 0
    @State private var jump = ""

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("點一頁，捷徑就會跳到那一頁")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    TextField("第幾頁", text: $jump)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                    Button("跳過去") {
                        guard let n = Int(jump.trimmingCharacters(in: .whitespaces)), n >= 1, !rows.isEmpty else { return }
                        chosen = min(n, rows.count) - 1
                        withAnimation { proxy.scrollTo(chosen, anchor: .center) }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 14)], spacing: 16) {
                        ForEach(rows.indices, id: \.self) { i in
                            PagePositionCell(page: rows[i].pages.indices.contains(rows[i].mainIndex)
                                                ? rows[i].pages[rows[i].mainIndex] : (rows[i].pages.first ?? NotePage()),
                                             number: i + 1,
                                             sides: rows[i].pages.count - 1,
                                             mark: chosen == i ? .after : .none,
                                             dimmed: false,
                                             label: "跳到這頁")
                                .id(i)
                                .contentShape(Rectangle())
                                .onTapGesture { chosen = i }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .onAppear { PagePositionCell.cache.removeAllObjects() }     // 上次打開之後可能寫過字（v12.17.69）
        .navigationTitle("跳到「\(title)」的哪一頁？")
        .navigationBarTitleDisplayMode(.inline)
        .presentationSizing(.page)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("放捷徑") { if rows.indices.contains(chosen) { confirm(chosen) } }
                    .bold()
            }
        }
    }
}
