import AppKit
import PDFKit
import UniformTypeIdentifiers

/// 批注的保存：写回原文件（第一次先确认、先备份）、另存为、恢复原文件。
///
/// 课程文件夹只读，这里是唯一的例外：只在用户点「保存到原文件」时写回原 PDF。
extension AppModel {
    private static let skipOverwriteConfirmKey = "markup.skipOverwriteConfirm"

    /// 保存到原文件（⌘S）。PPT / Word 课件没有原 PDF，改走另存为。
    /// - Parameter confirmed: 已经确认过（在另存为面板里选了原文件并同意替换），不再弹确认。
    func saveMarkup(confirmed: Bool = false) {
        guard let reader else { return }
        let markup = reader.markup
        markup.endEditing()
        guard markup.canOverwrite else { return saveMarkupAs() }
        guard markup.hasUnsavedChanges, !markup.isSaving else { return }
        guard confirmed || confirmOverwrite(reader) else { return }
        let draft = markup.draft
        let source = reader.sourceURL
        markup.isSaving = true
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try MarkupPDF.overwrite(source, draft: draft, backups: .shared)
                }.value
                markup.didWrite(draft)
                // 原文件变了：内容指纹下次打开时重算
                self?.registry.register(source)
            } catch {
                Self.showError(tr("没能写进原文件", "Couldn't save to the original file"), error)
            }
            markup.isSaving = false
        }
    }

    /// 第一次写回原文件前说明清楚：会改原文件，原文件会先备份。可以选「不再询问」。
    private func confirmOverwrite(_ reader: ReaderModel) -> Bool {
        guard !UserDefaults.standard.bool(forKey: Self.skipOverwriteConfirmKey) else { return true }
        let alert = NSAlert()
        alert.messageText = tr("把批注写进原文件？", "Save markup into the original file?")
        alert.informativeText = tr(
            "会修改「\(reader.sourceURL.lastPathComponent)」。第一次写入前，\(AppInfo.name) 会把原文件备份到自己的数据文件夹，以后可以用「恢复原文件」找回。",
            "This changes “\(reader.sourceURL.lastPathComponent)”. Before the first save, \(AppInfo.name) backs up the original in its data folder; you can bring it back with Restore Original File.")
        alert.addButton(withTitle: tr("保存", "Save"))
        alert.addButton(withTitle: tr("取消", "Cancel"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = tr("不再询问", "Don't ask again")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: Self.skipOverwriteConfirmKey) }
        return true
    }

    /// 另存为带批注的 PDF。有课堂录音批注时可以选择一起带上。原课件和它的改动记录都不变。
    func saveMarkupAs() {
        guard let reader else { return }
        let markup = reader.markup
        markup.endEditing()
        guard !markup.isSaving else { return }
        let lectureItems = LectureController.isSupported && settings.showLectureAnnotations
            ? LectureAnnotations.items(for: reader.sourceURL, store: .shared) : []
        let panel = NSSavePanel()
        panel.nameFieldStringValue = reader.title + tr("（批注）", " (annotated)") + ".pdf"
        panel.allowedContentTypes = [.pdf]
        var includeLectures: NSButton?
        if !lectureItems.isEmpty {
            let checkbox = NSButton(checkboxWithTitle: tr("包含课堂录音批注（\(lectureItems.count) 条）", "Include lecture notes (\(lectureItems.count))"),
                                    target: nil, action: nil)
            checkbox.state = .on
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 36))
            checkbox.frame.origin = NSPoint(x: 16, y: 8)
            checkbox.sizeToFit()
            container.addSubview(checkbox)
            panel.accessoryView = container
            includeLectures = checkbox
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // 选的就是原文件：按「保存到原文件」处理（会先备份），录音批注不写进去
        if url.standardizedFileURL == reader.sourceURL.standardizedFileURL, markup.canOverwrite {
            saveMarkup(confirmed: true)
            return
        }
        let items = includeLectures?.state == .on ? lectureItems : []
        export(reader, lectureItems: items, to: url)
    }

    /// 导出一份带录音批注的 PDF（菜单「录音」里）：和屏幕上看到的一样，也带上自己的批注。原文件不变。
    func exportAnnotatedPDF() {
        guard let reader else { return }
        reader.markup.endEditing()
        let items = LectureAnnotations.items(for: reader.sourceURL, store: .shared)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = reader.title + tr("（带录音批注）", " (with lecture notes)") + ".pdf"
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.standardizedFileURL != reader.sourceURL.standardizedFileURL else {
            Self.showError(tr("不能覆盖课件本身", "Can't replace the deck itself"),
                           CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedRecoverySuggestionErrorKey:
                                tr("请换一个文件名或位置。", "Choose another name or folder.")]))
            return
        }
        export(reader, lectureItems: items, to: url)
    }

    private func export(_ reader: ReaderModel, lectureItems: [LectureAnnotations.Item], to url: URL) {
        let markup = reader.markup
        let draft = markup.draft
        let pdfURL = reader.pdfURL
        markup.isSaving = true
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try MarkupPDF.export(pdfURL: pdfURL, draft: draft, lectureItems: lectureItems, to: url)
                }.value
            } catch {
                Self.showError(tr("没能保存", "Couldn't save"), error)
            }
            markup.isSaving = false
        }
    }

    /// 用第一次写回之前的备份替换原文件，然后重新打开课件。还没写进原文件的改动保留。
    func restoreOriginal() {
        guard let reader, OriginalBackups.shared.backup(for: reader.sourceURL) != nil else { return }
        let alert = NSAlert()
        alert.messageText = tr("恢复原文件？", "Restore the original file?")
        alert.informativeText = tr(
            "会用第一次保存批注之前的备份替换「\(reader.sourceURL.lastPathComponent)」，之后写进去的批注都会去掉。还没写进原文件的改动会保留。",
            "“\(reader.sourceURL.lastPathComponent)” will be replaced by the backup made before markup was first saved into it; markup saved since then is removed. Changes not yet saved into the file are kept.")
        alert.addButton(withTitle: tr("恢复", "Restore"))
        alert.addButton(withTitle: tr("取消", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        reader.markup.endEditing()
        MarkupStore.shared.flush()
        do {
            try OriginalBackups.shared.restore(reader.sourceURL)
            registry.register(reader.sourceURL)
            reloadCurrent()
        } catch {
            Self.showError(tr("没能恢复原文件", "Couldn't restore the original file"), error)
        }
    }

    private static func showError(_ title: String, _ error: Error) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = [error.localizedDescription, (error as NSError).localizedRecoverySuggestion]
            .compactMap { $0 }.joined(separator: "\n")
        alert.runModal()
    }
}
