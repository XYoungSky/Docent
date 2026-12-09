import CoreServices
import Foundation

/// 监听课程文件夹里的变化（新增、删除、改名、挪动），有变化时通知刷新文件列表（v2.3）。
/// 用 FSEvents 只读地监听，不在文件夹里写任何东西（硬性原则第 1 条）。
/// 短时间内的多次变化合成一次通知（`latency`），拷进一批课件时只重新扫描一次。
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let handler: () -> Void

    /// - Parameter handler: 在主线程上调用。
    init?(url: URL, latency: TimeInterval = 1.0, handler: @escaping () -> Void) {
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().handler()
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, [url.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
