import PDFKit
import SwiftUI

// 侧边栏的「页面」和「目录」。

/// 侧边栏顶部切换的三种内容。原始值存在 UserDefaults 里，定下后不改。
enum SidebarMode: String, CaseIterable {
    case files, pages, outline

    var title: String {
        switch self {
        case .files: tr("文件", "Files")
        case .pages: tr("页面", "Pages")
        case .outline: tr("目录", "Outline")
        }
    }
}

// MARK: - 页面

/// 当前课件每一页的缩略图。当前页描强调色的边，有批注的页角上有标记；点击跳过去，翻页时跟着滚。
struct PageThumbnails: View {
    let reader: ReaderModel

    var body: some View {
        GeometryReader { geometry in
            let width = min(max(geometry.size.width - 72, 72), 180)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(0..<reader.pageCount, id: \.self) { index in
                            ThumbnailCell(reader: reader, number: index + 1, width: width,
                                          isCurrent: reader.currentPage == index + 1,
                                          hasMarkup: reader.markup.pagesWithMarkup.contains(index + 1))
                                .id(index + 1)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .scrollIndicators(.automatic)
                .onAppear { proxy.scrollTo(reader.currentPage, anchor: .center) }
                // 只在当前页滚出视野时才滚（anchor 为 nil 时滚动最少的距离）
                .onChange(of: reader.currentPage) { _, page in
                    withAnimation(Motion.content) { proxy.scrollTo(page) }
                }
            }
        }
    }
}

private struct ThumbnailCell: View {
    let reader: ReaderModel
    let number: Int
    let width: CGFloat
    let isCurrent: Bool
    let hasMarkup: Bool
    @ViewState private var image: CGImage?
    @ViewState private var hovering = false

    var body: some View {
        Button { reader.pdf.go(to: number) } label: {
            VStack(spacing: 5) {
                ZStack {
                    Rectangle().fill(Color.white)
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .transition(.opacity)
                    }
                }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(isCurrent ? Theme.accent : Theme.border, lineWidth: isCurrent ? 2 : 1)
                )
                .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
                .overlay(alignment: .topTrailing) {
                    if hasMarkup {
                        Image(systemName: "highlighter")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(Theme.accent))
                            .overlay(Circle().strokeBorder(Theme.sidebar, lineWidth: 1.5))
                            .offset(x: 6, y: -6)
                            .help(tr("这一页有批注", "This page has markup"))
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                Text("\(number)")
                    .font(.system(size: 11, weight: isCurrent ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(isCurrent ? Theme.accent : Theme.text3)
            }
            .padding(.top, 8)
            .padding(.bottom, 5)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovering && !isCurrent ? Theme.hover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .animation(Motion.content, value: hasMarkup)
        .help(tr("第 \(number) 页", "Page \(number)"))
        .task(id: number) {
            let rendered = await reader.thumbnails.image(page: number)
            withAnimation(Motion.hover) { image = rendered }
        }
    }

    /// 按页面的宽高比（读界面上的文档，不用等渲染）。
    private var height: CGFloat {
        guard let page = reader.document.page(at: number - 1) else { return width * 0.75 }
        let size = ThumbnailRenderer.displaySize(of: page)
        return (width * size.height / max(size.width, 1)).rounded()
    }
}

// MARK: - 目录

/// 课件自带的目录：可以折叠，当前所在的章节高亮，点击跳过去。没有目录时引导去看学习路线图。
struct OutlineList: View {
    @Bindable var reader: ReaderModel
    @Namespace private var selection

    var body: some View {
        Group {
            if let outline = reader.outline {
                if outline.isEmpty { emptyState } else { list(outline) }
            } else {
                Color.clear
            }
        }
        .onAppear { reader.loadOutline() }
    }

    private func list(_ outline: DeckOutline) -> some View {
        let rows = outline.visible(expanded: reader.outlineExpanded)
        let current = outline.current(page: reader.currentPage, expanded: reader.outlineExpanded)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { item in
                        OutlineRow(item: item, isExpanded: reader.outlineExpanded.contains(item.id),
                                   isCurrent: item.id == current, selection: selection,
                                   toggle: { toggle(item) }, open: { reader.open(item) })
                            .id(item.id)
                            .transition(.opacity.combined(with: .offset(y: -4)))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.automatic)
            .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
            .onChange(of: current) { _, id in
                if let id { withAnimation(Motion.content) { proxy.scrollTo(id) } }
            }
        }
    }

    private func toggle(_ item: DeckOutline.Item) {
        withAnimation(Motion.snappy) {
            if reader.outlineExpanded.contains(item.id) {
                reader.outlineExpanded.remove(item.id)
            } else {
                reader.outlineExpanded.insert(item.id)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "list.bullet.indent")
                .font(.system(size: 20))
                .foregroundStyle(Theme.text3)
                .padding(.bottom, 2)
            Text(tr("这份课件没有自带目录", "This deck has no outline"))
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.text2)
            Text(tr("学习路线图可以把课件整理成知识结构", "The study roadmap can map out the deck's structure"))
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text3)
                .multilineTextAlignment(.center)
            Button(tr("打开学习路线图", "Open Study Roadmap")) { RoadmapWindow.shared.show() }
                .buttonStyle(OutlineButtonStyle())
                .padding(.top, 4)
                .help(tr("学习路线图", "Study roadmap") + ShortcutStore.shared.hint(.roadmap))
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct OutlineRow: View {
    let item: DeckOutline.Item
    let isExpanded: Bool
    let isCurrent: Bool
    let selection: Namespace.ID
    let toggle: () -> Void
    let open: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Group {
                if item.hasChildren {
                    Button(action: toggle) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Theme.text3)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 16, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isExpanded ? tr("折叠", "Collapse") : tr("展开", "Expand"))
                } else {
                    Color.clear.frame(width: 16, height: 1)
                }
            }
            Text(item.title)
                .font(.system(size: 13, weight: isCurrent ? .medium : .regular))
                .foregroundStyle(Theme.text.opacity(isCurrent ? 1 : 0.86))
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let page = item.page {
                Text("\(page)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(isCurrent ? Theme.accent : Theme.text3)
            }
        }
        .padding(.leading, 2 + CGFloat(item.depth) * 14)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .frame(minHeight: 28)
        .background {
            if isCurrent {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Theme.selected)
                    .matchedGeometryEffect(id: "outline", in: selection)
            } else if hovering {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Theme.hover)
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .help(item.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: tr("打开", "Open"), open)
    }
}
