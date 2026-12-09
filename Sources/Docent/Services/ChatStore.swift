import Foundation

/// 对话记录，保存在 ~/Library/Application Support/Docent/Chats。
/// - 当前会话：`Chats/<课件路径的哈希>.json`（格式从 1.x 起不变，旧版本也读得出）；
/// - 旧会话（v2.3 起）：`Chats/History/<课件路径的哈希>/<会话 id>.json`，格式相同。
final class ChatStore {
    private let directory: URL
    private let queue = DispatchQueue(label: "Docent.ChatStore", qos: .utility)
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// - Parameter directory: 对话保存在哪个文件夹（测试时换成临时文件夹）。
    init(directory: URL = AppPaths.chats) {
        self.directory = directory
    }

    private func fileURL(for sourcePath: String) -> URL {
        directory.appendingPathComponent(AppPaths.hash(sourcePath) + ".json")
    }

    private var historyRoot: URL { directory.appendingPathComponent("History", isDirectory: true) }

    private func historyFolder(for sourcePath: String) -> URL {
        historyRoot.appendingPathComponent(AppPaths.hash(sourcePath), isDirectory: true)
    }

    private func historyURL(_ id: UUID, for sourcePath: String) -> URL {
        historyFolder(for: sourcePath).appendingPathComponent(id.uuidString + ".json")
    }

    private func decode(_ file: URL) -> ChatThread? {
        (try? Data(contentsOf: file)).flatMap { try? decoder.decode(ChatThread.self, from: $0) }
    }

    func load(for source: URL) -> ChatThread {
        let path = source.standardizedFileURL.path
        guard let data = try? Data(contentsOf: fileURL(for: path)),
              let thread = try? decoder.decode(ChatThread.self, from: data) else {
            return ChatThread(sourcePath: path)
        }
        return thread
    }

    /// 这份课件有没有对话（当前会话或旧会话）。没有时打开课件会按内容指纹找改名前的记录。
    func hasThread(for source: URL) -> Bool {
        let path = source.standardizedFileURL.path
        return FileManager.default.fileExists(atPath: fileURL(for: path).path) || !Self.files(in: historyFolder(for: path)).isEmpty
    }

    // MARK: - 旧会话（v2.3）

    /// 会话列表里的一项。
    struct SessionSummary: Identifiable, Equatable {
        var id: UUID
        var title: String
        var updatedAt: Date
        var messageCount: Int
        /// 这个会话里碰过的页（路线图用）。
        var touchedPages: Set<Int>
    }

    /// 存进历史。都在写入队列里做，和之前排队的保存保持先后顺序。
    func archive(_ thread: ChatThread) {
        var thread = thread
        let id = thread.id ?? UUID()
        thread.id = id
        guard let data = try? encoder.encode(thread) else { return }
        let folder = historyFolder(for: thread.sourcePath)
        let url = historyURL(id, for: thread.sourcePath)
        queue.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 这份课件的旧会话，最近的在前。要读每个文件，放在后台调用。
    func history(for source: URL) -> [SessionSummary] {
        let folder = historyFolder(for: source.standardizedFileURL.path)
        return queue.sync {
            Self.files(in: folder).compactMap { file -> SessionSummary? in
                guard let thread = decode(file), let id = thread.id ?? UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { return nil }
                return SessionSummary(id: id, title: thread.displayTitle, updatedAt: thread.updatedAt,
                                      messageCount: thread.messages.count, touchedPages: Roadmap.touchedPages(thread.messages))
            }
            .sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    func loadArchived(_ id: UUID, for source: URL) -> ChatThread? {
        let url = historyURL(id, for: source.standardizedFileURL.path)
        return queue.sync {
            guard var thread = decode(url) else { return nil }
            thread.id = thread.id ?? id
            return thread
        }
    }

    func deleteArchived(_ id: UUID, for source: URL) {
        let path = source.standardizedFileURL.path
        let url = historyURL(id, for: path)
        let folder = historyFolder(for: path)
        queue.async {
            try? FileManager.default.removeItem(at: url)
            // 删空了就把文件夹也删掉
            if Self.files(in: folder).isEmpty { try? FileManager.default.removeItem(at: folder) }
        }
    }

    /// 改旧会话的名字。
    func renameArchived(_ id: UUID, for source: URL, to title: String?) {
        guard var thread = loadArchived(id, for: source) else { return }
        thread.title = title
        archive(thread)
    }

    /// 课件改了位置：对话挪到新路径下。新路径下已经有当前会话时不合并，两份都留着。
    /// 旧会话按文件挪进新路径的历史文件夹（会话 id 不同，不会冲突）。返回挪了几份当前会话。
    @discardableResult
    func relocate(using remap: PathRemap) -> Int {
        // 在写入队列里做：之前排队的保存先写完，不会在挪走之后又写回旧文件
        queue.sync {
            var moved = 0
            for file in Self.files(in: directory) {
                guard var thread = decode(file), let new = remap.file(thread.sourcePath) else { continue }
                let target = fileURL(for: new)
                guard !FileManager.default.fileExists(atPath: target.path) else { continue }
                thread.sourcePath = new
                guard let encoded = try? encoder.encode(thread), (try? encoded.write(to: target, options: .atomic)) != nil else { continue }
                try? FileManager.default.removeItem(at: file)
                moved += 1
            }
            for folder in Self.folders(in: historyRoot) {
                for file in Self.files(in: folder) {
                    guard var thread = decode(file), let new = remap.file(thread.sourcePath) else { continue }
                    let targetFolder = historyFolder(for: new)
                    let target = targetFolder.appendingPathComponent(file.lastPathComponent)
                    guard !FileManager.default.fileExists(atPath: target.path) else { continue }
                    thread.sourcePath = new
                    try? FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
                    guard let encoded = try? encoder.encode(thread), (try? encoded.write(to: target, options: .atomic)) != nil else { continue }
                    try? FileManager.default.removeItem(at: file)
                }
                if Self.files(in: folder).isEmpty { try? FileManager.default.removeItem(at: folder) }
            }
            return moved
        }
    }

    /// 所有对话（含旧会话）对应的课件路径（登记课件用）。要读对话文件，放在后台调用。
    static func sourcePaths(in directory: URL = AppPaths.chats) -> [String] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        func path(_ file: URL) -> String? {
            (try? Data(contentsOf: file)).flatMap { try? decoder.decode(ChatThread.self, from: $0) }?.sourcePath
        }
        var paths = files(in: directory).compactMap(path)
        // 每个历史文件夹里的会话属于同一份课件，读一个就够了
        let history = directory.appendingPathComponent("History", isDirectory: true)
        paths += folders(in: history).compactMap { files(in: $0).lazy.compactMap(path).first }
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    private static func files(in directory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
    }

    private static func folders(in directory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    }

    func save(_ thread: ChatThread) {
        let url = fileURL(for: thread.sourcePath)
        guard let data = try? encoder.encode(thread) else { return }
        queue.async {
            try? data.write(to: url, options: .atomic)
        }
    }
}
