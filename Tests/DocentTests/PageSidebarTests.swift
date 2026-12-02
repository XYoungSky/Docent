import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import Docent

/// 侧边栏的「目录」和「页面」：读 PDF 自带的目录、折叠、当前章节；缩略图的大小和方向。
@Suite("侧边栏：目录和缩略图")
@MainActor
struct PageSidebarTests {
    private final class Fixture {
        let root: URL
        let url: URL

        /// 6 页（400×300），第 6 页转了 90°。`fileOutline` 时用 CoreGraphics 把一份简单的目录写进文件
        /// （PDFKit 不会把新建的目录写出去，但会保留文件原有的目录）。
        init(fileOutline: Bool = false) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("PageSidebar-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            url = root.appendingPathComponent("Deck.pdf")
            var box = CGRect(x: 0, y: 0, width: 400, height: 300)
            let context = CGContext(url as CFURL, mediaBox: &box, nil)!
            for _ in 0..<6 {
                context.beginPDFPage(nil)
                context.setFillColor(CGColor(gray: 0.2, alpha: 1))
                context.fill(CGRect(x: 20, y: 20, width: 100, height: 40))
                context.endPDFPage()
            }
            if fileOutline {
                let title = kCGPDFOutlineTitle as String, children = kCGPDFOutlineChildren as String
                let destination = kCGPDFOutlineDestination as String
                let outline: [String: Any] = [children: [
                    [title: "Chapter 1", destination: 1, children: [[title: "Section 1.1", destination: 3]]],
                    [title: "Chapter 2", destination: 5],
                ]]
                CGPDFContextSetOutline(context, outline as CFDictionary)
            }
            context.closePDF()

            let document = try #require(PDFDocument(url: url))
            document.page(at: 5)?.rotation = 90
            #expect(document.write(to: url))
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        /// 打开文件，挂上一份目录（在内存里，能写出 GoTo 动作和折叠状态）：
        /// 0 Intro → 1（展开）
        ///   0.0 Motivation → 2
        ///   0.1 Goals → 3
        /// 1 Methods → 4（折叠）
        ///   1.0 Setup → 5（写成 GoTo 动作）
        /// 2 Appendix → 2（指回前面）
        /// 3 "No\ntarget"（没有跳转目标）
        func outlinedDocument() throws -> PDFDocument {
            let document = try #require(PDFDocument(url: url))
            let top = PDFOutline()
            document.outlineRoot = top
            func add(_ parent: PDFOutline, _ label: String, page: Int?, action: Bool = false) -> PDFOutline {
                let item = PDFOutline()
                item.label = label
                if let page, let target = document.page(at: page - 1) {
                    let destination = PDFDestination(page: target, at: CGPoint(x: 0, y: 300))
                    if action { item.action = PDFActionGoTo(destination: destination) } else { item.destination = destination }
                }
                parent.insertChild(item, at: parent.numberOfChildren)
                return item
            }
            let intro = add(top, "Intro", page: 1)
            _ = add(intro, "Motivation", page: 2)
            _ = add(intro, "Goals", page: 3)
            let methods = add(top, "Methods", page: 4)
            _ = add(methods, "Setup", page: 5, action: true)
            _ = add(top, "Appendix", page: 2)
            _ = add(top, "No\ntarget", page: nil)
            intro.isOpen = true
            methods.isOpen = false
            return document
        }
    }

    @Test("读目录：按文档顺序摊平，层级、页码（含 GoTo 动作）、默认展开都对")
    func readOutline() throws {
        let fixture = try Fixture()
        let document = try fixture.outlinedDocument()
        let outline = DeckOutline(document: document)
        #expect(outline.items.map(\.id) == ["0", "0.0", "0.1", "1", "1.0", "2", "3"])
        #expect(outline.items.map(\.title) == ["Intro", "Motivation", "Goals", "Methods", "Setup", "Appendix", "No target"])
        #expect(outline.items.map(\.depth) == [0, 1, 1, 0, 1, 0, 0])
        #expect(outline.items.map(\.page) == [1, 2, 3, 4, 5, 2, nil])
        #expect(outline.items.map(\.hasChildren) == [true, false, false, true, false, false, false])
        #expect(outline.items.map(\.parent) == [nil, "0", "0", nil, "1", nil, nil])
        #expect(outline.initiallyExpanded == ["0"])

        let setup = try #require(DeckOutline.node("1.0", in: document))
        #expect(setup.label == "Setup" && DeckOutline.destination(of: setup) != nil)
        #expect(DeckOutline.node("9", in: document) == nil && DeckOutline.node("0.7", in: document) == nil)

        let plain = try #require(PDFDocument(url: fixture.url))
        #expect(DeckOutline(document: plain).isEmpty)
    }

    @Test("读文件里原有的目录")
    func readFileOutline() throws {
        let fixture = try Fixture(fileOutline: true)
        let document = try #require(PDFDocument(url: fixture.url))
        let outline = DeckOutline(document: document)
        #expect(outline.items.map(\.title) == ["Chapter 1", "Section 1.1", "Chapter 2"])
        #expect(outline.items.map(\.page) == [1, 3, 5])
        #expect(outline.items.map(\.depth) == [0, 1, 0])
    }

    @Test("把批注写回原文件时，文件原有的目录保留下来")
    func overwriteKeepsOutline() throws {
        let fixture = try Fixture(fileOutline: true)
        let highlight = try #require(Markup.textMarkup(.highlight, page: 2, lines: [CGRect(x: 20, y: 20, width: 100, height: 20)],
                                                       color: MarkupColor.yellow.light))
        var draft = MarkupDraft(deckPath: fixture.url.path)
        draft.record(id: highlight.id, highlight, original: nil)
        let backups = OriginalBackups(directory: fixture.root.appendingPathComponent("Originals"))
        try MarkupPDF.overwrite(fixture.url, draft: draft, backups: backups)

        let written = try #require(PDFDocument(url: fixture.url))
        #expect(MarkupPDF.entries(in: written).count == 1)
        #expect(DeckOutline(document: written).items.map(\.title) == ["Chapter 1", "Section 1.1", "Chapter 2"])
    }

    @Test("折叠：上面有一级折着就看不到")
    func visibility() {
        let outline = Self.sample
        #expect(outline.visible(expanded: []).map(\.id) == ["0", "1", "2", "3"])
        #expect(outline.visible(expanded: ["0"]).map(\.id) == ["0", "0.0", "0.1", "1", "2", "3"])
        // 只展开了里面一层、外面折着：照样看不到
        #expect(outline.visible(expanded: ["1.0"]).map(\.id) == ["0", "1", "2", "3"])
    }

    @Test("当前章节：页码最大的；同页取更深的；指回前面的条目不抢；折着时换成上级")
    func currentSection() {
        let outline = Self.sample
        let open: Set<String> = ["0", "1"]
        #expect(outline.current(page: 1, expanded: open) == "0")
        #expect(outline.current(page: 2, expanded: open) == "0.0")
        #expect(outline.current(page: 3, expanded: open) == "0.1")
        #expect(outline.current(page: 4, expanded: open) == "1.0")
        #expect(outline.current(page: 6, expanded: open) == "1.1")
        #expect(outline.current(page: 6, expanded: ["0"]) == "1")
        #expect(outline.current(page: 2, expanded: []) == "0")
        #expect(DeckOutline(items: [.init(id: "0", title: "Late", depth: 0, page: 3, hasChildren: false)])
            .current(page: 2, expanded: []) == nil)
    }

    /// 0 Intro → 1；0.0 → 2；0.1 → 3；1 Methods → 4；1.0 → 4（和章同一页）；1.1 → 5；2 Appendix → 2；3 没有页码
    private static let sample = DeckOutline(items: [
        .init(id: "0", title: "Intro", depth: 0, page: 1, hasChildren: true),
        .init(id: "0.0", title: "Motivation", depth: 1, page: 2, hasChildren: false),
        .init(id: "0.1", title: "Goals", depth: 1, page: 3, hasChildren: false),
        .init(id: "1", title: "Methods", depth: 0, page: 4, hasChildren: true),
        .init(id: "1.0", title: "Setup", depth: 1, page: 4, hasChildren: false),
        .init(id: "1.1", title: "Results", depth: 1, page: 5, hasChildren: false),
        .init(id: "2", title: "Appendix", depth: 0, page: 2, hasChildren: false),
        .init(id: "3", title: "Notes", depth: 0, page: nil, hasChildren: false),
    ])

    @Test("缩略图：长边 360 像素，按页面旋转摆正；第二次从缓存取")
    func thumbnails() async throws {
        let fixture = try Fixture()
        let renderer = ThumbnailRenderer(url: fixture.url)
        let first = try #require(await renderer.image(page: 1))
        #expect(first.width == 360 && first.height == 270)
        let rotated = try #require(await renderer.image(page: 6))
        #expect(rotated.width == 270 && rotated.height == 360)
        let again = try #require(await renderer.image(page: 1))
        #expect(again === first)
        #expect(await renderer.image(page: 7) == nil)

        let document = try #require(PDFDocument(url: fixture.url))
        let turned = try #require(document.page(at: 5))
        #expect(ThumbnailRenderer.displaySize(of: turned) == CGSize(width: 300, height: 400))
    }
}
