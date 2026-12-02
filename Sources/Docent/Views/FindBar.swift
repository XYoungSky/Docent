import AppKit
import SwiftUI

/// 文档内搜索条（⌘F），浮在阅读区右上角。样式和批注工具条一致。
///
/// 回车找下一个，Shift + 回车找上一个，Esc 关掉。结果全部用浅黄色标出，当前这个用强调色。
struct FindBar: View {
    @Bindable var finder: DocumentFinder
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.text3)
                .padding(.leading, 10)
                .padding(.trailing, 4)
            TextField(tr("在课件中查找", "Find in deck"), text: $finder.query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Theme.text)
                .focused($focused)
                .frame(width: 168)
                .onSubmit {
                    if NSEvent.modifierFlags.contains(.shift) { finder.previous() } else { finder.next() }
                    focused = true
                }
                .onExitCommand { finder.close() }
            status
                .frame(minWidth: 56, alignment: .trailing)
                .padding(.trailing, 4)
            separator
            Button {
                finder.matchCase.toggle()
            } label: {
                Label(tr("区分大小写", "Match Case"), systemImage: "textformat")
            }
            .buttonStyle(IconButtonStyle(isOn: finder.matchCase, size: 30, circular: true))
            .help(tr("区分大小写", "Match case"))
            Button { finder.previous() } label: { Label(tr("上一个", "Previous"), systemImage: "chevron.up") }
                .buttonStyle(IconButtonStyle(size: 30, circular: true))
                .disabled(finder.matches.isEmpty)
                .help(tr("上一个", "Previous match") + " ⇧⌘G")
            Button { finder.next() } label: { Label(tr("下一个", "Next"), systemImage: "chevron.down") }
                .buttonStyle(IconButtonStyle(size: 30, circular: true))
                .disabled(finder.matches.isEmpty)
                .help(tr("下一个", "Next match") + " ⌘G")
            Button { finder.close() } label: { Label(tr("关闭", "Close"), systemImage: "xmark") }
                .buttonStyle(IconButtonStyle(size: 30, circular: true))
                .help(tr("关闭搜索", "Close search") + " ⎋")
        }
        .labelStyle(.iconOnly)
        .padding(.trailing, 4)
        .frame(height: 38)
        .background(Capsule().fill(Theme.surface))
        .overlay(Capsule().strokeBorder(Theme.border))
        .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
        .onAppear(perform: focusField)
        .onChange(of: finder.focusRequest) { _, _ in focusField() }
    }

    /// 结果数、「没有结果」，或者正在搜。当前结果在扫描页上时注明只能定位到页。
    @ViewBuilder
    private var status: some View {
        if finder.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            EmptyView()
        } else if finder.matches.isEmpty {
            if finder.isSearching {
                ProgressView().controlSize(.mini)
            } else {
                Text(tr("没有结果", "No results"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.danger)
            }
        } else {
            HStack(spacing: 5) {
                if finder.currentIsScanned {
                    Text(tr("扫描页", "Scanned"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.text2)
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(Capsule().fill(Theme.hover))
                        .help(tr("这一页是扫描件，用识别出的文字搜到的，只能定位到页",
                                 "This page is scanned. The match comes from recognized text, so only the page is shown"))
                }
                Text("\((finder.current ?? 0) + 1) / \(finder.matches.count)")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Theme.text3)
                    .contentTransition(.numericText())
            }
        }
    }

    private var separator: some View {
        Rectangle().fill(Theme.border).frame(width: 1, height: 18).padding(.horizontal, 4)
    }

    /// 把焦点放进输入框并全选（再按 ⌘F 时可以直接输入新的词）。
    private func focusField() {
        DispatchQueue.main.async {
            focused = true
            DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
        }
    }
}
