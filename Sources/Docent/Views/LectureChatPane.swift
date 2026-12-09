import SwiftUI

/// 「课堂录音」窗口右侧的录音问答（v2.3）：就选中的这节课提问，回答里的录音时间可以点着回放。
struct LectureChatPane: View {
    let chat: LectureChatController
    let bridge: ChatWebBridge
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            ChatWebView(bridge: bridge)
            LectureComposer(chat: chat)
        }
        .background(Theme.panel)
        .onChange(of: chat.settings.chatFontSize) { chat.refresh() }
        .onChange(of: chat.settings.chatSerif) { chat.refresh() }
        .onChange(of: Localizer.shared.code) { chat.refresh() }
    }

    private var header: some View {
        HStack(spacing: 2) {
            Text(tr("录音问答", "Lecture Q&A"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(action: confirmClear) {
                Label(tr("清空对话", "Clear Chat"), systemImage: "trash")
            }
            .buttonStyle(IconButtonStyle())
            .disabled(!chat.hasMessages)
            .help(tr("清空这条录音的问答", "Clear this recording’s chat"))
            Button(action: onClose) {
                Label(tr("隐藏", "Hide"), systemImage: "sidebar.right")
            }
            .buttonStyle(IconButtonStyle())
            .help(tr("隐藏录音问答", "Hide lecture Q&A"))
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: Theme.barHeight)
        .background(WindowDragArea())
    }

    private func confirmClear() {
        guard let window = bridge.webView.window else { return }
        let alert = NSAlert()
        alert.messageText = tr("清空这条录音的问答？", "Clear this recording’s chat?")
        alert.informativeText = tr("问答记录将被删除，且无法恢复。录音、转写和整理结果不受影响。",
                                   "The questions and answers will be deleted. The recording, transcript and notes are kept.")
        alert.addButton(withTitle: tr("清空", "Clear")).hasDestructiveAction = true
        alert.addButton(withTitle: tr("取消", "Cancel"))
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                if response == .alertFirstButtonReturn { chat.clear() }
            }
        }
    }
}

private struct LectureComposer: View {
    @Bindable var chat: LectureChatController
    @FocusState private var focused: Bool

    var body: some View {
        let available = chat.recordingID != nil && chat.blocked == nil
        HStack(alignment: .bottom, spacing: 8) {
            TextField(tr("就这节课提问…", "Ask about this lecture…"), text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(Theme.text)
                .lineLimit(1...8)
                .focused($focused)
                .onSubmit { chat.sendDraft() }
                .disabled(!available)
                .padding(.leading, 4)
                .padding(.vertical, 7)
            sendButton(available: available)
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.surface)
                .shadow(color: .black.opacity(focused ? 0.07 : 0.045), radius: focused ? 16 : 12, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(focused ? Theme.text3.opacity(0.55) : Theme.border, lineWidth: 1)
        )
        .opacity(available || chat.isStreaming ? 1 : 0.6)
        .animation(.easeOut(duration: 0.15), value: focused)
        .contentShape(Rectangle())
        .onTapGesture { if available { focused = true } }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 14)
        .onChange(of: chat.focusRequest) { focused = true }
    }

    private func sendButton(available: Bool) -> some View {
        let streaming = chat.isStreaming
        let active = streaming || (available && !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        return Button {
            if streaming { chat.stop() } else { chat.sendDraft() }
        } label: {
            Image(systemName: streaming ? "stop.fill" : "arrow.up")
                .font(.system(size: streaming ? 10 : 13, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.accent.opacity(active ? 1 : 0.35))
                )
        }
        .buttonStyle(PressStyle())
        .disabled(!active)
        .help(streaming ? tr("停止", "Stop") : tr("发送 ↩︎ · 换行 ⌥↩︎", "Send ↩︎ · New line ⌥↩︎"))
        .animation(Motion.content, value: active)
        .animation(Motion.content, value: streaming)
    }
}
