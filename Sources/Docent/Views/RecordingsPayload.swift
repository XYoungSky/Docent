import Foundation

/// 传给 recordings.html 的数据。纯函数，方便测试。
enum RecordingsPayload {
    enum Status: String { case recording, importing, transcribing, ready }

    /// - Parameter progress: 正在导入时的进度（0…1）。
    static func item(_ recording: Recording, status: Status, elapsed: Double? = nil, organized: Bool = false,
                     progress: Double? = nil) -> [String: Any] {
        var item: [String: Any] = [
            "id": recording.id,
            "title": recording.title,
            "startedAt": recording.startedAt.timeIntervalSince1970 * 1000,
            "duration": recording.duration,
            "status": status.rawValue,
            "organized": organized,
            "tags": recording.displayTags,
        ]
        if let course = recording.coursePath { item["course"] = URL(fileURLWithPath: course).lastPathComponent }
        if let elapsed { item["elapsed"] = elapsed }
        if let progress { item["progress"] = progress }
        return item
    }

    /// - Parameters:
    ///   - queued: 正在排队或正在转写的分段。
    ///   - live: 正在录音时的实时字幕（定稿的文字、还会变的文字）。
    /// - Parameter failures: 转写失败的分段（序号 → 原因）。
    static func detail(_ recording: Recording, lines: [TranscriptLine], status: Status, queued: Set<Int>,
                       failures: [Int: String] = [:], duration: Double? = nil, live: (String, String)? = nil,
                       progress: Double? = nil) -> [String: Any] {
        var payload: [String: Any] = [
            "id": recording.id,
            "title": recording.title,
            "startedAt": recording.startedAt.timeIntervalSince1970 * 1000,
            "duration": duration ?? recording.duration,
            "locale": recording.locale,
            "status": status.rawValue,
            "tags": recording.displayTags,
            "segments": recording.segments.map { segment -> [String: Any] in
                var item: [String: Any] = [
                    "index": segment.index,
                    "duration": segment.duration,
                    "state": segment.state.rawValue,
                    "transcribed": segment.transcribed,
                    "queued": queued.contains(segment.index) || status == .recording || status == .importing,
                ]
                if let error = failures[segment.index] { item["error"] = error }
                return item
            },
            // 换算成录音时间；损坏分段里的句子（不应该有）没法回放，去掉
            "lines": lines.compactMap { line -> [String: Any]? in
                guard let start = recording.time(segment: line.segment, at: line.start) else { return nil }
                let end = recording.time(segment: line.segment, at: line.end) ?? start
                return ["segment": line.segment, "start": line.start, "t": start, "end": max(start, end), "text": line.text]
            },
        ]
        if let deck = recording.deckPath { payload["deck"] = URL(fileURLWithPath: deck).lastPathComponent }
        if let live { payload["live"] = ["text": live.0, "volatile": live.1] }
        if let progress { payload["progress"] = progress }
        return payload
    }

    /// 整理结果（补充要点和课程安排）：带上课件名，时间是录音时间。
    static func supplements(_ result: LectureOrganizer.Result) -> [[String: Any]] {
        result.supplements.map { item in
            var entry: [String: Any] = ["kind": item.kind.rawValue, "point": item.point, "quote": item.quote, "t": item.time]
            if let deck = item.deck {
                entry["deck"] = deck
                entry["deckTitle"] = URL(fileURLWithPath: deck).deletingPathExtension().lastPathComponent
            }
            if let page = item.page { entry["page"] = page }
            return entry
        }
    }

    /// 「AI 整理」进行到哪一步。
    static func organize(_ state: LectureController.OrganizeState, recordedDeck: String?) -> [String: Any] {
        switch state {
        case .finding:
            return ["stage": "finding"]
        case .choosing(let options):
            return ["stage": "choosing", "decks": options.map { option -> [String: Any] in
                [
                    "path": option.candidate.path,
                    "title": option.candidate.title,
                    "folder": option.candidate.folder,
                    "readable": option.candidate.readable,
                    "suggested": option.suggested,
                    "reason": option.reason,
                    "recorded": option.candidate.path == recordedDeck,
                ]
            }]
        case .running(let step, let message, let done, let total):
            return ["stage": "running", "step": step, "message": message, "done": done, "total": total]
        case .failed(let message):
            return ["stage": "failed", "message": message]
        }
    }

    /// 导出的纯文本转写：每段一行，前面是录音时间。
    /// - Parameter corrections: 给出时导出纠正版（改过的句子换成纠正后的）。
    static func text(_ recording: Recording, lines: [TranscriptLine], corrections: LectureOrganizer.Corrections? = nil) -> String {
        var output = "\(recording.title)\n"
        for line in lines {
            guard let time = recording.time(segment: line.segment, at: line.start) else { continue }
            let text = corrections?.text(segment: line.segment, start: line.start) ?? line.text
            output += "\n[\(clock(time))] \(text)"
        }
        return output + "\n"
    }

    /// 导出补充要点或课程安排（Markdown）：补充要点按课件和页分组，课程安排按时间排。
    static func markdown(_ recording: Recording, items: [LectureOrganizer.Supplement], kind: LectureOrganizer.Supplement.Kind) -> String {
        let title = kind == .supplement ? tr("补充要点", "Supplements") : tr("课程安排", "Course arrangements")
        var output = "# \(recording.title) · \(title)\n"
        let chosen = items.filter { $0.kind == kind }
        func entry(_ item: LectureOrganizer.Supplement, page: Bool) -> String {
            var line = "- "
            if page, let number = item.page { line += "**p.\(number)** " }
            line += "[\(clock(item.time))] \(item.point)"
            if !item.quote.isEmpty { line += "\n  > “\(item.quote)”" }
            return line
        }
        if chosen.isEmpty { return output + "\n" + tr("（无）", "(none)") + "\n" }
        if kind == .arrangement {
            for item in chosen.sorted(by: { $0.time < $1.time }) {
                var line = entry(item, page: false)
                if let deck = item.deck, let page = item.page {
                    line += tr("（课件 \(URL(fileURLWithPath: deck).deletingPathExtension().lastPathComponent) 第 \(page) 页）",
                               " (deck \(URL(fileURLWithPath: deck).deletingPathExtension().lastPathComponent), page \(page))")
                }
                output += "\n" + line
            }
            return output + "\n"
        }
        let groups = Dictionary(grouping: chosen) { $0.deck ?? "" }
        for key in groups.keys.sorted(by: { ($0.isEmpty ? 1 : 0, $0) < ($1.isEmpty ? 1 : 0, $1) }) {
            let heading = key.isEmpty ? tr("未对应课件页", "Not tied to a slide") : URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent
            output += "\n## \(heading)\n"
            for item in groups[key]!.sorted(by: { ($0.page ?? 0, $0.time) < ($1.page ?? 0, $1.time) }) {
                output += "\n" + entry(item, page: true)
            }
            output += "\n"
        }
        return output
    }

    /// 录音时间，总是 h:mm:ss（录音条和导出的文字共用）。整理时发给模型的用 `LectureOrganizer.clock`，不到一小时不带小时。
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
    }
}
