import SwiftUI

/// AI 面板顶栏的「会话历史」（v2.3）：这份课件的所有会话，点一个切过去。
struct SessionsButton: View {
    @Environment(AppModel.self) private var model
    @ViewState private var showing = false

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            Label(tr("会话历史", "Chat History"), systemImage: "clock.arrow.circlepath")
        }
        .buttonStyle(IconButtonStyle(isOn: showing))
        .disabled(model.reader == nil)
        .help(tr("会话历史", "Chat history"))
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            SessionsList(chat: model.chat) { showing = false }
        }
    }
}

private struct SessionsList: View {
    let chat: ChatController
    let dismiss: () -> Void
    @ViewState private var query = ""
    /// 正在改名的会话；`current` 表示当前会话。
    @ViewState private var renaming: Target?
    @ViewState private var draft = ""
    @FocusState private var fieldFocused: Bool

    enum Target: Hashable {
        case current
        case archived(UUID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(tr("会话", "Chats"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                Button(tr("新会话", "New Chat")) {
                    chat.newSession()
                    dismiss()
                }
                .buttonStyle(TextButtonStyle(font: .system(size: 12)))
                .disabled(!chat.hasMessages)
            }

            if chat.sessions.count > 6 {
                TextField(tr("搜索会话", "Search chats"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    row(target: .current, title: chat.sessionTitle,
                        detail: chat.hasMessages ? tr("当前会话", "Current") : tr("当前会话 · 还没有消息", "Current · empty"),
                        isCurrent: true)
                    let shown = filtered
                    if !shown.isEmpty {
                        Divider().padding(.vertical, 4)
                    }
                    ForEach(shown) { session in
                        row(target: .archived(session.id), title: session.title,
                            detail: Self.dateLabel(session.updatedAt) + " · " + tr("\(session.messageCount) 条", "\(session.messageCount) messages"),
                            isCurrent: false)
                            .transition(.row)
                    }
                    if chat.sessions.isEmpty {
                        Text(tr("开新会话后，之前的会话会留在这里", "Earlier chats appear here after you start a new one"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.text3)
                            .padding(.horizontal, 8)
                            .padding(.top, 6)
                    } else if shown.isEmpty {
                        Text(tr("无匹配项", "No matches"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.text3)
                            .padding(.horizontal, 8)
                    }
                }
                .animation(Motion.content, value: chat.sessions.map(\.id))
            }
            .frame(maxHeight: 340)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .background(Theme.panel)
    }

    private var filtered: [ChatStore.SessionSummary] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return chat.sessions }
        return chat.sessions.filter { $0.title.localizedCaseInsensitiveContains(needle) }
    }

    @ViewBuilder
    private func row(target: Target, title: String, detail: String, isCurrent: Bool) -> some View {
        if renaming == target {
            TextField(tr("会话名", "Chat name"), text: $draft)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12.5))
                .focused($fieldFocused)
                .onSubmit { commitRename() }
                .onExitCommand { renaming = nil }
                .onAppear { fieldFocused = true }
                .padding(.vertical, 4)
        } else {
            SessionRow(title: title, detail: detail, isCurrent: isCurrent) {
                if case .archived(let id) = target {
                    chat.switchSession(to: id)
                    dismiss()
                }
            } onDelete: {
                if case .archived(let id) = target { withAnimation(Motion.content) { chat.deleteSession(id) } }
            }
            .popContextMenu {
                var items = [PopMenuItem(tr("重命名", "Rename"), icon: "pencil") {
                    draft = title
                    renaming = target
                }]
                if case .archived(let id) = target {
                    items.append(PopMenuItem(tr("删除", "Delete"), icon: "trash", destructive: true) {
                        withAnimation(Motion.content) { chat.deleteSession(id) }
                    })
                }
                return items
            }
        }
    }

    private func commitRename() {
        guard let target = renaming else { return }
        switch target {
        case .current: chat.renameSession(nil, to: draft)
        case .archived(let id): chat.renameSession(id, to: draft)
        }
        renaming = nil
    }

    /// 今天显示时间，昨天写“昨天”，今年的写月日，更早的带年份。
    static func dateLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: Localizer.shared.isEnglish ? "en_US" : "zh_CN")
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: date)
        }
        if calendar.isDateInYesterday(date) { return tr("昨天", "Yesterday") }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: Date())
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "yMMMd")
        return formatter.string(from: date)
    }
}

private struct SessionRow: View {
    let title: String
    let detail: String
    let isCurrent: Bool
    let action: () -> Void
    let onDelete: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isCurrent ? "bubble.left.and.text.bubble.right.fill" : "bubble.left.and.text.bubble.right")
                    .font(.system(size: 11.5))
                    .foregroundStyle(isCurrent ? Theme.accent : Theme.text3)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: isCurrent ? .medium : .regular))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.text3)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if hovering && !isCurrent {
                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.text3)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(tr("删除这个会话", "Delete this chat"))
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isCurrent ? Theme.selected : (hovering ? Theme.hover : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .help(title)
    }
}
