import AppKit
import PDFKit

/// 批注（`Markup`）和 PDFKit 注释之间的转换：读出课件里可以编辑的批注、把改动套到文档上、另存和写回原文件。
///
/// 可以编辑的是高亮、下划线、删除线、便签、文字框、画笔，不管是 Docent 加的还是课件里原有的（和「预览」一样）。
/// 课堂录音的批注（`LectureAnnotations`）不算，链接、表单等其他注释也不碰。
enum MarkupPDF {
    /// 一条可以编辑的批注：id、所在页（从 1 开始）和 PDFKit 的注释对象。
    struct Entry {
        let id: String
        let page: Int
        let annotation: PDFAnnotation
    }

    private static let kinds: [String: Markup.Kind] = [
        "Highlight": .highlight, "Underline": .underline, "StrikeOut": .strikeOut,
        "Text": .note, "FreeText": .text, "Ink": .ink,
    ]

    /// 便签图标的大小（点）。PDFKit 写出时会把便签统一成 24 × 24（左上角不动），这里用同样的大小。
    static let noteSize: CGFloat = 24
    /// 文字框的字号和颜色另外存一份：PDFKit 把它们写进 `/DA` 时格式不对（写成了名字而不是字符串），自己也读不回来。
    static let fontSizeKey = PDFAnnotationKey(rawValue: "/DocentFontSize")
    static let textColorKey = PDFAnnotationKey(rawValue: "/DocentTextColor")
    static let defaultFontSize: Double = 14
    static let defaultLineWidth: Double = 2

    static func kind(of annotation: PDFAnnotation) -> Markup.Kind? {
        guard let type = annotation.type, LectureAnnotations.target(of: annotation) == nil else { return nil }
        return kinds[type.hasPrefix("/") ? String(type.dropFirst()) : type]
    }

    // MARK: - 读出

    /// 文档里所有可以编辑的批注，按页、按页内顺序。
    ///
    /// id 用注释的 `/NM`；没有的（别的软件加的），按页码、类型、位置和文字算一个，同一份文件每次算出来一样。
    /// 重复的 id 依次加后缀。
    static func entries(in document: PDFDocument) -> [Entry] {
        var result: [Entry] = []
        var seen: Set<String> = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations where kind(of: annotation) != nil {
                var id = name(of: annotation) ?? derivedID(of: annotation, page: index + 1)
                if seen.contains(id) {
                    var suffix = 1
                    while seen.contains("\(id)-\(suffix)") { suffix += 1 }
                    id = "\(id)-\(suffix)"
                }
                seen.insert(id)
                result.append(Entry(id: id, page: index + 1, annotation: annotation))
            }
        }
        return result
    }

    private static func name(of annotation: PDFAnnotation) -> String? {
        guard let name = annotation.value(forAnnotationKey: .name) as? String,
              !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return name
    }

    private static func derivedID(of annotation: PDFAnnotation, page: Int) -> String {
        let b = annotation.bounds
        let box = [b.minX, b.minY, b.width, b.height].map { String(format: "%.1f", $0) }.joined(separator: ",")
        return "auto-" + AppPaths.hash("\(page)|\(annotation.type ?? "")|\(box)|\(annotation.contents ?? "")")
    }

    /// PDFKit 注释 → 批注。
    static func markup(from annotation: PDFAnnotation, id: String, page: Int) -> Markup? {
        guard let kind = kind(of: annotation) else { return nil }
        let bounds = annotation.bounds
        var markup = Markup(id: id, kind: kind, page: page, bounds: bounds,
                            color: (annotation.color.alphaComponent > 0 ? annotation.color : .black).markupHex,
                            text: annotation.contents)
        switch kind {
        case .highlight, .underline, .strikeOut:
            markup.lines = lines(of: annotation)
        case .note:
            break
        case .text:
            // Docent 加的用自己存的字号和颜色；别的软件加的用 PDFKit 读出的
            let storedColor = (annotation.value(forAnnotationKey: textColorKey) as? String).flatMap { NSColor(markupHex: $0) }
            markup.color = (storedColor ?? annotation.fontColor ?? .black).markupHex
            let storedSize = (annotation.value(forAnnotationKey: fontSizeKey) as? NSNumber)?.doubleValue
                ?? (annotation.value(forAnnotationKey: fontSizeKey) as? String).flatMap(Double.init)
            markup.fontSize = storedSize ?? Double(annotation.font?.pointSize ?? CGFloat(defaultFontSize))
        case .ink:
            markup.strokes = (annotation.paths ?? []).map { points(of: $0, offset: bounds.origin) }.filter { !$0.isEmpty }
            markup.lineWidth = Double(annotation.border?.lineWidth ?? CGFloat(defaultLineWidth))
        }
        return markup
    }

    /// 文字标注每一行的矩形：四边形的点相对注释框的原点，每 4 个一组。
    private static func lines(of annotation: PDFAnnotation) -> [CGRect] {
        let origin = annotation.bounds.origin
        let points = (annotation.quadrilateralPoints ?? []).map(\.pointValue)
        guard points.count >= 4 else { return [annotation.bounds] }
        return stride(from: 0, to: points.count - 3, by: 4).map { start in
            let quad = points[start..<start + 4]
            let xs = quad.map(\.x), ys = quad.map(\.y)
            return CGRect(x: xs.min()! + origin.x, y: ys.min()! + origin.y,
                          width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
    }

    private static func points(of path: NSBezierPath, offset: CGPoint) -> [CGPoint] {
        var result: [CGPoint] = []
        var buffer = [NSPoint](repeating: .zero, count: 3)
        for index in 0..<path.elementCount {
            let element = path.element(at: index, associatedPoints: &buffer)
            let point: NSPoint
            switch element {
            case .moveTo, .lineTo: point = buffer[0]
            case .cubicCurveTo: point = buffer[2]
            case .quadraticCurveTo: point = buffer[1]
            default: continue
            }
            result.append(CGPoint(x: point.x + offset.x, y: point.y + offset.y))
        }
        return result
    }

    // MARK: - 生成

    /// 批注 → PDFKit 注释。id 写进 `/NM`，写回原文件后下次打开还认得出。
    static func annotation(for markup: Markup) -> PDFAnnotation {
        let color = NSColor(markupHex: markup.color) ?? .systemYellow
        let annotation: PDFAnnotation
        switch markup.kind {
        case .highlight, .underline, .strikeOut:
            let type: PDFAnnotationSubtype = markup.kind == .highlight ? .highlight : markup.kind == .underline ? .underline : .strikeOut
            annotation = PDFAnnotation(bounds: markup.bounds, forType: type, withProperties: nil)
            let origin = markup.bounds.origin
            // 每行一组：左上、右上、左下、右下，相对注释框的原点
            annotation.quadrilateralPoints = (markup.lines ?? [markup.bounds]).flatMap { line in
                [CGPoint(x: line.minX, y: line.maxY), CGPoint(x: line.maxX, y: line.maxY),
                 CGPoint(x: line.minX, y: line.minY), CGPoint(x: line.maxX, y: line.minY)]
                    .map { NSValue(point: NSPoint(x: $0.x - origin.x, y: $0.y - origin.y)) }
            }
            annotation.color = color
        case .note:
            annotation = PDFAnnotation(bounds: markup.bounds, forType: .text, withProperties: nil)
            annotation.iconType = .comment
            annotation.color = color
        case .text:
            annotation = PDFAnnotation(bounds: markup.bounds, forType: .freeText, withProperties: nil)
            let size = markup.fontSize ?? defaultFontSize
            // 用 Helvetica 而不是系统字体：系统字体的名字是私有的，别的阅读器找不到；中文会自动换成系统的中文字体
            annotation.font = textFont(size: size)
            annotation.fontColor = color
            annotation.color = .clear
            annotation.alignment = .left
            let border = PDFBorder()
            border.lineWidth = 0
            annotation.border = border
            annotation.setValue(NSNumber(value: size), forAnnotationKey: fontSizeKey)
            annotation.setValue(markup.color, forAnnotationKey: textColorKey)
        case .ink:
            annotation = PDFAnnotation(bounds: markup.bounds, forType: .ink, withProperties: nil)
            let origin = markup.bounds.origin
            for stroke in markup.strokes ?? [] where !stroke.isEmpty {
                let path = NSBezierPath()
                path.move(to: NSPoint(x: stroke[0].x - origin.x, y: stroke[0].y - origin.y))
                // 只有一个点（点了一下）：画一个很短的线段，显示成圆点
                let rest = stroke.count > 1 ? Array(stroke.dropFirst()) : [CGPoint(x: stroke[0].x + 0.01, y: stroke[0].y)]
                for point in rest { path.line(to: NSPoint(x: point.x - origin.x, y: point.y - origin.y)) }
                annotation.add(path)
            }
            let border = PDFBorder()
            border.lineWidth = CGFloat(markup.lineWidth ?? defaultLineWidth)
            annotation.border = border
            annotation.color = color
        }
        annotation.contents = markup.text
        annotation.modificationDate = Date()
        annotation.setValue(markup.id, forAnnotationKey: .name)
        return annotation
    }

    /// 文字框的字体（编辑时的输入框也用它，看起来和写进去的一致）。
    static func textFont(size: Double) -> NSFont {
        NSFont(name: "Helvetica", size: CGFloat(size)) ?? .systemFont(ofSize: CGFloat(size))
    }

    // MARK: - 套用改动

    /// 把改动套到文档上：删掉的、改过的先去掉，再加上新的样子。返回套完之后所有可以编辑的批注。
    @discardableResult
    static func apply(_ draft: MarkupDraft, to document: PDFDocument) -> [Entry] {
        let current = entries(in: document)
        let plan = draft.plan(fileIDs: current.map(\.id))
        for entry in current where plan.remove.contains(entry.id) {
            remove(entry.annotation)
        }
        for markup in plan.add {
            guard let page = document.page(at: markup.page - 1) else { continue }
            page.addAnnotation(annotation(for: markup))
        }
        return plan.remove.isEmpty && plan.add.isEmpty ? current : entries(in: document)
    }

    /// 从页面上去掉注释，连同它的弹出框。
    static func remove(_ annotation: PDFAnnotation) {
        guard let page = annotation.page else { return }
        if let popup = annotation.popup { page.removeAnnotation(popup) }
        page.removeAnnotation(annotation)
    }

    // MARK: - 写出

    /// 重新打开 `pdfURL`，套上改动（可以再加上课堂录音的批注），写到 `destination`。不动正在显示的文档。
    static func export(pdfURL: URL, draft: MarkupDraft, lectureItems: [LectureAnnotations.Item] = [], to destination: URL) throws {
        guard let document = PDFDocument(url: pdfURL) else { throw CocoaError(.fileReadCorruptFile) }
        apply(draft, to: document)
        if !lectureItems.isEmpty { LectureAnnotations.apply(lectureItems, to: document) }
        guard document.write(to: destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// 把改动写回原文件：先备份原文件（只在第一次），写到临时文件，再替换原文件。
    /// 用 `replaceItemAt` 替换，原文件的创建时间、权限、标签都保留；中途失败时原文件不变。
    static func overwrite(_ source: URL, draft: MarkupDraft, backups: OriginalBackups) throws {
        guard let document = PDFDocument(url: source) else { throw CocoaError(.fileReadCorruptFile) }
        apply(draft, to: document)
        guard let data = document.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
        try backups.backUpIfNeeded(source)
        let fileManager = FileManager.default
        let folder = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: source, create: true)
        defer { try? fileManager.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent(source.lastPathComponent)
        try data.write(to: temporary)
        _ = try fileManager.replaceItemAt(source, withItemAt: temporary)
    }
}
