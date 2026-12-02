import AppKit
import CoreText
import Foundation
import PDFKit
import Testing
@testable import Docent

/// 批注控制器：打开时套上改动记录、选中文字加标注、便签和文字框、拖动、点中、撤销重做、写回之后。
@Suite("PDF 批注：控制器")
@MainActor
struct MarkupControllerTests {
    private final class Fixture {
        let root: URL
        let deck: URL
        let store: MarkupStore
        let backups: OriginalBackups

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("MarkupController-\(UUID().uuidString)", isDirectory: true)
                .resolvingSymlinksInPath()
            deck = root.appendingPathComponent("Lecture.pdf")
            store = MarkupStore(directory: root.appendingPathComponent("Markup"))
            backups = OriginalBackups(directory: root.appendingPathComponent("Originals"))
            try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
            var box = CGRect(x: 0, y: 0, width: 400, height: 300)
            let context = CGContext(deck as CFURL, mediaBox: &box, nil)!
            let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
            for lines in [["The quick brown fox jumps", "over the lazy dog again"], ["Second page"]] {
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

        @MainActor func open() throws -> (MarkupController, PDFDocument) {
            let document = try #require(PDFDocument(url: deck))
            let controller = MarkupController(document: document, deck: deck, pdfURL: deck, canOverwrite: true,
                                              store: store, backups: backups)
            return (controller, document)
        }
    }

    /// 撤销管理器按事件分组在测试里不起作用，手动分组。
    private func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    @Test("选中跨两行的文字加高亮：一条批注、每行一组；记进改动；撤销、重做")
    func highlightSelection() throws {
        let fixture = try Fixture()
        let (markup, document) = try fixture.open()
        let undo = UndoManager()
        undo.groupsByEvent = false
        markup.undoManagerOverride = undo
        let view = PDFView()
        view.document = document
        markup.view = view
        let page = try #require(document.page(at: 0))
        let text = (page.string ?? "") as NSString
        let start = text.range(of: "quick").location, end = NSMaxRange(text.range(of: "lazy"))
        view.setCurrentSelection(page.selection(for: NSRange(location: start, length: end - start)), animate: false)

        step(undo) { markup.markSelection(.highlight) }
        let item = try #require(markup.items(onPage: 1).first)
        #expect(item.kind == .highlight && item.lines?.count == 2)
        #expect(item.color == MarkupColor.yellow.light)
        #expect(markup.hasUnsavedChanges && markup.pagesWithMarkup == [1])
        #expect(view.currentSelection == nil)
        #expect(markup.text(of: item.id) == "quick brown fox jumps over the lazy")

        undo.undo()
        #expect(markup.items(onPage: 1).isEmpty && !markup.hasUnsavedChanges)
        #expect(MarkupPDF.entries(in: document).isEmpty)
        undo.redo()
        #expect(markup.item(item.id) == item && markup.hasUnsavedChanges)

        // 重新打开：从改动记录恢复
        fixture.store.flush()
        let (reopened, _) = try fixture.open()
        #expect(reopened.item(item.id)?.lines?.count == 2)
    }

    @Test("便签：输入了文字才加上；清空文字就删掉；改颜色和文字一起记一步")
    func notes() throws {
        let fixture = try Fixture()
        let (markup, _) = try fixture.open()
        markup.beginNote(page: 2, at: CGPoint(x: 395, y: 5))
        let pending = try #require(markup.editing)
        #expect(pending.id == nil && pending.target == .note)
        // 放在页面边上时整个图标挪进页面里
        #expect(pending.rect == CGRect(x: 376, y: 0, width: 24, height: 24))
        markup.endEditing()
        #expect(markup.items(onPage: 2).isEmpty && !markup.hasUnsavedChanges)

        markup.beginNote(page: 2, at: CGPoint(x: 100, y: 100))
        markup.editing?.text = "  期中考  \n"
        markup.editing?.color = MarkupColor.blue.light
        markup.endEditing()
        let note = try #require(markup.items(onPage: 2).first)
        #expect(note.text == "  期中考  " && note.color == MarkupColor.blue.light)

        markup.activate(note.id)
        #expect(markup.editing?.id == note.id && markup.editing?.text == "  期中考  ")
        markup.editing?.text = " \n "
        markup.endEditing()
        #expect(markup.item(note.id) == nil && !markup.hasUnsavedChanges)
    }

    @Test("标注上的注释：加上、改、删掉注释（标注留着）")
    func comments() throws {
        let fixture = try Fixture()
        let (markup, document) = try fixture.open()
        let line = CGRect(x: 30, y: 235, width: 100, height: 18)
        let highlight = try #require(Markup.textMarkup(.highlight, page: 1, lines: [line], color: MarkupColor.yellow.light))
        document.page(at: 0)!.addAnnotation(MarkupPDF.annotation(for: highlight))
        #expect(document.write(to: fixture.deck))
        let (reopened, _) = try fixture.open()
        #expect(!reopened.hasUnsavedChanges)

        reopened.beginEditing(highlight.id)
        #expect(reopened.editing?.target == .comment)
        reopened.editing?.text = "考点"
        reopened.endEditing()
        #expect(reopened.item(highlight.id)?.text == "考点" && reopened.hasUnsavedChanges)

        reopened.beginEditing(highlight.id)
        reopened.deleteEditing()
        let item = try #require(reopened.item(highlight.id))
        #expect(item.text == nil)
        // 去掉注释就回到原文件的样子
        #expect(!reopened.hasUnsavedChanges)
    }

    @Test("文字框：左上角是点的位置，按文字算大小；改字号左上角不动；双击编辑；清空就删掉")
    func textBoxes() throws {
        let fixture = try Fixture()
        let (markup, _) = try fixture.open()
        markup.beginText(page: 1, at: CGPoint(x: 40, y: 120))
        markup.editing?.text = "第一行\nSecond line"
        markup.endEditing()
        let box = try #require(markup.items(onPage: 1).first)
        #expect(box.kind == .text && box.fontSize == MarkupPDF.defaultFontSize)
        #expect(box.bounds.minX == 40 && box.bounds.maxY == 120)
        #expect(box.bounds.height > MarkupPDF.defaultFontSize * 2)

        markup.changeFontSize(box.id, by: 4)
        let larger = try #require(markup.item(box.id))
        #expect(larger.fontSize == MarkupPDF.defaultFontSize + 4)
        #expect(larger.bounds.minX == 40 && larger.bounds.maxY == 120 && larger.bounds.height > box.bounds.height)

        markup.beginEditing(box.id)
        #expect(markup.editing?.target == .text && markup.editing?.fontSize == MarkupPDF.defaultFontSize + 4)
        markup.editing?.text = ""
        markup.endEditing()
        #expect(markup.item(box.id) == nil)
    }

    @Test("拖动：不拖出页面；松开才记改动；撤销回到原处")
    func move() throws {
        let fixture = try Fixture()
        let (markup, document) = try fixture.open()
        let undo = UndoManager()
        undo.groupsByEvent = false
        markup.undoManagerOverride = undo
        step(undo) { markup.addInk(page: 1, points: [CGPoint(x: 100, y: 100), CGPoint(x: 150, y: 120)]) }
        let ink = try #require(markup.items(onPage: 1).first)

        markup.beginMove(ink.id)
        markup.previewMove(ink.id, by: CGVector(dx: 1000, dy: -1000))
        // 拖动中只改了注释的位置
        #expect(markup.item(ink.id) == ink)
        let annotation = try #require(MarkupPDF.entries(in: document).first?.annotation)
        #expect(annotation.bounds.maxX == 400 && annotation.bounds.minY == 0)
        step(undo) { markup.endMove(ink.id, by: CGVector(dx: 1000, dy: -1000)) }
        let moved = try #require(markup.item(ink.id))
        #expect(moved.bounds.maxX == 400 && moved.bounds.minY == 0)
        #expect(moved.strokes?.first?.first?.x == ink.strokes!.first!.first!.x + (400 - ink.bounds.maxX))

        undo.undo()
        #expect(markup.item(ink.id) == ink)
    }

    @Test("点中：画笔的细线有容差；文字标注只认每行；上面的盖住下面的")
    func hitTesting() throws {
        let fixture = try Fixture()
        let lines = [CGRect(x: 30, y: 235, width: 200, height: 18), CGRect(x: 30, y: 200, width: 100, height: 18)]
        let highlight = try #require(Markup.textMarkup(.highlight, page: 1, lines: lines, color: MarkupColor.green.light))
        let document = try #require(PDFDocument(url: fixture.deck))
        document.page(at: 0)!.addAnnotation(MarkupPDF.annotation(for: highlight))
        #expect(document.write(to: fixture.deck))
        let (markup, _) = try fixture.open()

        markup.addInk(page: 1, points: [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100)])
        let ink = try #require(markup.items(onPage: 1).first { $0.kind == .ink })
        #expect(markup.hit(page: 1, at: CGPoint(x: 150, y: 103), tolerance: 3) == ink.id)
        #expect(markup.hit(page: 1, at: CGPoint(x: 150, y: 110), tolerance: 3) == nil)
        #expect(markup.hit(page: 2, at: CGPoint(x: 150, y: 100), tolerance: 3) == nil)

        // 第二行比第一行短：第一行右半边下方的空白在框里，但不在任何一行上
        #expect(markup.hit(page: 1, at: CGPoint(x: 200, y: 244), tolerance: 1) == highlight.id)
        #expect(markup.hit(page: 1, at: CGPoint(x: 200, y: 209), tolerance: 1) == nil)

        markup.beginNote(page: 1, at: CGPoint(x: 60, y: 244))
        markup.editing?.text = "盖在上面"
        markup.endEditing()
        let note = try #require(markup.items(onPage: 1).first { $0.kind == .note })
        #expect(markup.hit(page: 1, at: CGPoint(x: 60, y: 244), tolerance: 1) == note.id)
    }

    @Test("写回原文件之后：改动清空；之后再改又算改动；重新打开没有改动记录")
    func afterWrite() throws {
        let fixture = try Fixture()
        let (markup, _) = try fixture.open()
        markup.beginNote(page: 1, at: CGPoint(x: 100, y: 100))
        markup.editing?.text = "写回去"
        markup.endEditing()
        let written = markup.draft
        try MarkupPDF.overwrite(fixture.deck, draft: written, backups: fixture.backups)
        markup.didWrite(written)
        #expect(!markup.hasUnsavedChanges && markup.hasBackup)

        let note = try #require(markup.items(onPage: 1).first)
        markup.recolor(note.id, .green)
        #expect(markup.hasUnsavedChanges)
        markup.recolor(note.id, .yellow)
        #expect(!markup.hasUnsavedChanges)

        fixture.store.flush()
        let (reopened, _) = try fixture.open()
        #expect(!reopened.hasUnsavedChanges)
        #expect(reopened.item(note.id)?.text == "写回去")
    }

    @Test("打开时套上改动记录：删掉文件里的、加上新的")
    func applyOnOpen() throws {
        let fixture = try Fixture()
        let document = try #require(PDFDocument(url: fixture.deck))
        let foreign = PDFAnnotation(bounds: CGRect(x: 30, y: 230, width: 100, height: 20), forType: .underline, withProperties: nil)
        document.page(at: 0)!.addAnnotation(foreign)
        #expect(document.write(to: fixture.deck))
        let (first, _) = try fixture.open()
        let foreignID = try #require(first.items(onPage: 1).first?.id)
        first.delete(foreignID)
        first.beginNote(page: 2, at: CGPoint(x: 50, y: 50))
        first.editing?.text = "新的"
        first.endEditing()
        first.close()

        let (second, reloaded) = try fixture.open()
        #expect(second.hasUnsavedChanges)
        #expect(second.items(onPage: 1).isEmpty)
        #expect(second.items(onPage: 2).map(\.text) == ["新的"])
        #expect(MarkupPDF.entries(in: reloaded).count == 1)
        #expect(second.pagesWithMarkup == [2])
    }
}
