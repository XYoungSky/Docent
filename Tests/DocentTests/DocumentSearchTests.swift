import AppKit
import CoreText
import Foundation
import PDFKit
import Testing
@testable import Docent

@Suite("文档内搜索：匹配规则")
struct DocumentSearchTests {
    private func found(_ query: String, in text: String, matchCase: Bool = false) -> [String] {
        DocumentSearch.ranges(of: query, in: text, matchCase: matchCase).map { (text as NSString).substring(with: $0) }
    }

    @Test("规范化：连续空白算一个空格，去掉首尾空白；位置对应原文")
    func normalizeWhitespace() {
        let normalized = DocumentSearch.normalize("  a \n\n b\tc  ")
        #expect(normalized.text == "a b c")
        #expect(normalized.offsets == [2, 3, 7, 8, 9])
    }

    @Test("规范化：中文字之间的换行和空格去掉，中英文之间留一个空格")
    func normalizeCJK() {
        #expect(DocumentSearch.normalize("课件\n内容").text == "课件内容")
        #expect(DocumentSearch.normalize("课件 　内容").text == "课件内容")
        #expect(DocumentSearch.normalize("考试，\n时间").text == "考试，时间")
        #expect(DocumentSearch.normalize("PDF\n课件").text == "PDF 课件")
    }

    @Test("跨行的词组能搜到，范围换回原文（含换行）")
    func acrossLines() {
        let text = "The quick brown\nfox jumps"
        let ranges = DocumentSearch.ranges(of: "brown fox", in: text, matchCase: false)
        #expect(ranges == [NSRange(location: 10, length: 9)])
        #expect(found("brown   fox ", in: text) == ["brown\nfox"])
        #expect(found("期中\n考试", in: "下周期中\n考试") == ["期中\n考试"])
        #expect(found("期中考试", in: "下周期中\r\n考试安排") == ["期中\r\n考试"])
    }

    @Test("默认不分大小写、不分重音和全角半角；可以区分大小写")
    func caseAndWidth() {
        #expect(found("hello", in: "Hello hello HELLO").count == 3)
        #expect(found("hello", in: "Hello hello HELLO", matchCase: true) == ["hello"])
        #expect(found("cafe", in: "Café au lait") == ["Café"])
        #expect(found("abc", in: "ＡＢＣ 123") == ["ＡＢＣ"])
    }

    @Test("结果按顺序、不重叠；空的搜索词没有结果")
    func orderAndEmpty() {
        #expect(DocumentSearch.ranges(of: "aa", in: "aaaaa", matchCase: false)
            == [NSRange(location: 0, length: 2), NSRange(location: 2, length: 2)])
        #expect(DocumentSearch.ranges(of: " \n ", in: "a b", matchCase: false).isEmpty)
        #expect(DocumentSearch.ranges(of: "x", in: "", matchCase: false).isEmpty)
    }

    @Test("位置按 UTF-16 算（和 PDFPage.selection(for:) 一致）")
    func utf16Offsets() {
        let text = "😀 x\ny"
        #expect(DocumentSearch.ranges(of: "x y", in: text, matchCase: false) == [NSRange(location: 3, length: 3)])
    }
}

@Suite("文档内搜索：在课件里搜")
@MainActor
struct DocumentFinderTests {
    private final class Fixture {
        let root: URL
        let url: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("DocumentSearch-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            url = root.appendingPathComponent("Deck.pdf")
            var box = CGRect(x: 0, y: 0, width: 400, height: 300)
            let context = CGContext(url as CFURL, mediaBox: &box, nil)!
            let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
            // 第三页没有文字层，当作扫描页
            for lines in [["The quick brown fox jumps", "over the lazy dog"], ["Second page, another fox"], []] {
                context.beginPDFPage(nil)
                for (index, line) in lines.enumerated() {
                    context.textPosition = CGPoint(x: 30, y: 240 - CGFloat(index) * 30)
                    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.font: font])), context)
                }
                context.endPDFPage()
            }
            context.closePDF()
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    @Test("后台搜索：跨行能搜到并换回选区；扫描页用识别出的文字搜，只定位到页")
    func index() async throws {
        let fixture = try Fixture()
        let index = SearchIndex(url: fixture.url)
        let matches = await index.search("jumps over", matchCase: false, scanned: [:])
        let match = try #require(matches.first)
        #expect(matches.count == 1 && match.page == 1)
        let document = try #require(PDFDocument(url: fixture.url))
        let range = try #require(match.range)
        let selection = try #require(document.page(at: 0)?.selection(for: range))
        let selected = try #require(selection.string)
        #expect(selected.contains("jumps") && selected.contains("over"))

        let scanned = await index.search("fox", matchCase: false, scanned: [3: "A scanned fox and a fox"])
        #expect(scanned.map(\.page) == [1, 2, 3, 3])
        #expect(scanned.filter { $0.range == nil }.map(\.page) == [3, 3])
        #expect(scanned[0].range != nil && scanned[1].range != nil)
        #expect(await index.search("   ", matchCase: false, scanned: [:]).isEmpty)
    }

    private func settle(_ finder: DocumentFinder) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        try await Task.sleep(for: .milliseconds(10))
        while finder.isSearching, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!finder.isSearching)
    }

    @Test("从当前页往后第一个开始；前后跳转首尾相接；全部结果都标出来；关掉就清掉")
    func navigation() async throws {
        let fixture = try Fixture()
        let document = try #require(PDFDocument(url: fixture.url))
        let view = PDFView()
        view.document = document
        let finder = DocumentFinder(pdfURL: fixture.url)
        finder.view = view
        finder.currentPage = { 2 }

        finder.show()
        #expect(finder.isVisible)
        finder.query = "fox"
        try await settle(finder)
        #expect(finder.matches.map(\.page) == [1, 2])
        #expect(finder.current == 1)
        #expect(view.highlightedSelections?.count == 2)
        finder.next()
        #expect(finder.current == 0)
        finder.previous()
        #expect(finder.current == 1)

        finder.query = "THE"
        try await settle(finder)
        #expect(finder.matches.count == 3)  // The、the，还有 another 里的 the
        finder.matchCase = true
        try await settle(finder)
        #expect(finder.matches.isEmpty && finder.current == nil)
        #expect(view.highlightedSelections?.isEmpty != false)

        finder.matchCase = false
        finder.query = "zebra"
        try await settle(finder)
        #expect(finder.matches.isEmpty && finder.current == nil)

        finder.query = "lazy"
        try await settle(finder)
        #expect(finder.matches.count == 1)
        finder.close()
        #expect(!finder.isVisible && finder.matches.isEmpty)
        #expect(view.highlightedSelections?.isEmpty != false)

        // 关着时 ⌘G：重新打开，用上次的词再搜
        finder.next()
        #expect(finder.isVisible)
        try await settle(finder)
        #expect(finder.matches.count == 1 && finder.current == 0)
    }

    @Test("用选中的文字预填：太长或跨行的不用")
    func prefill() throws {
        let fixture = try Fixture()
        let finder = DocumentFinder(pdfURL: fixture.url)
        finder.show(prefill: "  brown fox ")
        #expect(finder.query == "brown fox")
        finder.show(prefill: "two\nlines")
        #expect(finder.query == "brown fox")
        finder.show(prefill: String(repeating: "x", count: 81))
        #expect(finder.query == "brown fox")
        let request = finder.focusRequest
        finder.show()
        #expect(finder.focusRequest == request + 1)
        finder.close()
    }
}
