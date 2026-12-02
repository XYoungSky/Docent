import AppKit
import CoreText
import CryptoKit
import Foundation
import PDFKit
import Testing
@testable import Docent

/// PDF 批注：改动记录、和 PDFKit 注释互转、写回原文件（先备份）和另存、课件改名后跟着走。
@Suite("PDF 批注")
struct MarkupTests {
    /// 临时文件夹，里面一份两页、带文字的 PDF。
    private final class Fixture {
        let root: URL
        let deck: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("MarkupTests-\(UUID().uuidString)", isDirectory: true)
                .resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            deck = root.appendingPathComponent("Course/Lecture 3.pdf")
            try FileManager.default.createDirectory(at: deck.deletingLastPathComponent(), withIntermediateDirectories: true)
            Self.makePDF(deck, pages: [["The quick brown fox jumps", "over the lazy dog again"], ["数据结构与算法 第三章"]])
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        static func makePDF(_ url: URL, pages: [[String]]) {
            var box = CGRect(x: 0, y: 0, width: 400, height: 300)
            let context = CGContext(url as CFURL, mediaBox: &box, nil)!
            let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
            for lines in pages {
                context.beginPDFPage(nil)
                for (index, line) in lines.enumerated() {
                    let text = NSAttributedString(string: line, attributes: [.font: font])
                    context.textPosition = CGPoint(x: 30, y: 240 - CGFloat(index) * 30)
                    CTLineDraw(CTLineCreateWithAttributedString(text), context)
                }
                context.endPDFPage()
            }
            context.closePDF()
        }

        func hash(_ url: URL) throws -> String {
            SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        }
    }

    private func close(_ a: CGRect, _ b: CGRect, _ tolerance: CGFloat = 0.01) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    /// 每种批注各一条。
    private func samples() -> [Markup] {
        [
            Markup.textMarkup(.highlight, page: 1, lines: [CGRect(x: 66, y: 235, width: 178, height: 18), CGRect(x: 30, y: 205, width: 102, height: 18)],
                              color: MarkupColor.yellow.light)!,
            Markup.textMarkup(.underline, page: 1, lines: [CGRect(x: 30, y: 205, width: 60, height: 18)], color: MarkupColor.red.strong)!,
            Markup.textMarkup(.strikeOut, page: 2, lines: [CGRect(x: 30, y: 235, width: 90, height: 18)], color: MarkupColor.black.strong)!,
            Markup(kind: .note, page: 2, bounds: CGRect(x: 300, y: 200, width: 24, height: 24), color: MarkupColor.yellow.light, text: "期中考这一页"),
            Markup(kind: .text, page: 1, bounds: CGRect(x: 30, y: 40, width: 160, height: 40), color: MarkupColor.blue.strong,
                   text: "文字框 Text", fontSize: 16),
            Markup.ink(page: 1, strokes: [[CGPoint(x: 250, y: 40), CGPoint(x: 300, y: 80), CGPoint(x: 360, y: 60)]],
                       color: MarkupColor.green.strong, lineWidth: 3)!,
        ]
    }

    // MARK: - 改动记录

    @Test("记改动：新增、改、删；改回原样不算改动；原文件里没有的批注删掉就没了")
    func recordChanges() {
        let original = Markup(id: "a", kind: .note, page: 1, bounds: CGRect(x: 0, y: 0, width: 20, height: 20), color: "#F9D65C", text: "旧")
        var draft = MarkupDraft(deckPath: "/deck.pdf")
        #expect(draft.isEmpty)

        var changed = original
        changed.text = "新"
        draft.record(id: "a", changed, original: original)
        #expect(draft.changes["a"] == changed && !draft.isEmpty)
        draft.record(id: "a", original, original: original)
        #expect(draft.isEmpty)

        draft.record(id: "a", nil, original: original)
        #expect(draft.deleted == ["a"] && draft.changes.isEmpty)
        // 撤销删除：恢复原样
        draft.record(id: "a", original, original: original)
        #expect(draft.isEmpty)

        let added = Markup(id: "b", kind: .note, page: 2, bounds: .zero, color: "#F9D65C")
        draft.record(id: "b", added, original: nil)
        #expect(draft.changes["b"] == added)
        draft.record(id: "b", nil, original: nil)
        #expect(draft.isEmpty)
    }

    @Test("套用计划：删掉的、改过的先去掉再加；原文件里已经没有的 id，删除忽略、改动当作新增")
    func plan() {
        var draft = MarkupDraft(deckPath: "/deck.pdf")
        let modified = Markup(id: "kept", kind: .note, page: 1, bounds: .zero, color: "#000000", text: "改过")
        let added = Markup(id: "new", kind: .note, page: 2, bounds: .zero, color: "#000000")
        let orphan = Markup(id: "gone-elsewhere", kind: .note, page: 1, bounds: .zero, color: "#000000")
        draft.changes = ["kept": modified, "new": added, "gone-elsewhere": orphan]
        draft.deleted = ["removed", "missing"]
        let plan = draft.plan(fileIDs: ["kept", "removed", "untouched"])
        #expect(plan.remove == ["kept", "removed"])
        #expect(Set(plan.add.map(\.id)) == ["kept", "new", "gone-elsewhere"])
        #expect(plan.add.map(\.page) == plan.add.map(\.page).sorted())
    }

    @Test("编解码：字段名固定，读得回来")
    func codable() throws {
        var draft = MarkupDraft(deckPath: "/Course/Lecture 3.pdf")
        for markup in samples() { draft.record(id: markup.id, markup, original: nil) }
        draft.deleted = ["auto-1"]
        let data = try JSONEncoder().encode(draft)
        #expect(try JSONDecoder().decode(MarkupDraft.self, from: data) == draft)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["version", "deckPath", "changes", "deleted"])
        let ink = try #require((json["changes"] as? [String: [String: Any]])?.values.first { $0["kind"] as? String == "ink" })
        #expect(Set(ink.keys) == ["id", "kind", "page", "bounds", "strokes", "color", "lineWidth"])
    }

    @Test("颜色：十六进制互转；高亮和便签不给黑色；认得出工具条上的颜色")
    func colors() {
        #expect(NSColor(markupHex: "#2F6FD6")?.markupHex == "#2F6FD6")
        #expect(NSColor(markupHex: "zz") == nil)
        #expect(!MarkupColor.palette(for: .highlight).contains(.black))
        #expect(MarkupColor.palette(for: .ink).contains(.black))
        #expect(MarkupColor.matching("#f9d65c", for: .highlight) == .yellow)
        #expect(MarkupColor.matching("#F9D65C", for: .ink) == nil)
        #expect(MarkupColor.defaultColor(for: .highlight).hex(for: .highlight) == "#F9D65C")
    }

    @Test("画笔线条：去掉挨得太近的点，补点后相邻不超过间距，起点终点不变")
    func smoothing() throws {
        let raw = [CGPoint(x: 0, y: 0), CGPoint(x: 0.2, y: 0.1), CGPoint(x: 20, y: 0), CGPoint(x: 20, y: 20), CGPoint(x: 0, y: 20)]
        let smooth = InkStroke.smooth(raw, spacing: 2)
        #expect(smooth.first == raw.first)
        let last = try #require(smooth.last)
        #expect(abs(last.x) < 0.001 && abs(last.y - 20) < 0.001)
        #expect(smooth.count > 25)
        for (a, b) in zip(smooth, smooth.dropFirst()) { #expect(hypot(b.x - a.x, b.y - a.y) <= 2.6) }
        // 只有一两个点时原样返回
        #expect(InkStroke.smooth([CGPoint(x: 1, y: 1)]) == [CGPoint(x: 1, y: 1)])
    }

    @Test("拖动：框、每行、每一笔一起平移")
    func move() {
        let ink = Markup.ink(page: 1, strokes: [[CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 30)]], color: "#000000", lineWidth: 2)!
        let moved = ink.moved(by: CGVector(dx: 5, dy: -3))
        #expect(moved.bounds == ink.bounds.offsetBy(dx: 5, dy: -3))
        #expect(moved.strokes == [[CGPoint(x: 15, y: 7), CGPoint(x: 25, y: 27)]])
        #expect(ink.bounds == CGRect(x: 8, y: 8, width: 14, height: 24))
    }

    // MARK: - PDFKit

    @Test("六种批注写进 PDF 再读回来：类型、位置、每行、每一笔、颜色、文字、字号、线宽、id 都在")
    func roundTrip() throws {
        let fixture = try Fixture()
        let document = try #require(PDFDocument(url: fixture.deck))
        let markups = samples()
        for markup in markups { document.page(at: markup.page - 1)!.addAnnotation(MarkupPDF.annotation(for: markup)) }
        let out = fixture.root.appendingPathComponent("out.pdf")
        #expect(document.write(to: out))

        let reloaded = try #require(PDFDocument(url: out))
        let entries = MarkupPDF.entries(in: reloaded)
        #expect(entries.map(\.id).sorted() == markups.map(\.id).sorted())
        for markup in markups {
            let entry = try #require(entries.first { $0.id == markup.id })
            let back = try #require(MarkupPDF.markup(from: entry.annotation, id: entry.id, page: entry.page))
            #expect(back.kind == markup.kind && back.page == markup.page)
            #expect(back.color == markup.color)
            #expect(close(back.bounds, markup.bounds))
            #expect((back.text ?? "") == (markup.text ?? ""))
            if let lines = markup.lines {
                let backLines = try #require(back.lines)
                #expect(backLines.count == lines.count)
                for (a, b) in zip(backLines, lines) { #expect(close(a, b)) }
            }
            if let strokes = markup.strokes {
                let backStrokes = try #require(back.strokes)
                #expect(backStrokes.count == strokes.count)
                for (a, b) in zip(backStrokes.flatMap { $0 }, strokes.flatMap { $0 }) {
                    #expect(abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01)
                }
            }
            #expect(back.fontSize == markup.fontSize)
            #expect(back.lineWidth == markup.lineWidth)
        }
    }

    @Test("别的软件加的批注没有 /NM：算出的 id 两次读取相同；重复的加后缀；录音批注和链接不算")
    func derivedIDs() throws {
        let fixture = try Fixture()
        let document = try #require(PDFDocument(url: fixture.deck))
        let page = document.page(at: 0)!
        for _ in 0..<2 {
            let foreign = PDFAnnotation(bounds: CGRect(x: 30, y: 230, width: 100, height: 20), forType: .highlight, withProperties: nil)
            foreign.color = .yellow
            page.addAnnotation(foreign)
        }
        let lecture = PDFAnnotation(bounds: CGRect(x: 370, y: 270, width: 18, height: 18), forType: .text, withProperties: nil)
        lecture.userName = LectureAnnotations.author
        lecture.setValue("recording-1", forAnnotationKey: LectureAnnotations.recordingKey)
        page.addAnnotation(lecture)
        page.addAnnotation(PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 50, height: 10), forType: .link, withProperties: nil))
        let out = fixture.root.appendingPathComponent("foreign.pdf")
        #expect(document.write(to: out))

        let first = MarkupPDF.entries(in: try #require(PDFDocument(url: out))).map(\.id)
        let second = MarkupPDF.entries(in: try #require(PDFDocument(url: out))).map(\.id)
        #expect(first.count == 2)
        #expect(first == second)
        #expect(first[0].hasPrefix("auto-") && first[1] == first[0] + "-1")
    }

    @Test("套用改动：删掉、换成新样子、新增；去掉标注时连弹出框一起去掉")
    func apply() throws {
        let fixture = try Fixture()
        let markups = samples()
        // 先做一份带 3 条批注的“原文件”
        let base = try #require(PDFDocument(url: fixture.deck))
        for markup in markups.prefix(3) { base.page(at: markup.page - 1)!.addAnnotation(MarkupPDF.annotation(for: markup)) }
        #expect(base.write(to: fixture.deck))

        var draft = MarkupDraft(deckPath: fixture.deck.path)
        var recolored = markups[0]
        recolored.color = MarkupColor.green.light
        draft.record(id: recolored.id, recolored, original: markups[0])
        draft.record(id: markups[1].id, nil, original: markups[1])
        draft.record(id: markups[3].id, markups[3], original: nil)

        let document = try #require(PDFDocument(url: fixture.deck))
        // 别的软件加的批注可能带弹出框（PDFKit 自己写出时不存弹出框，这里直接加在内存里的文档上）
        let popup = PDFAnnotation(bounds: CGRect(x: 200, y: 200, width: 100, height: 60), forType: .popup, withProperties: nil)
        let withPopup = try #require(document.page(at: 0)!.annotations.first { $0.value(forAnnotationKey: .name) as? String == markups[1].id })
        withPopup.popup = popup
        document.page(at: 0)!.addAnnotation(popup)
        let entries = MarkupPDF.apply(draft, to: document)
        #expect(Set(entries.map(\.id)) == [markups[0].id, markups[2].id, markups[3].id])
        let first = try #require(entries.first { $0.id == recolored.id })
        #expect(MarkupPDF.markup(from: first.annotation, id: first.id, page: first.page)?.color == MarkupColor.green.light)
        #expect(!document.page(at: 0)!.annotations.contains { $0.type == "Popup" })
    }

    @Test("写回原文件：第一次先备份，以后不再备份；原文件带上批注；可以恢复")
    func overwrite() throws {
        let fixture = try Fixture()
        let backups = OriginalBackups(directory: fixture.root.appendingPathComponent("Originals"))
        let pristine = try fixture.hash(fixture.deck)
        var draft = MarkupDraft(deckPath: fixture.deck.path)
        let markups = samples()
        draft.record(id: markups[0].id, markups[0], original: nil)

        try MarkupPDF.overwrite(fixture.deck, draft: draft, backups: backups)
        let backup = try #require(backups.backup(for: fixture.deck))
        #expect(try fixture.hash(backup) == pristine)
        #expect(try fixture.hash(fixture.deck) != pristine)
        #expect(MarkupPDF.entries(in: try #require(PDFDocument(url: fixture.deck))).map(\.id) == [markups[0].id])

        // 再写一次：已经在文件里的批注不重复，备份仍是第一次之前的原样
        var second = MarkupDraft(deckPath: fixture.deck.path)
        second.record(id: markups[3].id, markups[3], original: nil)
        try MarkupPDF.overwrite(fixture.deck, draft: second, backups: backups)
        #expect(Set(MarkupPDF.entries(in: try #require(PDFDocument(url: fixture.deck))).map(\.id)) == [markups[0].id, markups[3].id])
        #expect(try fixture.hash(backup) == pristine)
        #expect(backups.usage().count == 1)

        try backups.restore(fixture.deck)
        #expect(try fixture.hash(fixture.deck) == pristine)
    }

    @Test("另存为：带上批注和录音批注，原文件不变")
    func export() throws {
        let fixture = try Fixture()
        let pristine = try fixture.hash(fixture.deck)
        var draft = MarkupDraft(deckPath: fixture.deck.path)
        for markup in samples() { draft.record(id: markup.id, markup, original: nil) }
        let out = fixture.root.appendingPathComponent("Copy.pdf")
        try MarkupPDF.export(pdfURL: fixture.deck, draft: draft, to: out)
        #expect(try fixture.hash(fixture.deck) == pristine)
        #expect(MarkupPDF.entries(in: try #require(PDFDocument(url: out))).count == samples().count)
    }

    // MARK: - 存储

    @Test("改动记录：存、读、没有改动时删掉文件；课件改名后跟过去，新路径已有记录时不动")
    func store() throws {
        let fixture = try Fixture()
        let store = MarkupStore(directory: fixture.root.appendingPathComponent("Markup"))
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        var draft = store.load(for: fixture.deck)
        #expect(draft.isEmpty && draft.deckPath == fixture.deck.path)
        draft.record(id: "n", samples()[3], original: nil)
        store.save(draft)
        store.flush()
        #expect(store.load(for: fixture.deck) == draft)

        let renamed = fixture.root.appendingPathComponent("Course/Lecture 03.pdf")
        try FileManager.default.moveItem(at: fixture.deck, to: renamed)
        var remap = PathRemap()
        remap.add(file: fixture.deck.path, to: renamed.path)
        #expect(store.relocate(using: remap) == 1)
        #expect(store.load(for: fixture.deck).isEmpty)
        #expect(store.load(for: renamed).changes == draft.changes)
        #expect(store.load(for: renamed).deckPath == renamed.path)

        var cleared = store.load(for: renamed)
        cleared.record(id: "n", nil, original: nil)
        store.save(cleared)
        store.flush()
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).isEmpty)
    }

    @Test("原文件备份：课件改名后跟过去")
    func backupRelocation() throws {
        let fixture = try Fixture()
        let backups = OriginalBackups(directory: fixture.root.appendingPathComponent("Originals"))
        try backups.backUpIfNeeded(fixture.deck)
        #expect(try backups.backUpIfNeeded(fixture.deck) == false)
        let renamed = fixture.root.appendingPathComponent("Course/Lecture 03.pdf")
        try FileManager.default.moveItem(at: fixture.deck, to: renamed)
        var remap = PathRemap()
        remap.add(file: fixture.deck.path, to: renamed.path)
        #expect(backups.relocate(using: remap) == 1)
        #expect(backups.backup(for: fixture.deck) == nil)
        #expect(backups.backup(for: renamed) != nil)
    }
}
