import AppKit
import Observation
import PDFKit

/// 文档内搜索（⌘F）：搜索条的状态、在后台搜、高亮全部结果、逐个跳转。
///
/// 结果用 PDFView 的 `highlightedSelections` 显示，不动文字选区：选区会被当作提问时引用的内容。
@MainActor
@Observable
final class DocumentFinder {
    var isVisible = false
    var query = "" {
        didSet { if query != oldValue { schedule() } }
    }
    var matchCase = false {
        didSet { if matchCase != oldValue { schedule(delay: .zero) } }
    }
    private(set) var matches: [SearchIndex.Match] = []
    /// 当前是第几个结果（从 0 开始）。
    private(set) var current: Int?
    private(set) var isSearching = false
    /// 每次加一，搜索条据此把焦点放进输入框（再按一次 ⌘F 时也会）。
    private(set) var focusRequest = 0

    @ObservationIgnored weak var view: PDFView?
    @ObservationIgnored var pdf: PDFController?
    /// 当前的课件文字：扫描页用 OCR 识别出的文字搜。
    @ObservationIgnored var documentText: () -> DocumentText? = { nil }
    @ObservationIgnored var currentPage: () -> Int = { 1 }
    @ObservationIgnored private let index: SearchIndex
    @ObservationIgnored private var task: Task<Void, Never>?
    /// 和 `matches` 一一对应的选区（扫描页的结果没有）。
    @ObservationIgnored private var selections: [PDFSelection?] = []

    private static let otherColor = NSColor(hex: 0xF9D65C, alpha: 0.55)
    private static let currentColor = NSColor(hex: 0xD97757, alpha: 0.55)

    init(pdfURL: URL) {
        index = SearchIndex(url: pdfURL)
    }

    /// 当前结果是扫描页上的（只能定位到页）。
    var currentIsScanned: Bool {
        guard let current, matches.indices.contains(current) else { return false }
        return matches[current].range == nil
    }

    /// 打开搜索条。选中了一小段文字时用它预填。
    func show(prefill: String? = nil) {
        if let prefill {
            let text = prefill.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, text.count <= 80, !text.contains("\n") { query = text }
        }
        isVisible = true
        focusRequest += 1
        if !query.isEmpty, matches.isEmpty { schedule(delay: .zero) }
    }

    /// 关掉搜索条，去掉高亮。
    func close() {
        task?.cancel()
        isVisible = false
        isSearching = false
        matches = []
        selections = []
        current = nil
        view?.highlightedSelections = nil
        pdf?.focus()
    }

    /// 换课件时停下还没完成的搜索。
    func cancel() {
        task?.cancel()
    }

    /// 下一个 / 上一个结果（⌘G / ⇧⌘G）。搜索条关着时重新打开，用上次的搜索词。
    func next() { step(1) }
    func previous() { step(-1) }

    private func step(_ delta: Int) {
        guard !matches.isEmpty else {
            guard !query.isEmpty else { return }
            isVisible = true
            if !isSearching { schedule(delay: .zero) }
            return
        }
        let count = matches.count
        current = ((current ?? (delta > 0 ? -1 : 0)) + delta + count) % count
        reveal()
    }

    // MARK: - 搜索

    private func schedule(delay: Duration = .milliseconds(150)) {
        task?.cancel()
        let query = query, matchCase = matchCase
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            isSearching = false
            apply([], startPage: nil)
            return
        }
        isSearching = true
        let scanned = scannedPages()
        let index = index
        let startPage = currentPage()
        task = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            // 直接等 actor：取消能传进去，改了搜索词时旧的搜索中途停下
            let found = await index.search(query, matchCase: matchCase, scanned: scanned)
            guard !Task.isCancelled, let self else { return }
            self.isSearching = false
            self.apply(found, startPage: startPage)
        }
    }

    /// 文字层几乎是空的、用 OCR 识别出文字的页。
    private func scannedPages() -> [Int: String] {
        guard let text = documentText() else { return [:] }
        var result: [Int: String] = [:]
        for page in text.ocrPages where text.pages.indices.contains(page) { result[page + 1] = text.pages[page] }
        return result
    }

    /// 换上新的结果：从当前页往后第一个开始（和 Firefox 一样），没有就从头开始。
    private func apply(_ found: [SearchIndex.Match], startPage: Int?) {
        matches = found
        let document = view?.document
        selections = found.map { match in
            guard let range = match.range, let page = document?.page(at: match.page - 1) else { return nil }
            let selection = page.selection(for: range)
            selection?.color = Self.otherColor
            return selection
        }
        guard !found.isEmpty else {
            current = nil
            view?.highlightedSelections = nil
            return
        }
        let start = startPage ?? 1
        current = found.firstIndex { $0.page >= start } ?? 0
        reveal()
    }

    /// 高亮全部结果，当前的换成强调色并滚过去。
    private func reveal() {
        guard let current, matches.indices.contains(current) else { return }
        for (offset, selection) in selections.enumerated() {
            selection?.color = offset == current ? Self.currentColor : Self.otherColor
        }
        view?.highlightedSelections = selections.compactMap { $0 }
        if let selection = selections[current] {
            pdf?.reveal(selection)
        } else {
            pdf?.go(to: matches[current].page)
        }
    }
}
