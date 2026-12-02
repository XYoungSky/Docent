import PDFKit
import SwiftUI

// 批注的界面：阅读区上方的批注工具条，以及跟着批注走的浮动元素（选中框、工具条、编辑卡片、注释气泡）。
// 浮动元素的位置由 PDF 视图算好放在 `MarkupController.layout` 里。

/// 阅读区上方居中的批注工具条：工具、颜色、保存。样式和录音条一致。
struct MarkupToolbar: View {
    @Environment(AppModel.self) private var model
    let markup: MarkupController
    @Namespace private var indicator

    var body: some View {
        HStack(spacing: 2) {
            tool(.select)
            separator
            tool(.highlight)
            tool(.underline)
            tool(.strikeOut)
            separator
            tool(.note)
            tool(.text)
            tool(.ink)
            separator
            // 颜色一直占着同样宽的位置：换工具时工具条不变宽变窄，按钮不会从鼠标底下挪走。
            // 「选择」时是高亮的颜色（选中文字后，浮动工具条上的「高亮」用它）
            let kind = markup.tool.kind ?? .highlight
            ColorSwatches(kind: kind, selected: markup.color(for: kind)) { markup.setColor($0, for: kind) }
                .frame(width: ColorSwatches.width(count: MarkupColor.allCases.count), alignment: .leading)
                .padding(.horizontal, 4)
            separator
            PopMenuButton(style: IconButtonStyle(size: 30, circular: true), items: saveItems) {
                Label(tr("保存", "Save"), systemImage: "square.and.arrow.down")
            }
            .overlay(alignment: .topTrailing) {
                if markup.canOverwrite && markup.hasUnsavedChanges {
                    Circle().fill(Theme.accent).frame(width: 6, height: 6).offset(x: -5, y: 5)
                        .allowsHitTesting(false)
                }
            }
            .help(saveHelp)
            Button {
                withAnimation(Motion.content) { markup.toolbarVisible = false }
            } label: {
                Label(tr("关闭批注工具条", "Close Markup Toolbar"), systemImage: "xmark")
            }
            .buttonStyle(IconButtonStyle(size: 30, circular: true))
            .help(tr("关闭批注工具条", "Close markup toolbar") + ShortcutStore.shared.hint(.toggleMarkup))
        }
        .padding(.horizontal, 4)
        .frame(height: 38)
        .background(Capsule().fill(Theme.surface))
        .overlay(Capsule().strokeBorder(Theme.border))
        .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
        // 换工具时：选中的底色滑到新工具上，颜色圆点换成这个工具的颜色
        .animation(Motion.snappy, value: markup.tool)
    }

    private func tool(_ value: MarkupController.Tool) -> some View {
        Button {
            markup.tool = markup.tool == value ? .select : value
        } label: {
            Label(value.title, systemImage: value.symbol)
        }
        .buttonStyle(IconButtonStyle(isOn: markup.tool == value, size: 30, circular: true, showsOnBackground: false))
        .background {
            if markup.tool == value {
                Circle()
                    .fill(Theme.accent.opacity(0.13))
                    .matchedGeometryEffect(id: "tool", in: indicator)
            }
        }
        .help(toolHelp(value))
    }

    private func toolHelp(_ value: MarkupController.Tool) -> String {
        switch value {
        case .select: tr("选择：点批注选中、拖动", "Select: click a mark to select or drag it")
        case .highlight, .underline, .strikeOut: value.title + tr("：拖选文字，松开就标上", ": drag over text to mark it")
            + (value == .highlight ? ShortcutStore.shared.hint(.highlight) : "")
        case .note: tr("便签：点页面贴一张", "Note: click the page to add one")
        case .text: tr("文字框：点页面输入文字", "Text box: click the page to type")
        case .ink: tr("画笔：在页面上拖动", "Pen: drag on the page to draw")
        }
    }

    private var saveHelp: String {
        guard markup.canOverwrite else { return tr("另存为带批注的 PDF", "Save a copy with markup") }
        return markup.hasUnsavedChanges ? tr("有改动还没写进原文件", "Some changes aren't in the original file yet")
            : tr("保存批注", "Save markup")
    }

    private var separator: some View {
        Rectangle().fill(Theme.border).frame(width: 1, height: 18).padding(.horizontal, 4)
    }

    private func saveItems() -> [PopMenuItem] {
        var items: [PopMenuItem] = []
        if markup.canOverwrite {
            items.append(PopMenuItem(tr("保存到原文件", "Save to Original File"), icon: "square.and.arrow.down", shortcut: "⌘S",
                                     enabled: markup.hasUnsavedChanges && !markup.isSaving) { model.saveMarkup() })
        }
        items.append(PopMenuItem(tr("另存为…", "Save As…"), icon: "square.and.arrow.down.on.square", shortcut: "⌥⇧⌘S",
                                 enabled: !markup.isSaving) { model.saveMarkupAs() })
        if markup.hasBackup {
            items.append(.separator)
            items.append(PopMenuItem(tr("恢复原文件…", "Restore Original File…"), icon: "clock.arrow.circlepath") { model.restoreOriginal() })
        }
        if !markup.canOverwrite {
            items.append(.note(tr("PPT、Word 课件只能另存为 PDF", "Slides and Word decks can only be saved as a PDF copy")))
        } else if !markup.hasUnsavedChanges {
            items.append(.note(tr("批注都已写进原文件", "All markup is in the original file")))
        }
        return items
    }
}

/// 一排颜色圆点。
struct ColorSwatches: View {
    let kind: Markup.Kind
    let selected: MarkupColor?
    let pick: (MarkupColor) -> Void

    /// 几个圆点排开的宽度（每个 24，间距 3）。
    static func width(count: Int) -> CGFloat {
        CGFloat(count) * 24 + CGFloat(max(count - 1, 0)) * 3
    }

    @Namespace private var ring

    var body: some View {
        HStack(spacing: 3) {
            ForEach(MarkupColor.palette(for: kind)) { color in
                Swatch(color: Color(nsColor: NSColor(markupHex: color.hex(for: kind)) ?? .gray), isOn: color == selected,
                       ring: ring) {
                    // 选中的圈滑到新颜色上
                    withAnimation(Motion.snappy) { pick(color) }
                }
                .help(color.title)
            }
        }
    }

    private struct Swatch: View {
        let color: Color
        let isOn: Bool
        let ring: Namespace.ID
        let action: () -> Void
        @ViewState private var hovering = false

        var body: some View {
            Button(action: action) {
                Circle()
                    .fill(color)
                    .overlay(Circle().strokeBorder(.black.opacity(0.12)))
                    .frame(width: 14, height: 14)
                    .padding(3)
                    .overlay {
                        if isOn {
                            Circle()
                                .strokeBorder(Theme.accent, lineWidth: 1.5)
                                .matchedGeometryEffect(id: "ring", in: ring)
                        }
                    }
                    .scaleEffect(hovering && !isOn ? 1.12 : 1)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(Motion.hover, value: hovering)
        }
    }
}

/// 跟着批注走的浮动元素。
struct MarkupOverlay: View {
    @Environment(AppModel.self) private var model
    let reader: ReaderModel

    var body: some View {
        let markup = reader.markup
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                ForEach(markup.layout.badges) { badge in
                    CommentBadge(text: badge.text) { markup.beginEditing(badge.id) }
                        .position(x: badge.point.x + 2, y: badge.point.y - 2)
                }
                if let anchor = markup.layout.anchor {
                    if let editing = markup.editing {
                        switch editing.target {
                        case .note, .comment:
                            NoteCard(markup: markup, editing: editing)
                                .position(cardPosition(anchor, in: geometry.size, beside: editing.target == .note))
                                // 换一个批注时是新的卡片：在新位置淡入，而不是从旧位置滑过去
                                .id("card-" + (editing.id ?? "new"))
                                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        case .text:
                            TextBoxEditor(markup: markup, editing: editing, scale: reader.scale)
                                .offset(x: anchor.minX, y: anchor.minY)
                                .id("text-" + (editing.id ?? "new"))
                        }
                    } else if let selected = markup.selected {
                        // 选中框和工具条按批注区分：点另一个批注时，旧的原地淡出，新的在新批注上收拢出现，
                        // 不从一处滑过整页到另一处
                        SelectionOutline(rect: anchor)
                            .id("outline-" + selected.id)
                            .transition(.opacity)
                        FloatingBar(rect: anchor, container: geometry.size, width: 300) {
                            SelectedMarkupBar(markup: markup, item: selected) { explain(selected) }
                        }
                        .id("bar-" + selected.id)
                    }
                }
            }
        }
        .animation(Motion.content, value: markup.selectedID)
        .animation(Motion.content, value: markup.editing?.id)
    }

    /// 卡片放在便签旁边（右边放不下放左边），注释放在标注下方（放不下放上方）。
    private func cardPosition(_ anchor: CGRect, in container: CGSize, beside: Bool) -> CGPoint {
        let size = NoteCard.size
        var x: CGFloat, y: CGFloat
        if beside {
            x = anchor.maxX + 10 + size.width / 2
            if x + size.width / 2 > container.width - 8 { x = anchor.minX - 10 - size.width / 2 }
            y = anchor.minY + size.height / 2
        } else {
            x = anchor.midX
            y = anchor.maxY + 10 + size.height / 2
            if y + size.height / 2 > container.height - 8 { y = anchor.minY - 10 - size.height / 2 }
        }
        x = min(max(x, size.width / 2 + 8), max(size.width / 2 + 8, container.width - size.width / 2 - 8))
        y = min(max(y, size.height / 2 + 8), max(size.height / 2 + 8, container.height - size.height / 2 - 8))
        return CGPoint(x: x, y: y)
    }

    private func explain(_ item: Markup) {
        let text = reader.markup.text(of: item.id)
        guard !text.isEmpty else { return }
        reader.markup.select(nil)
        model.chat.perform(.selection(.explain, text))
    }
}

/// 选中批注后的浮动工具条：颜色、注释、讲解、字号、删除。
private struct SelectedMarkupBar: View {
    let markup: MarkupController
    let item: Markup
    let explain: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ColorSwatches(kind: item.kind, selected: MarkupColor.matching(item.color, for: item.kind)) { color in
                markup.recolor(item.id, color)
            }
            .padding(.horizontal, 6)
            divider
            if item.kind.isTextMarkup {
                Button { markup.beginEditing(item.id) } label: {
                    Label(item.hasText ? tr("编辑注释", "Edit Comment") : tr("注释", "Comment"), systemImage: "text.bubble")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(TextButtonStyle(font: .system(size: 12.5)))
                Button(action: explain) {
                    Label(SelectionAction.explain.title, systemImage: SelectionAction.explain.symbol)
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(TextButtonStyle(font: .system(size: 12.5)))
                .disabled(AppModel.shared?.chat.isStreaming ?? false)
            }
            if item.kind == .text {
                Button { markup.changeFontSize(item.id, by: -2) } label: { Label(tr("缩小字号", "Smaller"), systemImage: "textformat.size.smaller") }
                    .buttonStyle(IconButtonStyle())
                    .help(tr("缩小字号", "Smaller text"))
                Button { markup.changeFontSize(item.id, by: 2) } label: { Label(tr("放大字号", "Larger"), systemImage: "textformat.size.larger") }
                    .buttonStyle(IconButtonStyle())
                    .help(tr("放大字号", "Larger text"))
                Button { markup.beginEditing(item.id) } label: { Label(tr("编辑文字", "Edit Text"), systemImage: "pencil") }
                    .buttonStyle(IconButtonStyle())
                    .help(tr("编辑文字（双击）", "Edit text (double-click)"))
            }
            divider
            Button { markup.delete(item.id) } label: { Label(tr("删除", "Delete"), systemImage: "trash") }
                .buttonStyle(IconButtonStyle())
                .help(tr("删除", "Delete") + " (⌫)")
        }
        .padding(.horizontal, 4)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Theme.surface)
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                .shadow(color: .black.opacity(0.05), radius: 1.5, y: 1)
        )
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.border))
    }

    private var divider: some View {
        Rectangle().fill(Theme.border).frame(width: 1, height: 16).padding(.horizontal, 2)
    }
}

/// 便签和注释的编辑卡片。
private struct NoteCard: View {
    static let size = CGSize(width: 268, height: 172)

    let markup: MarkupController
    let editing: MarkupController.Editing
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: editing.target == .note ? "note.text" : "text.bubble")
                    .foregroundStyle(Theme.text3)
                Text(editing.target == .note ? Markup.Kind.note.title : tr("注释", "Comment"))
                    .foregroundStyle(Theme.text2)
                Spacer(minLength: 4)
                if editing.target == .note {
                    ColorSwatches(kind: .note, selected: MarkupColor.matching(editing.color, for: .note)) { color in
                        markup.editing?.color = color.hex(for: .note)
                        markup.setColor(color, for: .note)
                    }
                }
                if editing.id != nil {
                    Button { markup.deleteEditing() } label: { Label(tr("删除", "Delete"), systemImage: "trash") }
                        .buttonStyle(IconButtonStyle(size: 24))
                        .help(editing.target == .note ? tr("删除便签", "Delete note") : tr("删除注释", "Delete comment"))
                }
            }
            .font(.system(size: 11.5))
            TextEditor(text: Binding(get: { markup.editing?.text ?? "" }, set: { markup.editing?.text = $0 }))
                .font(.system(size: 13))
                .foregroundStyle(Theme.text)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.hover))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(focused ? Theme.accent.opacity(0.5) : .clear, lineWidth: 1)
                )
                .onExitCommand { markup.endEditing() }
            HStack {
                Text(tr("⌘↩ 完成", "⌘↩ to finish"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.text3)
                Spacer()
                Button(tr("完成", "Done")) { markup.endEditing() }
                    .buttonStyle(TextButtonStyle(font: .system(size: 12.5, weight: .medium)))
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(12)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.surface)
                .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
                .shadow(color: .black.opacity(0.05), radius: 1.5, y: 1)
        )
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border))
        .onAppear { DispatchQueue.main.async { focused = true } }
    }
}

/// 文字框原地编辑：盖在文字框的位置上，字体和颜色与写进去的一致（按当前缩放）。Return 完成，⌥Return 换行。
private struct TextBoxEditor: View {
    let markup: MarkupController
    let editing: MarkupController.Editing
    let scale: Double
    @FocusState private var focused: Bool

    var body: some View {
        let size = editing.fontSize * scale
        TextField("", text: Binding(get: { markup.editing?.text ?? "" }, set: { markup.editing?.text = $0 }),
                  prompt: Text(tr("输入文字", "Type here")), axis: .vertical)
            .textFieldStyle(.plain)
            .font(Font(MarkupPDF.textFont(size: size)))
            .foregroundStyle(Color(nsColor: NSColor(markupHex: editing.color) ?? .black))
            .lineLimit(1...40)
            .focused($focused)
            .frame(width: max(editing.rect.width, 220) * scale, alignment: .topLeading)
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 3).fill(Theme.surface.opacity(0.92)))
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(Theme.accent.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            )
            .onSubmit { markup.endEditing() }
            .onExitCommand { markup.endEditing() }
            .onAppear { DispatchQueue.main.async { focused = true } }
            .help(tr("Return 完成，⌥Return 换行", "Return to finish, ⌥Return for a new line"))
    }
}

/// 带注释的标注末尾的小气泡：悬停看注释，点开编辑。
private struct CommentBadge: View {
    let text: String
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "text.bubble.fill")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Theme.accent))
                .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1))
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                .scaleEffect(hovering ? 1.15 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .help(text)
    }
}

/// 选中批注的虚线框：出现时从外面略大一圈收拢到批注上，像系统的焦点环。
private struct SelectionOutline: View {
    let rect: CGRect
    @ViewState private var settled = false

    var body: some View {
        let inset: CGFloat = settled ? 3 : 10
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .strokeBorder(Theme.accent.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            .frame(width: rect.width + inset * 2, height: rect.height + inset * 2)
            .position(x: rect.midX, y: rect.midY)
            .opacity(settled ? 1 : 0)
            .allowsHitTesting(false)
            .onAppear { withAnimation(Motion.pop) { settled = true } }
    }
}
