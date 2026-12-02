import PDFKit
import SwiftUI

struct ReaderPane: View {
    @Environment(AppModel.self) private var model
    let reader: ReaderModel

    var body: some View {
        PDFReaderView(reader: reader, dragSelectsRegion: model.settings.dragSelectsRegion,
                      contextItems: contextItems, markupItems: markupItems)
            .overlay { regionBox }
            .overlay { selectionBar }
            .overlay { regionBar }
            .overlay { MarkupOverlay(reader: reader) }
            .overlay(alignment: .top) {
                if reader.markup.toolbarVisible {
                    MarkupToolbar(markup: reader.markup)
                        .padding(.top, 10)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .overlay(alignment: .topTrailing) {
                if reader.finder.isVisible {
                    // 批注工具条也开着时排在它下面，窄窗口里两条不会叠在一起
                    FindBar(finder: reader.finder)
                        .padding(.top, reader.markup.toolbarVisible ? 56 : 10)
                        .padding(.trailing, 14)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(Motion.content, value: reader.markup.toolbarVisible)
            .animation(Motion.content, value: reader.finder.isVisible)
            .overlay(alignment: .bottom) {
                if let progress = reader.ocrProgress {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(tr("识别扫描页", "OCR") + " \(progress.done)/\(progress.total)")
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text2)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Capsule().fill(Theme.surface))
                    .overlay(Capsule().strokeBorder(Theme.border))
                    .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
                    .padding(.bottom, model.lectures.isRecording ? 64 : 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .help(tr("正在识别无文字层的页面", "Recognizing pages without a text layer"))
                }
            }
            .animation(Motion.panel, value: reader.ocrProgress == nil)
    }

    // MARK: 选中工具条

    private var selectionBar: some View {
        GeometryReader { geometry in
            // 高亮、下划线、删除线工具下，拖选的文字松开就标上，不弹这个工具条
            if reader.selectionBarVisible, let rect = reader.selectionRect, !reader.selection.isEmpty, reader.markup.tool == .select {
                FloatingBar(rect: rect, container: geometry.size, width: 420) {
                    SelectionBar(onMark: { mark($0) }, highlightColor: highlightColor) { action in run(action, text: reader.selection) }
                }
            }
        }
        .animation(Motion.content, value: reader.selectionBarVisible)
    }

    // MARK: 框选

    /// 框选的框：拖动中和框选之后都显示，跟着页面滚动。
    private var regionBox: some View {
        GeometryReader { _ in
            if let rect = reader.regionRect {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Theme.accent.opacity(0.08))
                    .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Theme.accent, lineWidth: 1.5))
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(Motion.hover, value: reader.region == nil && reader.regionRect == nil)
    }

    private var regionBar: some View {
        GeometryReader { geometry in
            if reader.regionBarVisible, reader.region != nil, let rect = reader.regionRect {
                FloatingBar(rect: rect, container: geometry.size, width: 380) {
                    SelectionBar(onCancel: { reader.clearRegion() }) { action in runRegion(action) }
                }
            }
        }
        .animation(Motion.content, value: reader.regionBarVisible)
    }

    private func runRegion(_ action: SelectionAction) {
        guard let region = reader.region else { return }
        reader.regionBarVisible = false
        if action == .ask {
            // 框留着，作为输入框里的引用随下一条提问发出
            model.chat.requestFocus()
        } else {
            model.chat.perform(.region(action, region, text: reader.regionText))
            reader.clearRegion()
        }
    }

    private var highlightColor: Color {
        let hex = reader.markup.color(for: .highlight).hex(for: .highlight)
        return Color(nsColor: NSColor(markupHex: hex) ?? .systemYellow)
    }

    /// 给选中的文字加高亮、下划线或删除线。
    private func mark(_ kind: Markup.Kind) {
        reader.selectionBarVisible = false
        reader.markup.markSelection(kind)
    }

    private func run(_ action: SelectionAction, text: String) {
        reader.selectionBarVisible = false
        if action == .ask {
            model.chat.requestFocus()
        } else {
            model.chat.perform(.selection(action, text))
            reader.pdf.clearSelection()
        }
    }

    // MARK: 右键菜单

    private func contextItems(_ selection: String?) -> [PopMenuItem] {
        if let text = selection {
            // 「提问」之后还要输入问题，菜单里按惯例带省略号
            return SelectionAction.allCases.map { action in
                PopMenuItem(action == .ask ? action.title + "…" : action.title, icon: action.symbol) { run(action, text: text) }
            } + [.separator] + [Markup.Kind.highlight, .underline, .strikeOut].map { kind in
                PopMenuItem(kind.title, icon: kind.symbol, shortcut: kind == .highlight ? ShortcutStore.shared.label(for: .highlight) : nil) {
                    mark(kind)
                }
            } + [
                .separator,
                PopMenuItem(tr("拷贝", "Copy"), icon: "doc.on.doc", shortcut: "⌘C") { NSPasteboard.copy(text) },
            ]
        }
        let page = reader.currentPage
        return [
            PopMenuItem(tr("讲解第 \(page) 页", "Explain Page \(page)"), icon: "sparkles", shortcut: ShortcutStore.shared.label(for: .explainPage), enabled: !model.chat.isStreaming) {
                model.chat.perform(.explainPage(auto: false))
            },
            PopMenuItem(tr("拷贝本页文字", "Copy Page Text"), icon: "doc.on.doc") {
                NSPasteboard.copy(reader.text?.text(ofPage: page) ?? reader.document.page(at: page - 1)?.string ?? "")
            },
            .separator,
            PopMenuItem(tr("放大", "Zoom In"), icon: "plus.magnifyingglass", shortcut: ShortcutStore.shared.label(for: .zoomIn)) { reader.pdf.zoomIn() },
            PopMenuItem(tr("缩小", "Zoom Out"), icon: "minus.magnifyingglass", shortcut: ShortcutStore.shared.label(for: .zoomOut)) { reader.pdf.zoomOut() },
            PopMenuItem(tr("适合窗口", "Fit to Window"), icon: "arrow.up.left.and.down.right.magnifyingglass", shortcut: ShortcutStore.shared.label(for: .fitToWindow)) { reader.pdf.fitToWindow() },
            .separator,
            PopMenuItem(tr("连续滚动", "Continuous"), icon: "rectangle.split.1x2", checked: reader.continuousScroll) { reader.setContinuousScroll(true) },
            PopMenuItem(tr("单页", "Single Page"), icon: "rectangle", checked: !reader.continuousScroll) { reader.setContinuousScroll(false) },
            .separator,
            PopMenuItem(reader.markup.toolbarVisible ? tr("隐藏批注工具条", "Hide Markup Toolbar") : tr("显示批注工具条", "Show Markup Toolbar"),
                        icon: "highlighter", shortcut: ShortcutStore.shared.label(for: .toggleMarkup)) {
                withAnimation(Motion.content) { reader.markup.toolbarVisible.toggle() }
            },
        ]
    }

    /// 右键点在批注上：编辑、讲解、换颜色、删除。
    private func markupItems(_ id: String) -> [PopMenuItem] {
        let markup = reader.markup
        guard let item = markup.item(id) else { return [] }
        var items: [PopMenuItem] = []
        switch item.kind {
        case .highlight, .underline, .strikeOut:
            items.append(PopMenuItem(item.hasText ? tr("编辑注释…", "Edit Comment…") : tr("添加注释…", "Add Comment…"), icon: "text.bubble") {
                markup.beginEditing(id)
            })
            let text = markup.text(of: id)
            items.append(PopMenuItem(SelectionAction.explain.title, icon: SelectionAction.explain.symbol,
                                     enabled: !text.isEmpty && !model.chat.isStreaming) {
                markup.select(nil)
                model.chat.perform(.selection(.explain, text))
            })
            items.append(PopMenuItem(tr("拷贝文字", "Copy Text"), icon: "doc.on.doc", enabled: !text.isEmpty) { NSPasteboard.copy(text) })
        case .note:
            items.append(PopMenuItem(tr("编辑便签…", "Edit Note…"), icon: "note.text") { markup.beginEditing(id) })
        case .text:
            items.append(PopMenuItem(tr("编辑文字…", "Edit Text…"), icon: "pencil") { markup.beginEditing(id) })
        case .ink:
            break
        }
        items.append(.separator)
        items.append(.header(tr("颜色", "Color")))
        let current = MarkupColor.matching(item.color, for: item.kind)
        for color in MarkupColor.palette(for: item.kind) {
            items.append(PopMenuItem(color.title, checked: color == current) { markup.recolor(id, color) })
        }
        items.append(.separator)
        items.append(PopMenuItem(tr("删除\(item.kind.title)", "Delete \(item.kind.title)"), icon: "trash", shortcut: "⌫", destructive: true) { markup.delete(id) })
        return items
    }
}

/// 把浮动工具条摆在目标上方（放不下时放在下方），并且不超出阅读区。
struct FloatingBar<Content: View>: View {
    let rect: CGRect
    let container: CGSize
    /// 工具条按内容自适应宽度，这里的宽度只用于贴边时的位置估算。
    let width: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        let height: CGFloat = 36
        let above = rect.minY - height / 2 - 10
        let y = above > height / 2 + 6 ? above : min(rect.maxY + height / 2 + 10, container.height - height / 2 - 6)
        let x = min(max(rect.midX, width / 2 + 8), container.width - width / 2 - 8)
        content
            .frame(height: height)
            .fixedSize()
            .position(x: x, y: y)
            .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: above > 0 ? .bottom : .top)))
    }
}

/// 选中文字（或框选区域）上方的浮动工具条。
private struct SelectionBar: View {
    /// 框选时显示“取消”。
    var onCancel: (() -> Void)?
    /// 选中文字时显示高亮、下划线、删除线（框选时没有）。
    var onMark: ((Markup.Kind) -> Void)?
    var highlightColor: Color = .yellow
    let action: (SelectionAction) -> Void

    var body: some View {
        HStack(spacing: 0) {
            item(.explain)
            item(.translate)
            item(.example)
            Rectangle().fill(Theme.border).frame(width: 1, height: 16).padding(.horizontal, 2)
            item(.ask)
            if let onMark {
                Rectangle().fill(Theme.border).frame(width: 1, height: 16).padding(.horizontal, 2)
                markButton(.highlight, tint: highlightColor, onMark)
                markButton(.underline, tint: nil, onMark)
                markButton(.strikeOut, tint: nil, onMark)
            }
            if let onCancel {
                Button(action: onCancel) {
                    Label(tr("取消", "Cancel"), systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(TextButtonStyle(font: .system(size: 12.5)))
                .help(tr("取消框选", "Clear selection box") + " (Esc)")
            }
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

    private func markButton(_ kind: Markup.Kind, tint: Color?, _ mark: @escaping (Markup.Kind) -> Void) -> some View {
        Button { mark(kind) } label: {
            Label {
                Text(kind.title)
            } icon: {
                // 高亮的图标右下角带一个当前颜色的小圆点
                Image(systemName: kind.symbol)
                    .overlay(alignment: .bottomTrailing) {
                        if let tint {
                            Circle().fill(tint)
                                .overlay(Circle().strokeBorder(.black.opacity(0.15)))
                                .frame(width: 6, height: 6)
                                .offset(x: 3, y: 2)
                        }
                    }
            }
        }
        .buttonStyle(IconButtonStyle())
        .help(kind.title + (kind == .highlight ? ShortcutStore.shared.hint(.highlight) : ""))
    }

    private func item(_ value: SelectionAction) -> some View {
        Button { action(value) } label: {
            Label(value.title, systemImage: value.symbol)
                .labelStyle(.titleAndIcon)
                .font(.system(size: 12.5))
        }
        .buttonStyle(TextButtonStyle(font: .system(size: 12.5)))
    }
}
