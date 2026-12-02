import Foundation
import PDFKit

/// 文档内搜索的匹配规则（纯逻辑，有测试）。
///
/// PDFKit 的 `findString` 搜不到跨行的词组：页面文字里行与行之间是换行。这里先把文字规范化——
/// 连续的空白（含换行）算一个空格，中文字之间的空白去掉（换行或排版留下的空格）——再匹配，
/// 最后把匹配到的范围换回原文的位置（UTF-16，和 `PDFPage.selection(for:)` 一致）。
enum DocumentSearch {
    /// 规范化后的文字，以及它每个 UTF-16 单元对应原文的位置。
    struct Normalized {
        let text: String
        let offsets: [Int]
    }

    static func normalize(_ original: String) -> Normalized {
        let units = Array(original.utf16)
        var output: [UInt16] = []
        var offsets: [Int] = []
        output.reserveCapacity(units.count)
        offsets.reserveCapacity(units.count)
        var index = 0
        while index < units.count {
            guard isSpace(units[index]) else {
                output.append(units[index])
                offsets.append(index)
                index += 1
                continue
            }
            let start = index
            while index < units.count, isSpace(units[index]) { index += 1 }
            // 开头、结尾的空白不要；中文字之间的空白去掉
            guard let previous = output.last, index < units.count else { continue }
            if isCJK(previous) && isCJK(units[index]) { continue }
            output.append(0x20)
            offsets.append(start)
        }
        return Normalized(text: String(utf16CodeUnits: output, count: output.count), offsets: offsets)
    }

    /// 在一页文字里找所有匹配，返回原文里的范围（按出现顺序，不重叠）。
    static func ranges(of query: String, in original: String, matchCase: Bool) -> [NSRange] {
        let needle = normalize(query).text
        guard !needle.isEmpty else { return [] }
        let normalized = normalize(original)
        return ranges(of: needle, in: normalized, matchCase: matchCase)
    }

    static func ranges(of needle: String, in normalized: Normalized, matchCase: Bool) -> [NSRange] {
        let haystack = normalized.text as NSString
        var options: NSString.CompareOptions = [.diacriticInsensitive, .widthInsensitive]
        if !matchCase { options.insert(.caseInsensitive) }
        var result: [NSRange] = []
        var searchStart = 0
        while searchStart < haystack.length {
            let found = haystack.range(of: needle, options: options, range: NSRange(location: searchStart, length: haystack.length - searchStart))
            guard found.location != NSNotFound, found.length > 0 else { break }
            let first = normalized.offsets[found.location]
            let last = normalized.offsets[NSMaxRange(found) - 1]
            result.append(NSRange(location: first, length: last + 1 - first))
            searchStart = NSMaxRange(found)
        }
        return result
    }

    private static func isSpace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0x0C || unit == 0xA0 || unit == 0x3000
            || (0x2000...0x200B).contains(unit) || unit == 0x2028 || unit == 0x2029
    }

    /// 中日韩文字和全角标点：它们之间本来就不用空格。
    private static func isCJK(_ unit: UInt16) -> Bool {
        (0x4E00...0x9FFF).contains(unit) || (0x3400...0x4DBF).contains(unit) || (0x3000...0x303F).contains(unit)
            || (0x3040...0x30FF).contains(unit) || (0xFF00...0xFFEF).contains(unit) || (0xAC00...0xD7AF).contains(unit)
            || (0xF900...0xFAFF).contains(unit) || (0xD800...0xDFFF).contains(unit)
    }
}

/// 在后台读每页的文字、搜索。单独打开一份文档（和 `PageRenderer` 一样，不和界面上的 PDFView 争用），
/// 页面文字读一次后留着，之后改搜索词就不用再读。
actor SearchIndex {
    struct Match: Equatable, Sendable {
        /// 页码，从 1 开始。
        let page: Int
        /// 原文里的范围；扫描页（用 OCR 识别的文字搜到的）为 nil，只能定位到页。
        let range: NSRange?
    }

    private let url: URL
    private var pages: [DocumentSearch.Normalized]?

    init(url: URL) {
        self.url = url
    }

    /// - Parameter scanned: 扫描页的页码（从 1 开始）→ OCR 识别出的文字。这些页的文字层几乎是空的。
    func search(_ query: String, matchCase: Bool, scanned: [Int: String]) -> [Match] {
        let needle = DocumentSearch.normalize(query).text
        guard !needle.isEmpty else { return [] }
        let pages = loadPages()
        var result: [Match] = []
        for (index, page) in pages.enumerated() {
            if Task.isCancelled { return [] }
            let number = index + 1
            let found = DocumentSearch.ranges(of: needle, in: page, matchCase: matchCase)
            if !found.isEmpty {
                result += found.map { Match(page: number, range: $0) }
            } else if let text = scanned[number] {
                result += DocumentSearch.ranges(of: needle, in: DocumentSearch.normalize(text), matchCase: matchCase)
                    .map { _ in Match(page: number, range: nil) }
            }
        }
        return result
    }

    private func loadPages() -> [DocumentSearch.Normalized] {
        if let pages { return pages }
        let document = PDFDocument(url: url)
        let loaded = (0..<(document?.pageCount ?? 0)).map { DocumentSearch.normalize(document?.page(at: $0)?.string ?? "") }
        pages = loaded
        return loaded
    }
}
