import AppKit

/// 「重命名录音」对话框里的输入框和「AI 推荐」（v2.3）：点一下让模型根据转写给出几个标题，点候选填进输入框。
/// 只填进输入框，用户点「好」才生效，不会改掉用户自己起的名字。
/// 候选的位置一开始就留好：NSAlert 显示之后不方便再改大小。
@MainActor
final class TitleSuggestionView: NSView {
    let field: NSTextField
    private let suggestButton: NSButton
    private let spinner = NSProgressIndicator()
    private let status = NSTextField(labelWithString: "")
    private var candidates: [NSButton] = []
    private let provider: () async throws -> [String]
    private var task: Task<Void, Never>?

    private static let width: CGFloat = 320
    private static let rowHeight: CGFloat = 22

    init(title: String, canSuggest: Bool, provider: @escaping () async throws -> [String]) {
        self.provider = provider
        field = NSTextField(string: title)
        suggestButton = NSButton(title: tr("AI 推荐", "Suggest"), target: nil, action: nil)
        let height: CGFloat = canSuggest ? 24 + 10 + Self.rowHeight + 4 + Self.rowHeight * 3 : 24
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: height))

        field.frame = NSRect(x: 0, y: height - 24, width: Self.width, height: 24)
        addSubview(field)
        guard canSuggest else { return }

        var y = height - 24 - 10 - Self.rowHeight
        suggestButton.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        suggestButton.imagePosition = .imageLeading
        suggestButton.bezelStyle = .push
        suggestButton.controlSize = .small
        suggestButton.target = self
        suggestButton.action = #selector(suggestClicked)
        suggestButton.toolTip = tr("根据转写推荐几个标题（会把转写摘录发给模型）",
                                   "Suggest titles from the transcript (sends excerpts to the model)")
        suggestButton.sizeToFit()
        suggestButton.frame.origin = NSPoint(x: -2, y: y)
        addSubview(suggestButton)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.frame = NSRect(x: suggestButton.frame.maxX + 6, y: y + 3, width: 16, height: 16)
        addSubview(spinner)

        status.font = .systemFont(ofSize: 11.5)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.frame = NSRect(x: suggestButton.frame.maxX + 6, y: y + 2, width: Self.width - suggestButton.frame.maxX - 6, height: 16)
        status.stringValue = tr("根据转写起几个标题", "Name it from the transcript")
        addSubview(status)

        y -= 4
        for _ in 0..<3 {
            y -= Self.rowHeight
            let button = NSButton(title: "", target: self, action: #selector(candidateClicked(_:)))
            button.isBordered = false
            button.alignment = .left
            button.font = .systemFont(ofSize: 12.5)
            button.contentTintColor = .controlAccentColor
            button.lineBreakMode = .byTruncatingTail
            button.frame = NSRect(x: 0, y: y, width: Self.width, height: Self.rowHeight)
            button.isHidden = true
            addSubview(button)
            candidates.append(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func suggestClicked() { suggest() }

    @objc private func candidateClicked(_ sender: NSButton) {
        field.stringValue = sender.toolTip ?? sender.title
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func suggest() {
        guard task == nil else { return }
        suggestButton.isEnabled = false
        spinner.startAnimation(nil)
        status.isHidden = true
        status.textColor = .secondaryLabelColor
        candidates.forEach { $0.isHidden = true }
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.task = nil
                self.suggestButton.isEnabled = true
                self.spinner.stopAnimation(nil)
            }
            do {
                let titles = try await self.provider()
                guard !Task.isCancelled else { return }
                for (button, title) in zip(self.candidates, titles) {
                    button.title = "↳ " + title
                    button.toolTip = title
                    button.isHidden = false
                }
                self.suggestButton.title = tr("换一批", "Try Again")
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self.status.stringValue = error.localizedDescription
                self.status.toolTip = error.localizedDescription
                self.status.textColor = .systemRed
                self.status.isHidden = false
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
