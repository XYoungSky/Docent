import Foundation

/// 每个课件一份对话记录，保存在 ~/Library/Application Support/PPTReader/Chats。
final class ChatStore {
    private let directory: URL
    private let queue = DispatchQueue(label: "PPTReader.ChatStore", qos: .utility)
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

    func load(for source: URL) -> ChatThread {
        let path = source.standardizedFileURL.path
        guard let data = try? Data(contentsOf: fileURL(for: path)),
              let thread = try? decoder.decode(ChatThread.self, from: data) else {
            return ChatThread(sourcePath: path)
        }
        return thread
    }

    func hasThread(for source: URL) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: source.standardizedFileURL.path).path)
    }

    /// 课件改了位置：对话挪到新路径下。新路径下已经有对话时不合并，两份都留着。返回挪了几份。
    @discardableResult
    func relocate(using remap: PathRemap) -> Int {
        // 在写入队列里做：之前排队的保存先写完，不会在挪走之后又写回旧文件
        queue.sync {
            var moved = 0
            for file in Self.files(in: directory) {
                guard let data = try? Data(contentsOf: file), var thread = try? decoder.decode(ChatThread.self, from: data),
                      let new = remap.file(thread.sourcePath) else { continue }
                let target = fileURL(for: new)
                guard !FileManager.default.fileExists(atPath: target.path) else { continue }
                thread.sourcePath = new
                guard let encoded = try? encoder.encode(thread), (try? encoded.write(to: target, options: .atomic)) != nil else { continue }
                try? FileManager.default.removeItem(at: file)
                moved += 1
            }
            return moved
        }
    }

    /// 所有对话对应的课件路径（登记课件用）。要读每个对话文件，放在后台调用。
    static func sourcePaths(in directory: URL = AppPaths.chats) -> [String] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files(in: directory).compactMap { file in
            (try? Data(contentsOf: file)).flatMap { try? decoder.decode(ChatThread.self, from: $0) }?.sourcePath
        }
    }

    private static func files(in directory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
    }

    func save(_ thread: ChatThread) {
        let url = fileURL(for: thread.sourcePath)
        guard let data = try? encoder.encode(thread) else { return }
        queue.async {
            try? data.write(to: url, options: .atomic)
        }
    }
}
