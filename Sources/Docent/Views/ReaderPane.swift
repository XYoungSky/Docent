import PDFKit
import SwiftUI

struct ReaderPane: View {
    @Environment(AppModel.self) private var model
    let reader: ReaderModel

    var body: some View {
        PDFReaderView(reader: reader, dragSelectsRegion: model.settings.dragSelectsRegion, contextItems: contextItems)
            .overlay { regionBox }
            .overlay { selectionBar }
            .overlay { regionBar }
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
            if reader.selectionBarVisible, let rect = reader.selectionRect, !reader.selection.isEmpty {
                FloatingBar(rect: rect, container: geometry.size, width: 320) {
                    SelectionBar { action in run(action, text: reader.selection) }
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
        ]
    }
}

/// 把浮动工具条摆在目标上方（放不下时放在下方），并且不超出阅读区。
private struct FloatingBar<Content: View>: View {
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
    let action: (SelectionAction) -> Void

    var body: some View {
        HStack(spacing: 0) {
            item(.explain)
            item(.translate)
            item(.example)
            Rectangle().fill(Theme.border).frame(width: 1, height: 16).padding(.horizontal, 2)
            item(.ask)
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

    private func item(_ value: SelectionAction) -> some View {
        Button { action(value) } label: {
            Label(value.title, systemImage: value.symbol)
                .labelStyle(.titleAndIcon)
                .font(.system(size: 12.5))
        }
        .buttonStyle(TextButtonStyle(font: .system(size: 12.5)))
    }
}
