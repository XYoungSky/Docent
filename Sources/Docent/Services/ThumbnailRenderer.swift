import CoreGraphics
import Foundation
import PDFKit

/// 侧边栏「页面」的缩略图。单独打开一份文档在后台渲染（和 `PageRenderer` 一样，不和界面上的 PDFView、
/// 也不和给模型截图的渲染争用），渲染过的留在缓存里，来回滚动不用重画。
///
/// 读的是文件本身：还没写进原文件的批注不在缩略图上，有批注的页由侧边栏另外标出。
actor ThumbnailRenderer {
    /// 缩略图长边的像素数：侧边栏里最宽约 180 点，Retina 屏上够清楚。
    static let longestSide: CGFloat = 360
    /// 最多缓存多少页（每页约 300 KB）。
    private static let limit = 120

    private let url: URL
    private var document: PDFDocument?
    private var cache: [Int: CGImage] = [:]
    private var order: [Int] = []

    init(url: URL) {
        self.url = url
    }

    /// 第几页（从 1 开始）的缩略图。按裁切框（cropBox）和页面旋转渲染，和阅读区看到的方向一致。
    func image(page number: Int) -> CGImage? {
        if let hit = cache[number] { return hit }
        // 滚得快时，划过去的页不用画
        guard !Task.isCancelled else { return nil }
        if document == nil { document = PDFDocument(url: url) }
        guard let page = document?.page(at: number - 1) else { return nil }
        let size = Self.displaySize(of: page)
        let scale = Self.longestSide / max(size.width, size.height, 1)
        let width = max(Int((size.width * scale).rounded()), 1), height = max(Int((size.height * scale).rounded()), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        // draw(with:to:) 会按页面旋转摆正
        page.draw(with: .cropBox, to: context)
        guard let image = context.makeImage() else { return nil }
        cache[number] = image
        order.append(number)
        if order.count > Self.limit { cache[order.removeFirst()] = nil }
        return image
    }

    /// 页面显示出来的大小（点）：裁切框，转了 90° 或 270° 时宽高对调。
    nonisolated static func displaySize(of page: PDFPage) -> CGSize {
        let bounds = page.bounds(for: .cropBox)
        let quarterTurns = ((page.rotation / 90) % 4 + 4) % 4
        return quarterTurns % 2 == 1 ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
    }
}
