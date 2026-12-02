import SwiftUI

/// 阅读区顶栏：路径、翻页、缩放。
struct ReaderHeader: View {
    @Environment(AppModel.self) private var model
    @AppStorage(PanelKeys.showsSidebar) private var showsSidebar = true
    @AppStorage(PanelKeys.showsChat) private var showsChat = true
    @ViewState private var editingPage = false
    @ViewState private var jumpText = ""
    @FocusState private var pageFieldFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            if !showsSidebar {
                Color.clear.frame(width: Theme.trafficLightsWidth - 8)
                    .transition(.identity)
                Button {
                    withAnimation(Motion.panel) { showsSidebar = true }
                } label: {
                    Label(tr("显示侧边栏", "Show Sidebar"), systemImage: "sidebar.left")
                }
                .buttonStyle(IconButtonStyle())
                .help(tr("显示侧边栏", "Show sidebar") + ShortcutStore.shared.hint(.toggleSidebar))
                .padding(.trailing, 6)
            }

            breadcrumb
                .padding(.leading, showsSidebar ? 10 : 0)

            Spacer(minLength: 12)

            if let reader = model.reader {
                pageControls(reader)
                divider
                zoomControls(reader)
                divider
                Button {
                    reader.setContinuousScroll(!reader.continuousScroll)
                } label: {
                    Label(tr("显示方式", "Layout"), systemImage: reader.continuousScroll ? "rectangle.split.1x2" : "rectangle")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(IconButtonStyle())
                .help((reader.continuousScroll ? tr("连续滚动", "Continuous") : tr("单页", "Single page")) + ShortcutStore.shared.hint(.toggleLayout))

                findButton(reader)
                markupButton(reader.markup)

                if LectureController.isSupported {
                    RecordButton()
                }

                if !showsChat {
                    Button {
                        withAnimation(Motion.panel) { showsChat = true }
                    } label: {
                        Label(tr("AI 讲解", "AI"), systemImage: "sparkles")
                    }
                    .buttonStyle(IconButtonStyle(isOn: true))
                    .help(tr("显示 AI 面板", "Show AI panel") + ShortcutStore.shared.hint(.toggleChat))
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Theme.barHeight)
        .background(WindowDragArea())
        // 与面板开合同步：给红绿灯让位的空白随动画展开/收起
        .animation(Motion.panel, value: showsSidebar)
        .animation(Motion.panel, value: showsChat)
    }

    private var divider: some View {
        Rectangle()
            .fill(Theme.border)
            .frame(width: 1, height: 16)
            .padding(.horizontal, 6)
    }

    @ViewBuilder
    private var breadcrumb: some View {
        HStack(spacing: 6) {
            if let folder = folderPath {
                Text(folder)
                    .foregroundStyle(Theme.text3)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .layoutPriority(0)
                Text("/")
                    .foregroundStyle(Theme.text3.opacity(0.7))
            }
            Text(title)
                .fontWeight(.medium)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
        }
        .font(.system(size: 13))
        .help(model.selectedFile?.path ?? "")
    }

    private var title: String {
        switch model.phase {
        case .ready(let reader): reader.title
        case .loading(let name), .converting(let name, _), .failed(let name, _): name
        case .empty: AppInfo.name
        }
    }

    /// 课件相对课程文件夹的目录，例如「ADS205 / Lecture」。
    private var folderPath: String? {
        guard let root = model.library.rootURL, let file = model.selectedFile else { return nil }
        let folder = file.deletingLastPathComponent().path
        guard folder.hasPrefix(root.path) else { return nil }
        let relative = folder.dropFirst(root.path.count).split(separator: "/").map(String.init)
        return ([root.lastPathComponent] + relative).joined(separator: " / ")
    }

    private func pageControls(_ reader: ReaderModel) -> some View {
        HStack(spacing: 0) {
            Button { reader.pdf.previous() } label: { Label(tr("上一页", "Previous"), systemImage: "chevron.left") }
                .buttonStyle(IconButtonStyle(size: 26))
                .disabled(reader.currentPage <= 1)
                .help(tr("上一页", "Previous page") + ShortcutStore.shared.hint(.previousPage))

            // 点按页码直接原地输入跳转
            Group {
                if editingPage {
                    HStack(spacing: 4) {
                        TextField("", text: $jumpText)
                            .textFieldStyle(.plain)
                            .multilineTextAlignment(.center)
                            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.text)
                            .focused($pageFieldFocused)
                            .frame(width: 32, height: 22)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.accent.opacity(0.7)))
                            .onSubmit { jump(reader) }
                            .onExitCommand { editingPage = false }
                        Text("/ \(reader.pageCount)")
                            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.text2)
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 28)
                    .transition(.opacity)
                } else {
                    Button {
                        jumpText = "\(reader.currentPage)"
                        editingPage = true
                        DispatchQueue.main.async { pageFieldFocused = true }
                    } label: {
                        Text("\(reader.currentPage) / \(reader.pageCount)")
                            .monospacedDigit()
                            .contentTransition(.numericText(value: Double(reader.currentPage)))
                            .animation(Motion.snappy, value: reader.currentPage)
                    }
                    .buttonStyle(TextButtonStyle())
                    .help(tr("跳转到页", "Go to page"))
                    .transition(.opacity)
                }
            }
            .animation(Motion.hover, value: editingPage)
            .onChange(of: pageFieldFocused) { _, focused in
                if !focused { editingPage = false }
            }

            Button { reader.pdf.next() } label: { Label(tr("下一页", "Next"), systemImage: "chevron.right") }
                .buttonStyle(IconButtonStyle(size: 26))
                .disabled(reader.currentPage >= reader.pageCount)
                .help(tr("下一页", "Next page") + ShortcutStore.shared.hint(.nextPage))
        }
    }

    private func zoomControls(_ reader: ReaderModel) -> some View {
        HStack(spacing: 0) {
            Button { reader.pdf.zoomOut() } label: { Label(tr("缩小", "Zoom Out"), systemImage: "minus") }
                .buttonStyle(IconButtonStyle(size: 26))
                .help(tr("缩小", "Zoom out") + ShortcutStore.shared.hint(.zoomOut))
            Button { reader.pdf.fitToWindow() } label: {
                Text("\(Int((reader.scale * 100).rounded()))%")
                    .monospacedDigit()
                    .contentTransition(.numericText(value: reader.scale))
                    .animation(Motion.snappy, value: Int((reader.scale * 100).rounded()))
                    .frame(minWidth: 38)
            }
            .buttonStyle(TextButtonStyle())
            .help(tr("适合窗口", "Fit to window") + ShortcutStore.shared.hint(.fitToWindow))
            Button { reader.pdf.zoomIn() } label: { Label(tr("放大", "Zoom In"), systemImage: "plus") }
                .buttonStyle(IconButtonStyle(size: 26))
                .help(tr("放大", "Zoom in") + ShortcutStore.shared.hint(.zoomIn))
        }
    }

    /// 文档内搜索的开关。
    private func findButton(_ reader: ReaderModel) -> some View {
        Button {
            if reader.finder.isVisible { reader.finder.close() } else { reader.finder.show(prefill: reader.selection) }
        } label: {
            Label(tr("查找", "Find"), systemImage: "magnifyingglass")
        }
        .buttonStyle(IconButtonStyle(isOn: reader.finder.isVisible))
        .help(tr("在课件中查找", "Find in deck") + " ⌘F")
    }

    /// 批注工具条的开关。PDF 课件有改动还没写进原文件时，右上角有个小点。
    private func markupButton(_ markup: MarkupController) -> some View {
        Button {
            withAnimation(Motion.content) { markup.toolbarVisible.toggle() }
        } label: {
            Label(tr("批注", "Markup"), systemImage: "highlighter")
        }
        .buttonStyle(IconButtonStyle(isOn: markup.toolbarVisible))
        .overlay(alignment: .topTrailing) {
            if markup.canOverwrite && markup.hasUnsavedChanges {
                Circle().fill(Theme.accent).frame(width: 6, height: 6).offset(x: -5, y: 5)
                    .allowsHitTesting(false)
            }
        }
        .help((markup.toolbarVisible ? tr("隐藏批注工具条", "Hide markup toolbar") : tr("批注：高亮、注释、便签、画笔", "Markup: highlight, comment, note, pen"))
              + ShortcutStore.shared.hint(.toggleMarkup))
    }

    private func jump(_ reader: ReaderModel) {
        if let page = Int(jumpText.trimmingCharacters(in: .whitespaces)), (1...reader.pageCount).contains(page) {
            reader.pdf.go(to: page)
        }
        editingPage = false
        reader.pdf.focus()
    }
}
