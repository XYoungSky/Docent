import Foundation
import PDFKit

/// 课件自带的目录（PDF 书签），按文档顺序摊平成一列，供侧边栏的「目录」显示。
struct DeckOutline: Equatable {
    struct Item: Identifiable, Equatable {
        /// 在目录树里的位置，比如 "0.2.1"：同一份文件每次读出来一样，用来记展开状态、找回跳转目标。
        let id: String
        let title: String
        let depth: Int
        /// 跳到的页码（从 1 开始）；没有跳转目标时为 nil。
        let page: Int?
        let hasChildren: Bool

        /// 上一级的 id；第一层为 nil。
        var parent: String? { DeckOutline.parent(of: id) }
    }

    let items: [Item]
    /// 文件里标成默认展开的条目。
    let initiallyExpanded: Set<String>

    var isEmpty: Bool { items.isEmpty }

    static func parent(of id: String) -> String? {
        id.lastIndex(of: ".").map { String(id[..<$0]) }
    }

    init(items: [Item], initiallyExpanded: Set<String> = []) {
        self.items = items
        self.initiallyExpanded = initiallyExpanded
    }

    @MainActor
    init(document: PDFDocument) {
        var items: [Item] = []
        var expanded: Set<String> = []
        func walk(_ node: PDFOutline, path: String?, depth: Int) {
            for index in 0..<node.numberOfChildren {
                guard let child = node.child(at: index) else { continue }
                let id = path.map { "\($0).\(index)" } ?? "\(index)"
                var page: Int?
                if let target = Self.destination(of: child)?.page {
                    let found = document.index(for: target)
                    if found >= 0, found < document.pageCount { page = found + 1 }
                }
                let title = (child.label ?? "").components(separatedBy: .newlines).joined(separator: " ")
                    .trimmingCharacters(in: .whitespaces)
                items.append(Item(id: id, title: title.isEmpty ? "—" : title, depth: depth, page: page,
                                  hasChildren: child.numberOfChildren > 0))
                if child.isOpen, child.numberOfChildren > 0 { expanded.insert(id) }
                walk(child, path: id, depth: depth + 1)
            }
        }
        if let root = document.outlineRoot { walk(root, path: nil, depth: 0) }
        self.init(items: items, initiallyExpanded: expanded)
    }

    /// 目录项的跳转目标：有的文件写成 destination，有的写成 GoTo 动作。
    static func destination(of outline: PDFOutline) -> PDFDestination? {
        outline.destination ?? (outline.action as? PDFActionGoTo)?.destination
    }

    /// 按 id 找回文件里的目录项（跳转时用）。
    @MainActor
    static func node(_ id: String, in document: PDFDocument) -> PDFOutline? {
        var node = document.outlineRoot
        for part in id.split(separator: ".") {
            guard let index = Int(part), let current = node, index < current.numberOfChildren else { return nil }
            node = current.child(at: index)
        }
        return node
    }

    /// 看得到的条目：上面每一级都展开着。
    func visible(expanded: Set<String>) -> [Item] {
        var hidden: Set<String> = []
        return items.filter { item in
            guard let parent = item.parent else { return true }
            if hidden.contains(parent) || !expanded.contains(parent) {
                hidden.insert(item.id)
                return false
            }
            return true
        }
    }

    /// 当前页所在的章节：起始页不晚于当前页、页码最大的条目。页码相同时取层级更深的（章和它的第一节常在同一页），
    /// 再相同取文档顺序里靠前的（附录等指回前面的条目排在后面，不该抢走正文的章节）。
    /// 它被折叠起来时，换成看得到的最近一层上级。
    func current(page: Int, expanded: Set<String>) -> String? {
        var best: Item?
        for item in items {
            guard let start = item.page, start <= page else { continue }
            if let chosen = best, let chosenStart = chosen.page,
               start < chosenStart || (start == chosenStart && item.depth <= chosen.depth) { continue }
            best = item
        }
        guard var id = best?.id else { return nil }
        let shown = Set(visible(expanded: expanded).map(\.id))
        while !shown.contains(id), let parent = Self.parent(of: id) {
            id = parent
        }
        return id
    }
}
