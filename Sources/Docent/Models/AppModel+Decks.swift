import Foundation

/// 课件改名、挪了位置以后，让按路径存的数据跟过去（见 `DeckRegistry`、`PathRemap`）。
extension AppModel {
    /// 启动时、打开上次的课件之前：登记过、原路径已经不存在的课件，按书签找新位置。
    func relocateMovedDecks() {
        var remap = PathRemap()
        for move in registry.movedByBookmark() { remap.add(file: move.old, to: move.new) }
        relocate(remap)
    }

    /// 打开课件时（转换、读对话之前）：这份课件还没有对话的话，按内容指纹找它以前的位置
    /// （书签跟不上的情况，比如重新下载了同一份文件）；然后把它登记上，内容指纹在文件变了之后才重算。
    func prepareToOpen(_ url: URL) async {
        let path = url.standardizedFileURL.path
        let needsKey = !registry.hasCurrentContentKey(url)
        let hasThread = store.hasThread(for: url)
        guard needsKey || !hasThread else {
            registry.register(url)
            return
        }
        let (key, fingerprint) = await Task.detached(priority: .userInitiated) {
            (DeckRegistry.contentKey(of: url), AppPaths.fingerprint(of: url))
        }.value
        if !hasThread, let key, let old = registry.missing(withContentKey: key), old != path {
            var remap = PathRemap()
            remap.add(file: old, to: path)
            relocate(remap)
        }
        registry.register(url, contentKey: key, fingerprint: key == nil ? nil : fingerprint)
    }

    /// 第一次运行 2.1 时：把已有对话和统计里的课件登记上，以后它们改名、挪位置都跟得上。
    /// 只建书签，不读文件内容（课件可能在 iCloud 里没下载到本机，读内容会触发下载）。
    func registerKnownDecks() {
        let key = "decks.registered"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let statsPaths = stats.deckPaths
        Task { [weak self] in
            let chatPaths = await Task.detached(priority: .utility) { ChatStore.sourcePaths() }.value
            guard let self else { return }
            for path in Set(chatPaths).union(statsPaths) where !self.registry.contains(path)
                && FileManager.default.fileExists(atPath: path) {
                self.registry.register(URL(fileURLWithPath: path), save: false)
            }
            self.registry.save()
            UserDefaults.standard.set(true, forKey: key)
        }
    }

    /// 把对话、统计、课程说明、最近的文件夹、录音、批注、原文件备份和缓存都改到新位置。
    func relocate(_ remap: PathRemap) {
        guard !remap.isEmpty else { return }
        // 先改登记：推出来的文件夹移动会让同一文件夹里的其他课件也跟着改，缓存按这份完整的清单改名
        let moved = registry.relocate(using: remap)
        var renamed = Set<String>()
        for move in moved + remap.files.map({ (old: $0.key, new: $0.value) }) where renamed.insert(move.old).inserted {
            let url = URL(fileURLWithPath: move.new)
            DeckRegistry.relocateCaches(from: move.old, to: url, kind: CourseFileKind(fileExtension: url.pathExtension))
        }
        let chats = store.relocate(using: remap)
        stats.relocate(using: remap)
        settings.relocateCourseNotes(using: remap)
        library.relocate(using: remap)
        RecordingStore.shared.relocate(using: remap)
        MarkupStore.shared.relocate(using: remap)
        OriginalBackups.shared.relocate(using: remap)
        if let last = UserDefaults.standard.string(forKey: Self.lastFileKey), let new = remap.file(last) {
            UserDefaults.standard.set(new, forKey: Self.lastFileKey)
        }
        NSLog("Docent: relocated \(renamed.count) moved deck(s), \(chats) chat(s)")
    }
}
