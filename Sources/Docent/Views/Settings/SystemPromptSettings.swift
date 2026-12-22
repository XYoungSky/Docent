import AppKit
import SwiftUI

/// 系统提示词（v2.4.2）：讲解课件时发在最前面的写作说明，可以改，可以恢复成内置的。
///
/// 改动点「应用」才生效，不随打字变：自动讲解可能正好在改到一半时发出请求，而且系统提示每变一次，
/// 课件的缓存就要全价重写一次。没应用的草稿留在 `SettingsRouter`，切到别的页、关掉窗口再回来还在。
struct SystemPromptSettings: View {
    @Environment(AppSettings.self) private var settings
    @FocusState private var focused: Bool

    /// 正在生效的写作说明。
    private var applied: String { settings.customInstructions ?? PromptBuilder.defaultInstructions }

    private var draft: Binding<String> {
        Binding(get: { SettingsRouter.shared.promptDrafts[Localizer.shared.code] ?? applied },
                set: { SettingsRouter.shared.promptDrafts[Localizer.shared.code] = $0 == applied ? nil : $0 })
    }

    var body: some View {
        let text = draft.wrappedValue
        let limit = AppSettings.instructionsLimit
        let dirty = text != applied
        let custom = settings.customInstructions != nil
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: dirty ? tr("有未应用的修改", "Unapplied changes") : custom ? tr("已修改", "Customized") : tr("内置", "Built-in"),
                         footer: tr("讲解课件时使用，应用后从下一次提问起生效，届时课件会按全价重新计费一次。课件文字、学习档案和学习记录由 \(AppInfo.name) 自动接在后面。中文和英文界面各有一份。",
                                    "Used when explaining decks. Changes take effect from the next question, which re-bills the deck once at full price. \(AppInfo.name) appends the deck text, study notes and study record itself. The Chinese and English interfaces each keep their own."),
                         help: tr("只想补充几条要求时，用「讲解风格」里的「自定义要求」更合适：它跟着每次提问发送，优先级也更高。\n画图部分说明了界面能画什么（```svg、```mermaid），删掉后模型可能不再画图。",
                                  "To add just a few requests, use Custom instructions under Explanation style: they go with every question and take precedence.\nThe diagram section tells the model what the interface can draw (```svg, ```mermaid); without it, diagrams may stop appearing.")) {
                VStack(alignment: .trailing, spacing: 6) {
                    TextEditor(text: draft)
                        .font(.system(size: 12.5))
                        .lineSpacing(3)
                        .foregroundStyle(Theme.text)
                        .scrollContentBackground(.hidden)
                        .focused($focused)
                        .frame(height: 270)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.panel))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(focused ? Theme.accent.opacity(0.7) : Theme.border, lineWidth: 1)
                        )
                        .animation(Motion.hover, value: focused)
                        .accessibilityLabel(tr("系统提示词", "System prompt"))
                    Text("\(text.count) / \(limit)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(text.count > limit ? Theme.danger : Theme.text3)
                }
                .padding(14)
            }

            HStack(spacing: 8) {
                Button(tr("恢复默认", "Restore Default")) { confirmRestore() }
                    .buttonStyle(OutlineButtonStyle())
                    .disabled(!custom && !dirty)
                Spacer()
                if dirty {
                    Button(tr("放弃修改", "Discard")) { draft.wrappedValue = applied }
                        .buttonStyle(TextButtonStyle())
                        .transition(.opacity)
                }
                Button(tr("应用", "Apply")) { apply(text) }
                    .buttonStyle(OutlineButtonStyle(isOn: dirty))
                    .disabled(!dirty || empty || text.count > limit)
            }
            .animation(Motion.content, value: dirty)
        }
    }

    private func apply(_ text: String) {
        settings.setInstructions(text)
        SettingsRouter.shared.promptDrafts[Localizer.shared.code] = nil
    }

    /// 自己写的内容会丢，先确认（和删除服务商一样，在鼠标位置弹出）。
    private func confirmRestore() {
        PopMenu.shared.show([
            .header(tr("自己改的内容将被删除", "Your changes will be deleted")),
            PopMenuItem(tr("恢复内置的提示词", "Restore the built-in prompt"), icon: "arrow.counterclockwise", destructive: true) {
                settings.setInstructions(nil)
                SettingsRouter.shared.promptDrafts[Localizer.shared.code] = nil
            },
            PopMenuItem(tr("取消", "Cancel"), icon: "xmark") {},
        ], placement: .at(NSEvent.mouseLocation), in: NSApp.keyWindow, minWidth: 200)
    }
}
