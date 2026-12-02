import AppKit
import SwiftUI

/// 设置窗口：自己管理 NSWindow，便于隐藏标题栏、统一外观。
@MainActor
enum SettingsWindow {
    private static var window: NSWindow?

    /// - Parameter section: 打开后切换到的分区；为空时停留在上次的分区。
    static func show(_ section: SettingsSection? = nil) {
        if let section { SettingsRouter.shared.section = section }
        guard let model = AppModel.shared else { return }
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView()
                .environment(model)
                .environment(model.settings))
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = Theme.panelNSColor
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 760, height: 540))
            window.center()
            self.window = window
        }
        window?.title = tr("设置", "Settings")
        window?.makeKeyAndOrderFront(nil)
        // 不自动聚焦第一个输入框
        DispatchQueue.main.async { window?.makeFirstResponder(nil) }
        NSApp.activate()
    }
}

/// 设置窗口当前显示的分区，放在窗口之外，便于从 AI 面板等处直接跳到某个分区。
@MainActor
@Observable
final class SettingsRouter {
    static let shared = SettingsRouter()
    var section: SettingsSection = .model
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case model, explain, explanationStyle, notes, recording, appearance, shortcuts, data

    /// 课堂录音只在 macOS 26+ 提供。
    static var visible: [SettingsSection] { allCases.filter { $0 != .recording || LectureController.isSupported } }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .model: tr("模型", "Model")
        case .explain: tr("讲解", "Tutor")
        case .explanationStyle: tr("讲解风格", "Explanation style")
        case .notes: tr("学习档案", "Study notes")
        case .recording: tr("课堂录音", "Lectures")
        case .appearance: tr("外观", "Appearance")
        case .shortcuts: tr("快捷键", "Shortcuts")
        case .data: tr("数据", "Data")
        }
    }

    var icon: String {
        switch self {
        case .model: "cpu"
        case .explain: "sparkles"
        case .explanationStyle: "slider.horizontal.3"
        case .notes: "person.text.rectangle"
        case .recording: "mic"
        case .appearance: "paintbrush"
        case .shortcuts: "keyboard"
        case .data: "externaldrive"
        }
    }
}

struct SettingsView: View {
    private var router: SettingsRouter { SettingsRouter.shared }
    private var section: SettingsSection { router.section }
    @Namespace private var selection
    /// 新的一页从哪边进来：往下选分区时从下面，往上时从上面。
    @ViewState private var direction: Edge = .bottom

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Theme.border).frame(width: 1)
            // 每个分区一个 ScrollView，换分区时整个换掉：新的从顶部开始，不沿用上一页的滚动位置；
            // 放在 ZStack 里，新旧两页叠在原处，一页滑出、一页滑入
            ZStack(alignment: .top) {
                page
                    .id(section)
                    .transition(.page(from: direction))
            }
            .clipped()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.panel)
        }
        .frame(width: 760, height: 540)
        .ignoresSafeArea()
        .onChange(of: section) { ShortcutStore.shared.endRecording() }
        .onDisappear { ShortcutStore.shared.endRecording() }
    }

    private func select(_ item: SettingsSection) {
        guard item != section else { return }
        let order = SettingsSection.visible
        let forward = (order.firstIndex(of: item) ?? 0) > (order.firstIndex(of: section) ?? 0)
        // 先换方向，下一轮再换分区：SwiftUI 移除旧的一页时，用的是它上一次渲染时带的过渡，
        // 同一轮里改方向，旧的一页还会按上次的方向滑出
        direction = forward ? .bottom : .top
        DispatchQueue.main.async {
            withAnimation(Motion.snappy) { router.section = item }
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(section.title)
                    .font(.system(size: 22, weight: .semibold, design: .serif))
                    .foregroundStyle(Theme.text)
                Group {
                    switch section {
                    case .model: ModelSettings()
                    case .explain: ExplainSettings()
                    case .explanationStyle: ExplanationStyleSettings()
                    case .notes: NotesSettings()
                    case .recording: RecordingSettings()
                    case .appearance: AppearanceSettings()
                    case .shortcuts: ShortcutSettings()
                    case .data: DataSettings()
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 44)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Color.clear.frame(height: 48)
            ForEach(SettingsSection.visible) { item in
                SectionButton(section: item, selected: section == item, namespace: selection) { select(item) }
            }
            Spacer()
            Text("\(AppInfo.name) \(AppInfo.version)")
                .font(.system(size: 11))
                .foregroundStyle(Theme.text3)
                .padding(.leading, 10)
                .padding(.bottom, 14)
        }
        .padding(.horizontal, 10)
        .frame(width: 190)
        .background(Theme.sidebar)
    }
}

private struct SectionButton: View {
    let section: SettingsSection
    let selected: Bool
    let namespace: Namespace.ID
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: section.icon)
                    .font(.system(size: 12.5))
                    .foregroundStyle(selected ? Theme.accent : Theme.text2)
                    .frame(width: 16)
                Text(section.title)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .foregroundStyle(Theme.text)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background {
                // 选中的底色在分区之间滑动，和主窗口侧边栏一致
                if selected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Theme.selected)
                        .matchedGeometryEffect(id: "section", in: namespace)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Theme.hover)
                        .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
    }
}
