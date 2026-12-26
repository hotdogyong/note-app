import SwiftUI
import UIKit

// TextTemplates.swift：文字方塊的模板（v12.17.56，使用者：卡片樣式下面可以選模板、可以自己新增，預設不只一個；
// 建立模板時字級那些也可以設定）
// 一個模板＝外框（顏色、用法、形狀）＋字級（以 A4 為準）＋粗體＋字的顏色（nil＝自動）＋對齊＋畫記。
// 存在 UserDefaults（textDefaultTemplates，textDefault 開頭會跟著設定備份）。全部筆記本、白板共用。
// 卡片樣式面板最下面「模板」：點一下套用到選取的方塊；長按：編輯、用這個方塊更新、設成新方塊的預設、刪除；「＋」新增。
// 設成新方塊的預設：點兩下新增的方塊直接是這個模板的樣子（白板設定、⋯ 選單的「沒有框／藍框」會取消）。

struct TextTemplate: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var fill: [Double]? = nil
    var fillMode: Int? = nil
    var shape: Int? = nil
    var fontSize: Double = 16
    var bold = false
    var rgba: [Double]? = nil          // nil＝自動（深色紙白字、淺色紙黑字）
    var align: Int = 0
    var underline: Bool? = nil         // true 有畫記；nil 沒有（Markdown 方塊照它的預設）
    var underlineStyle: Int? = nil     // 0 底線、1 粗、2 雙、3 螢光筆
    var underlineRGB: [Double]? = nil  // nil＝跟字一樣
    var back: Int? = nil               // 底（v12.17.78；TextBox.back）

    /// 從方塊拿樣子（字級換回 A4 的大小）
    init(name: String, box: TextBox, scale: CGFloat) {
        self.name = name
        fill = box.fill
        fillMode = box.fill == nil ? nil : box.fillMode
        shape = box.fill == nil ? nil : box.shape
        fontSize = (Double(box.fontSize / max(scale, 0.0001)) * 10).rounded() / 10
        bold = box.bold
        rgba = box.rgba
        align = box.align
        underline = box.underline == true ? true : nil
        underlineStyle = box.underline == true ? (box.underlineStyle ?? 0) : nil
        underlineRGB = box.underline == true ? box.underlineRGB : nil
        back = box.back
    }

    init(name: String, fill: [Double]?, fillMode: Int?, shape: Int?, fontSize: Double, bold: Bool,
         rgba: [Double]? = nil, underlineStyle: Int? = nil, underlineRGB: [Double]? = nil) {
        self.name = name
        self.fill = fill
        self.fillMode = fillMode
        self.shape = shape
        self.fontSize = fontSize
        self.bold = bold
        self.rgba = rgba
        if let s = underlineStyle {
            underline = true
            self.underlineStyle = s
            self.underlineRGB = underlineRGB
        }
    }

    /// 套到方塊上。scale：這頁的放大倍數（pageScaleFactor）；autoRGBA：字的顏色是自動時用的
    func apply(to box: inout TextBox, scale: CGFloat, autoRGBA: [Double]) {
        box.fill = fill
        box.fillMode = fill == nil ? nil : (fillMode ?? 2)
        box.shape = fill == nil ? nil : (shape ?? 1)
        box.back = (back ?? 0) > 0 ? back : nil
        box.fontSize = CGFloat(min(max(fontSize, 4), 400)) * scale
        box.bold = bold
        box.rgba = TextBoxStyle.readable(text: rgba ?? autoRGBA, fill: box.fill, mode: box.fillMode)
        box.align = align
        if underline == true {
            box.underline = true
            box.underlineStyle = (underlineStyle ?? 0) == 0 ? nil : underlineStyle
            box.underlineRGB = underlineRGB
        } else {
            box.underline = box.isMarkdown ? nil : false
            box.underlineStyle = nil
            box.underlineRGB = nil
        }
    }
}

@MainActor
enum TextTemplates {
    static let key = "textDefaultTemplates"
    static let defaultKey = "textDefaultTemplateID"

    /// 第一次用：先放三個常用的，使用者可以改、刪。
    /// 編號要固定（v12.17.69）：以前每次開 App 都換新的編號，把這三個設成新方塊的預設，重開 App 就失效
    static let starters: [TextTemplate] = {
        var list = [
            TextTemplate(name: "標題", fill: nil, fillMode: nil, shape: nil, fontSize: 28, bold: true,
                         underlineStyle: 3, underlineRGB: [1.0, 0.85, 0.2]),
            TextTemplate(name: "藍框", fill: TextBoxStyle.linkedFill, fillMode: 2, shape: 1, fontSize: 16, bold: false),
            TextTemplate(name: "重點", fill: TextBoxStyle.palette[7], fillMode: 0, shape: 1, fontSize: 18, bold: true,
                         rgba: [0, 0, 0, 1])
        ]
        let ids = ["5B1F0A10-6E0C-4C59-9A51-0B7D2F3E0001", "5B1F0A10-6E0C-4C59-9A51-0B7D2F3E0002", "5B1F0A10-6E0C-4C59-9A51-0B7D2F3E0003"]
        for (i, id) in ids.enumerated() { list[i].id = UUID(uuidString: id) ?? list[i].id }
        return list
    }()

    static var all: [TextTemplate] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let list = try? JSONDecoder().decode([TextTemplate].self, from: data) else { return starters }
            return list
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: key) }
            if let d = defaultID, !newValue.contains(where: { $0.id == d }) { defaultID = nil }
        }
    }

    /// 新方塊用哪個模板（nil＝照以前：框照「新文字方塊的框」、字級照 ⋯ 選單）
    static var defaultID: UUID? {
        get { UserDefaults.standard.string(forKey: defaultKey).flatMap(UUID.init(uuidString:)) }
        set {
            if let v = newValue { UserDefaults.standard.set(v.uuidString, forKey: defaultKey) }
            else { UserDefaults.standard.removeObject(forKey: defaultKey) }
        }
    }

    static var defaultTemplate: TextTemplate? {
        guard let d = defaultID else { return nil }
        return all.first { $0.id == d }
    }

    static func upsert(_ t: TextTemplate) {
        var list = all
        if let i = list.firstIndex(where: { $0.id == t.id }) { list[i] = t } else { list.append(t) }
        all = list
    }

    static func remove(_ id: UUID) {
        all = all.filter { $0.id != id }
    }

    /// 新名稱：模板 1、模板 2…
    static func nextName() -> String {
        let names = Set(all.map(\.name))
        var n = all.count + 1
        while names.contains("模板 \(n)") { n += 1 }
        return "模板 \(n)"
    }
}

/// 模板的小預覽：照模板的框、字級（縮小）、粗體、顏色、畫記畫名稱
struct TextTemplatePreview: View {
    let template: TextTemplate
    let dark: Bool
    var maxFont: CGFloat = 20

    var body: some View {
        let t = template
        let auto: [Double] = dark ? [1, 1, 1, 1] : [0, 0, 0, 1]
        let textRGB = TextBoxStyle.readable(text: t.rgba ?? auto, fill: t.fill, mode: t.fillMode)
        let size = min(max(CGFloat(t.fontSize) * 0.7, 11), maxFont)
        let radius: CGFloat = t.shape == 0 ? 2 : (t.shape == 2 ? size : 7)
        let fillColor = t.fill.map { Color(uiColor: TextBoxStyle.color($0)) }
        let plate = t.fill != nil && t.fillMode == 0 ? nil : PaperRenderer.plate(t.back ?? 0, paper: PaperStyle(pattern: 0, color: dark ? 0 : 1))
        Text(t.name)
            .font(.system(size: size, weight: t.bold ? .bold : .regular))
            .foregroundStyle(Color(uiColor: TextBoxStyle.color(textRGB)))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .background(alignment: .bottom) {
                if t.underline == true {
                    let c = Color(uiColor: TextBoxStyle.color(t.underlineRGB ?? textRGB))
                    switch t.underlineStyle ?? 0 {
                    case 3: Rectangle().fill(c.opacity(0.55)).frame(height: size * 0.45)
                    case 2: VStack(spacing: 2) { Rectangle().fill(c).frame(height: 1); Rectangle().fill(c).frame(height: 1) }
                    case 1: Rectangle().fill(c).frame(height: 3)
                    default: Rectangle().fill(c).frame(height: 1.2)
                    }
                }
            }
            .padding(.horizontal, t.fill == nil && plate == nil ? 2 : 8)
            .padding(.vertical, t.fill == nil && plate == nil ? 1 : 4)
            .background {
                if let p = plate { RoundedRectangle(cornerRadius: radius).fill(Color(uiColor: p)) }
            }
            .background {
                if let fc = fillColor {
                    switch t.fillMode ?? 2 {
                    case 0:
                        RoundedRectangle(cornerRadius: radius).fill(fc)
                    case 1:
                        RoundedRectangle(cornerRadius: radius).stroke(fc, lineWidth: 1.5)
                            .overlay(alignment: .top) { Rectangle().fill(fc).frame(height: 4).clipShape(RoundedRectangle(cornerRadius: radius)) }
                    default:
                        RoundedRectangle(cornerRadius: radius).stroke(fc, lineWidth: 1.5)
                    }
                }
            }
    }
}

/// 卡片樣式面板最下面的「模板」那一段
struct TextTemplateSection: View {
    let dark: Bool
    /// 編輯新文字方塊的預設（白板設定的「其他…」）：點模板＝設成預設
    let editingDefault: Bool
    let apply: (TextTemplate) -> Void
    /// 目前選取的方塊的樣子（新增模板時先照它填）；nil＝沒有選取方塊
    let current: () -> TextTemplate?
    @State private var list: [TextTemplate] = TextTemplates.all
    @State private var defaultID: UUID? = TextTemplates.defaultID
    @State private var editing: TextTemplate?
    @State private var isNew = false
    @State private var deleting: TextTemplate?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 2)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("模板")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(editingDefault ? "點一下＝新方塊用它" : "點一下套用・長按改")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(list) { t in cell(t) }
                Button {
                    var t = current() ?? TextTemplate(name: "", fill: nil, fillMode: nil, shape: nil, fontSize: 16, bold: false)
                    t.id = UUID()
                    t.name = TextTemplates.nextName()
                    isNew = true
                    editing = t
                } label: {
                    Label("新增", systemImage: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(RoundedRectangle(cornerRadius: 9).stroke(Color.gray.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                }
                .buttonStyle(.plain)
            }
        }
        .id("templates")
        .sheet(item: $editing) { t in
            TextTemplateEditor(template: t, dark: dark, isNew: isNew) { saved in
                TextTemplates.upsert(saved)
                reload()
            }
        }
        .alert("刪除模板「\(deleting?.name ?? "")」？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("取消", role: .cancel) { deleting = nil }
            Button("刪除", role: .destructive) {
                if let d = deleting { TextTemplates.remove(d.id) }
                deleting = nil
                reload()
            }
        } message: {
            Text("已經用這個模板的方塊不會變。")
        }
    }

    private func reload() {
        list = TextTemplates.all
        defaultID = TextTemplates.defaultID
    }

    private func cell(_ t: TextTemplate) -> some View {
        let isDefault = defaultID == t.id
        return Button {
            if editingDefault {
                TextTemplates.defaultID = t.id
                reload()
            }
            apply(t)
        } label: {
            ZStack(alignment: .topTrailing) {
                TextTemplatePreview(template: t, dark: dark)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(RoundedRectangle(cornerRadius: 9).fill(dark ? Color(white: 0.16) : Color(white: 0.97)))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(isDefault ? Color.accentColor : Color.gray.opacity(0.3), lineWidth: isDefault ? 2 : 1))
                if isDefault {
                    Text("預設")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor))
                        .padding(3)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                isNew = false
                editing = t
            } label: { Label("編輯…", systemImage: "slider.horizontal.3") }
            if !editingDefault, let cur = current() {
                Button {
                    var u = cur
                    u.id = t.id
                    u.name = t.name
                    TextTemplates.upsert(u)
                    reload()
                } label: { Label("用選取的方塊更新", systemImage: "arrow.triangle.2.circlepath") }
            }
            if isDefault {
                Button {
                    TextTemplates.defaultID = nil
                    reload()
                } label: { Label("不要當新方塊的預設", systemImage: "star.slash") }
            } else {
                Button {
                    TextTemplates.defaultID = t.id
                    reload()
                } label: { Label("設成新方塊的預設", systemImage: "star") }
            }
            Button {
                var c = t
                c.id = UUID()
                c.name = t.name + " 2"
                TextTemplates.upsert(c)
                reload()
            } label: { Label("複製一份", systemImage: "plus.square.on.square") }
            Button(role: .destructive) {
                deleting = t
            } label: { Label("刪除", systemImage: "trash") }
        }
    }
}

/// 建立／編輯模板：名稱、字級、粗體、字的顏色、對齊、畫記、框
struct TextTemplateEditor: View {
    @State var template: TextTemplate
    let dark: Bool
    let isNew: Bool
    let save: (TextTemplate) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var sizeText = ""

    private let sizes: [Double] = [12, 14, 16, 18, 20, 24, 28, 32, 40, 48]
    private let textColors: [[Double]] = [[0, 0, 0, 1], [1, 1, 1, 1], [0.5, 0.5, 0.5, 1], [0.86, 0.2, 0.2, 1],
                                          [0.94, 0.44, 0.29, 1], [0.97, 0.78, 0.31, 1], [0.3, 0.7, 0.35, 1],
                                          [0.451, 0.722, 1.0, 1], [0.27, 0.33, 0.83, 1], [0.6, 0.4, 0.85, 1]]
    private let markColors: [[Double]] = [[1.0, 0.85, 0.2], [0.98, 0.55, 0.65], [0.55, 0.85, 0.55],
                                          [0.451, 0.722, 1.0], [0.94, 0.44, 0.29]]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        TextTemplatePreview(template: template, dark: dark, maxFont: 34)
                            .padding(.vertical, 14)
                        Spacer()
                    }
                    .listRowBackground(dark ? Color(white: 0.16) : Color(white: 0.97))
                }
                Section("名稱") {
                    TextField("模板名稱", text: $template.name)
                }
                Section("字") {
                    HStack {
                        Text("字級")
                        Spacer()
                        TextField("16", text: $sizeText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                            .onChange(of: sizeText) { _, v in
                                if let d = Double(v.replacingOccurrences(of: "，", with: ".")), d >= 4, d <= 400 {
                                    template.fontSize = d
                                }
                            }
                        Stepper("", value: Binding(get: { template.fontSize }, set: {
                            template.fontSize = min(max($0, 4), 400)
                            sizeText = format(template.fontSize)
                        }), in: 4...400, step: 1)
                        .labelsHidden()
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(sizes, id: \.self) { s in
                                Button(format(s)) {
                                    template.fontSize = s
                                    sizeText = format(s)
                                }
                                .buttonStyle(.bordered)
                                .tint(template.fontSize == s ? Color.accentColor : Color.gray)
                            }
                        }
                    }
                    Toggle("粗體", isOn: $template.bold)
                    Picker("對齊", selection: $template.align) {
                        Text("靠左").tag(0)
                        Text("置中").tag(1)
                        Text("靠右").tag(2)
                    }
                    .pickerStyle(.segmented)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("字的顏色")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                autoChip(selected: template.rgba == nil) { template.rgba = nil }
                                ForEach(textColors.indices, id: \.self) { i in
                                    dot(textColors[i], selected: template.rgba == textColors[i]) { template.rgba = textColors[i] }
                                }
                            }
                            .padding(2)
                        }
                    }
                }
                Section("畫記") {
                    Picker("樣子", selection: Binding(get: { template.underline == true ? (template.underlineStyle ?? 0) : -1 }, set: { v in
                        if v < 0 {
                            template.underline = nil
                            template.underlineStyle = nil
                        } else {
                            template.underline = true
                            template.underlineStyle = v
                            if v == 3, template.underlineRGB == nil { template.underlineRGB = markColors[0] }
                        }
                    })) {
                        Text("沒有").tag(-1)
                        Text("底線").tag(0)
                        Text("粗").tag(1)
                        Text("雙").tag(2)
                        Text("螢光筆").tag(3)
                    }
                    .pickerStyle(.segmented)
                    if template.underline == true {
                        HStack(spacing: 8) {
                            autoChip(selected: template.underlineRGB == nil, title: "跟字一樣") { template.underlineRGB = nil }
                            ForEach(markColors.indices, id: \.self) { i in
                                dot(markColors[i], selected: template.underlineRGB == markColors[i]) { template.underlineRGB = markColors[i] }
                            }
                        }
                    }
                }
                Section("框") {
                    Picker("用法", selection: Binding(get: { template.fillMode ?? 2 }, set: {
                        template.fillMode = $0
                        if template.fill == nil { template.fill = TextBoxStyle.linkedFill }
                    })) {
                        Image(systemName: "rectangle.fill").tag(0)
                        Image(systemName: "rectangle.tophalf.inset.filled").tag(1)
                        Image(systemName: "rectangle").tag(2)
                    }
                    .pickerStyle(.segmented)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 7), spacing: 8) {
                        ForEach(TextBoxStyle.palette.indices, id: \.self) { i in
                            let c = TextBoxStyle.palette[i]
                            if let c = c {
                                dot(c, selected: template.fill == c) {
                                    template.fill = c
                                    if template.fillMode == nil { template.fillMode = 2 }
                                    if template.shape == nil { template.shape = 1 }
                                }
                            } else {
                                Button { template.fill = nil } label: {
                                    Image(systemName: "line.diagonal")
                                        .foregroundStyle(.red)
                                        .frame(width: 30, height: 30)
                                        .overlay(Circle().stroke(Color.primary.opacity(template.fill == nil ? 0.9 : 0.3), lineWidth: template.fill == nil ? 2 : 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Picker("形狀", selection: Binding(get: { template.shape ?? 1 }, set: {
                        template.shape = $0
                        if template.fill == nil { template.fill = TextBoxStyle.linkedFill }
                    })) {
                        Text("方").tag(0)
                        Text("圓角").tag(1)
                        Text("圓頭").tag(2)
                    }
                    .pickerStyle(.segmented)
                    Picker("底", selection: Binding(get: { template.back ?? 0 }, set: { template.back = $0 == 0 ? nil : $0 })) {
                        Text("沒有底").tag(0)
                        Text("底跟紙一樣").tag(1)
                        Text("底深一點").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
            }
            .navigationTitle(isNew ? "新增模板" : "編輯模板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("存起來") {
                        var t = template
                        t.name = t.name.trimmingCharacters(in: .whitespaces)
                        if t.name.isEmpty { t.name = TextTemplates.nextName() }
                        save(t)
                        dismiss()
                    }
                }
            }
            .onAppear { sizeText = format(template.fontSize) }
        }
    }

    private func format(_ d: Double) -> String {
        d == d.rounded() ? String(Int(d)) : String(format: "%.1f", d)
    }

    private func dot(_ rgb: [Double], selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(Color(uiColor: TextBoxStyle.color(rgb)))
                .frame(width: 26, height: 26)
                .overlay(Circle().stroke(Color.gray.opacity(0.4), lineWidth: 1))
                .padding(2)
                .overlay(Circle().stroke(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    private func autoChip(selected: Bool, title: String = "自動", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Capsule().fill(Color.gray.opacity(0.18)))
                .overlay(Capsule().stroke(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2))
        }
        .buttonStyle(.plain)
    }
}
