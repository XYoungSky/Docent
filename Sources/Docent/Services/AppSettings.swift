import Foundation
import Observation

struct ConnectionConfig: Sendable {
    var providerID: UUID
    var kind: ProviderPreset
    var baseURL: String
    var apiKey: String
    var model: String
    /// 深度思考（仅对 DeepSeek 类型发送 `thinking` 参数，其他服务不认识这个参数）。
    var thinking: Bool
    /// 设置里选的思考强度；实际发不发、发什么看 `sentEffort`。
    var reasoningEffort: ReasoningEffort = .auto
    /// 缓存保留 1 小时（仅对支持的类型发送）。
    var longCache = false
    /// 只用满足隐私要求的上游（仅对 OpenRouter 发送）。
    var privacy: ProviderPrivacy = .any

    /// 请求里实际发送的思考强度；为空时不发送，由模型用默认值。只发这个接口类型和模型认识的取值
    /// （改过接口类型后，保存的值可能不在其中）；DeepSeek 关掉深度思考时不发。
    var sentEffort: ReasoningEffort? {
        guard reasoningEffort != .auto, kind.reasoningEfforts(model: model).contains(reasoningEffort),
              thinking || !kind.hasThinkingToggle else { return nil }
        return reasoningEffort
    }

    /// 要在请求里显式标出缓存断点的模型：OpenRouter 上的 Claude（OpenAI、DeepSeek 等是自动缓存，不用标）。
    var needsCacheBreakpoints: Bool {
        kind == .openRouter && OpenAIClient.isAnthropicModel(model)
    }

    /// 服务商的缓存大约能保留多久；为空表示较长（DeepSeek 为数小时到数天）或不清楚，界面上不提示过期。
    var cacheLifetime: TimeInterval? {
        switch kind {
        case .kimiPlatform: longCache ? 3_600 : 300
        case .kimiCode: 300
        // 上游各家不同；Claude、OpenAI 的默认缓存都在 5 分钟左右
        case .openRouter: 300
        // ChatGPT 的缓存和 OpenAI 接口差不多，几分钟没用就可能过期
        case .codex: 300
        case .deepSeek: nil
        case .custom: OpenAIClient.isOpenAI(baseURL) ? 300 : nil
        }
    }
}

@MainActor
@Observable
final class AppSettings {
    /// 没选过识别方式时用 Whisper（2.1 起）：课程安排靠日期、数字，标准识别在教室里容易听错、漏掉。
    /// 模型没下载时按标准识别转写（`LectureTranscriber`），录音条和设置里会提示。选过的照旧。
    static let defaultTranscriptionEngine = TranscriptionEngine.whisper

    /// 第一次启动、旧版本没存地址时用 DeepSeek 的地址。
    static let defaultBaseURL = ProviderPreset.deepSeek.baseURL
    /// 最多保存的服务商数量。
    static let maxProviders = 5

    private enum Key {
        static let providers = "api.providers"
        static let activeProvider = "api.activeProvider"
        static let taskModels = "api.taskModels"
        // 以下 5 项是旧版本的单一配置，只在首次启动新版本时用来迁移
        static let baseURL = "api.baseURL"
        static let model = "api.model"
        static let thinking = "api.thinking"
        static let hasKey = "api.hasKey"
        static let fetchedModels = "api.fetchedModels"
        static let autoExplain = "explain.auto"
        static let autoExplainDelay = "explain.autoDelay"
        static let explanationDetail = "explain.style.detail"
        static let explanationDiagrams = "explain.style.diagrams"
        static let explanationExamples = "explain.style.examples"
        static let explanationCustom = "explain.style.custom"
        static let contextLimit = "context.charLimit"
        static let historyLimit = "context.historyLimit"
        static let budgetPercent = "context.budgetPercent"
        static let sendPageImage = "context.pageImage"
        static let noVisionModels = "context.noVisionModels"
        static let systemPrompts = "prompt.system"
        static let learnerProfile = "memory.profile"
        static let courseNotes = "memory.courseNotes"
        static let compactHistory = "context.compactHistory"
        static let chatFontSize = "ui.chatFontSize"
        static let chatSerif = "ui.chatSerif"
        static let figureOpacity = "ui.figureOpacity"
        static let dragSelectsRegion = "reader.dragSelectsRegion"
        static let recordingLocale = "recording.locale"
        static let recordingBitRate = "recording.bitRate"
        static let recordingLimitHours = "recording.limitHours"
        static let transcriptionEngine = "recording.engine"
        static let showLectureAnnotations = "recording.showAnnotations"
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// 保存的服务商（1…maxProviders 个），其中 `activeProviderID` 是正在使用的那个。
    private(set) var providers: [APIProvider] { didSet { saveProviders() } }
    var activeProviderID: UUID { didSet { defaults.set(activeProviderID.uuidString, forKey: Key.activeProvider) } }
    /// 单独选了模型的任务；不在这里的任务跟随“讲解与提问”。
    private(set) var taskModels: [ModelTask: ModelRef] { didSet { saveTaskModels() } }
    /// 因为服务商被删除而改回跟随的任务 → 原来用的服务商名称。只在这次运行中提示，重新选择后清除。
    private(set) var taskFallbacks: [ModelTask: String] = [:]
    var autoExplain: Bool { didSet { defaults.set(autoExplain, forKey: Key.autoExplain) } }
    var autoExplainDelay: Double { didSet { defaults.set(autoExplainDelay, forKey: Key.autoExplainDelay) } }
    var explanationStyle: ExplanationStyle {
        didSet {
            defaults.set(explanationStyle.detail.rawValue, forKey: Key.explanationDetail)
            defaults.set(explanationStyle.diagrams.rawValue, forKey: Key.explanationDiagrams)
            defaults.set(explanationStyle.examples.rawValue, forKey: Key.explanationExamples)
            defaults.set(explanationStyle.custom, forKey: Key.explanationCustom)
        }
    }
    /// 放进上下文的课件文字上限（字符数）。
    var contextCharLimit: Int { didSet { defaults.set(contextCharLimit, forKey: Key.contextLimit) } }
    /// 每次请求携带的历史消息条数。
    var historyLimit: Int { didSet { defaults.set(historyLimit, forKey: Key.historyLimit) } }
    /// 一次请求最多占用模型上下文窗口的比例（0.2…0.9），其余留给回答。
    var contextBudgetPercent: Double { didSet { defaults.set(contextBudgetPercent, forKey: Key.budgetPercent) } }
    /// 随提问附上当前页截图，让模型看到图片与公式。
    var sendPageImage: Bool { didSet { defaults.set(sendPageImage, forKey: Key.sendPageImage) } }
    /// 实际请求中拒绝了图片的模型，之后不再给它们发送截图。
    var noVisionModels: [String] { didSet { defaults.set(noVisionModels, forKey: Key.noVisionModels) } }
    /// 用户改过的写作说明（系统提示里课件之前的部分）：界面语言代码 → 全文。没改过的语言不在里面，用内置的，
    /// 这样以后的版本改进内置提示词时才跟得上。
    private(set) var systemPrompts: [String: String] { didSet { defaults.set(systemPrompts, forKey: Key.systemPrompts) } }
    /// 学习者档案：学生写的背景和目标，所有课件通用（相当于 Claude Code 的用户级 CLAUDE.md）。
    var learnerProfile: String { didSet { defaults.set(learnerProfile, forKey: Key.learnerProfile) } }
    /// 课程说明：课程文件夹路径 → 说明（相当于项目级的 CLAUDE.md / AGENTS.md）。课程文件夹本身保持只读，说明存在这里。
    private(set) var courseNotes: [String: String] { didSet { defaults.set(courseNotes, forKey: Key.courseNotes) } }
    /// 对话超出上限时，把要丢掉的较早对话整理成学习记录，而不是直接丢掉。
    var compactHistory: Bool { didSet { defaults.set(compactHistory, forKey: Key.compactHistory) } }
    /// 讲解正文字号（pt）。
    var chatFontSize: Double { didSet { defaults.set(chatFontSize, forKey: Key.chatFontSize) } }
    /// 讲解正文使用衬线字体。
    var chatSerif: Bool { didSet { defaults.set(chatSerif, forKey: Key.chatSerif) } }
    /// 图表预览窗口的不透明度（0.3…1），半透明时可以透过它对照课件。
    var figureOpacity: Double { didSet { defaults.set(figureOpacity, forKey: Key.figureOpacity) } }
    static let figureOpacityRange = 0.3...1.0
    /// 在课件上拖动默认是框选（否则默认选文字）；按住 Shift 拖动临时换成另一种。
    var dragSelectsRegion: Bool { didSet { defaults.set(dragSelectsRegion, forKey: Key.dragSelectsRegion) } }
    /// 课堂录音的转写语言（口音），例如 `en_US`。
    var recordingLocale: String { didSet { defaults.set(recordingLocale, forKey: Key.recordingLocale) } }
    /// 录音码率：32 kbps（3 小时约 46 MB）或 64 kbps（约 90 MB）。
    var recordingBitRate: Int { didSet { defaults.set(recordingBitRate, forKey: Key.recordingBitRate) } }
    /// 录满这么多小时自动停止。
    var recordingLimitHours: Int { didSet { defaults.set(recordingLimitHours, forKey: Key.recordingLimitHours) } }
    var transcriptionEngine: TranscriptionEngine { didSet { defaults.set(transcriptionEngine.rawValue, forKey: Key.transcriptionEngine) } }
    /// 在课件上显示课堂录音整理出的批注。
    var showLectureAnnotations: Bool { didSet { defaults.set(showLectureAnnotations, forKey: Key.showLectureAnnotations) } }

    @ObservationIgnored private var keyCache: [UUID: String] = [:]
    /// 也可以通过环境变量提供 Key（便于命令行启动和调试），在服务商没有保存 Key 时使用。
    @ObservationIgnored private let environmentKey: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var migrated = false
        let loaded: [APIProvider]
        if let data = defaults.data(forKey: Key.providers),
           let stored = try? JSONDecoder().decode([APIProvider].self, from: data), !stored.isEmpty {
            loaded = Array(stored.prefix(Self.maxProviders))
        } else {
            loaded = [Self.legacyProvider(defaults)]
            migrated = true
        }
        let storedActive = defaults.string(forKey: Key.activeProvider).flatMap(UUID.init(uuidString:))
        providers = loaded
        activeProviderID = loaded.first { $0.id == storedActive }?.id ?? loaded[0].id
        taskModels = Self.loadTaskModels(defaults, providers: loaded)
        autoExplain = defaults.bool(forKey: Key.autoExplain)
        autoExplainDelay = defaults.object(forKey: Key.autoExplainDelay) as? Double ?? 1.5
        explanationStyle = ExplanationStyle(
            detail: ExplanationStyle.Detail(rawValue: defaults.string(forKey: Key.explanationDetail) ?? "") ?? .normal,
            diagrams: ExplanationStyle.Diagrams(rawValue: defaults.string(forKey: Key.explanationDiagrams) ?? "") ?? .normal,
            examples: ExplanationStyle.Examples(rawValue: defaults.string(forKey: Key.explanationExamples) ?? "") ?? .necessary,
            custom: defaults.string(forKey: Key.explanationCustom) ?? ""
        )
        contextCharLimit = defaults.object(forKey: Key.contextLimit) as? Int ?? 400_000
        historyLimit = defaults.object(forKey: Key.historyLimit) as? Int ?? 16
        contextBudgetPercent = min(max(defaults.object(forKey: Key.budgetPercent) as? Double ?? 0.8, 0.2), 0.9)
        sendPageImage = defaults.object(forKey: Key.sendPageImage) as? Bool ?? true
        noVisionModels = (defaults.stringArray(forKey: Key.noVisionModels) ?? []).filter { !$0.isEmpty }
        systemPrompts = defaults.dictionary(forKey: Key.systemPrompts) as? [String: String] ?? [:]
        learnerProfile = defaults.string(forKey: Key.learnerProfile) ?? ""
        courseNotes = defaults.dictionary(forKey: Key.courseNotes) as? [String: String] ?? [:]
        compactHistory = defaults.object(forKey: Key.compactHistory) as? Bool ?? true
        chatFontSize = defaults.object(forKey: Key.chatFontSize) as? Double ?? 15
        chatSerif = defaults.bool(forKey: Key.chatSerif)
        dragSelectsRegion = defaults.bool(forKey: Key.dragSelectsRegion)
        recordingLocale = defaults.string(forKey: Key.recordingLocale) ?? "en_US"
        recordingBitRate = [32_000, 64_000].contains(defaults.integer(forKey: Key.recordingBitRate)) ? defaults.integer(forKey: Key.recordingBitRate) : 32_000
        recordingLimitHours = (1...6).contains(defaults.integer(forKey: Key.recordingLimitHours)) ? defaults.integer(forKey: Key.recordingLimitHours) : 3
        transcriptionEngine = defaults.string(forKey: Key.transcriptionEngine).flatMap(TranscriptionEngine.init(rawValue:)) ?? Self.defaultTranscriptionEngine
        showLectureAnnotations = defaults.object(forKey: Key.showLectureAnnotations) as? Bool ?? true
        figureOpacity = min(max(defaults.object(forKey: Key.figureOpacity) as? Double ?? 1, Self.figureOpacityRange.lowerBound),
                            Self.figureOpacityRange.upperBound)
        let envKey = ProcessInfo.processInfo.environment["DOCENT_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        environmentKey = envKey?.isEmpty == false ? envKey : nil
        if migrated {
            saveProviders()
            defaults.set(activeProviderID.uuidString, forKey: Key.activeProvider)
        }
    }

    /// 旧版本只有一组配置：转成第一个服务商，Key 继续使用原来的钥匙串条目。旧的设置项保留不删，方便回退版本。
    private static func legacyProvider(_ defaults: UserDefaults) -> APIProvider {
        let baseURL = defaults.string(forKey: Key.baseURL) ?? defaultBaseURL
        let preset = ProviderPreset.detect(baseURL)
        let host = URL(string: baseURL.contains("://") ? baseURL : "https://" + baseURL)?.host
        var provider = APIProvider(name: preset == .custom ? (host ?? preset.name) : preset.name,
                                   baseURL: baseURL, keyAccount: "api-key")
        provider.model = (defaults.string(forKey: Key.model) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        provider.thinking = defaults.object(forKey: Key.thinking) as? Bool ?? true
        provider.fetchedModels = defaults.stringArray(forKey: Key.fetchedModels) ?? []
        provider.hasKey = defaults.bool(forKey: Key.hasKey)
        return provider
    }

    private func saveProviders() {
        if let data = try? JSONEncoder().encode(providers) { defaults.set(data, forKey: Key.providers) }
    }

    /// 按任务的原始值保存；认不出的任务（新版本加的）和已经不存在的服务商跳过。
    private static func loadTaskModels(_ defaults: UserDefaults, providers: [APIProvider]) -> [ModelTask: ModelRef] {
        guard let data = defaults.data(forKey: Key.taskModels),
              let stored = try? JSONDecoder().decode([String: ModelRef].self, from: data) else { return [:] }
        let ids = Set(providers.map(\.id))
        var result: [ModelTask: ModelRef] = [:]
        for (key, ref) in stored {
            guard let task = ModelTask(rawValue: key), task.isConfigurable, ids.contains(ref.providerID) else { continue }
            result[task] = ref
        }
        return result
    }

    private func saveTaskModels() {
        let stored = Dictionary(uniqueKeysWithValues: taskModels.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Key.taskModels) }
    }

    // MARK: - 服务商

    private var activeIndex: Int { providers.firstIndex { $0.id == activeProviderID } ?? 0 }

    /// 正在使用的服务商。设置页直接绑定它的字段进行编辑。
    var activeProvider: APIProvider {
        get { providers[activeIndex] }
        set { providers[activeIndex] = newValue }
    }

    var canAddProvider: Bool { providers.count < Self.maxProviders }

    /// 按模板新建一个服务商并切换过去。
    @discardableResult
    func addProvider(_ preset: ProviderPreset) -> APIProvider? {
        guard canAddProvider else { return nil }
        let names = Set(providers.map(\.name))
        var name = preset.name
        var suffix = 2
        while names.contains(name) {
            name = "\(preset.name) \(suffix)"
            suffix += 1
        }
        let provider = APIProvider(name: name, baseURL: preset.baseURL, model: preset.model, kind: preset)
        providers.append(provider)
        activeProviderID = provider.id
        return provider
    }

    /// 删除服务商及其钥匙串中的 Key；至少保留一个。
    func removeProvider(_ id: UUID) {
        guard providers.count > 1, let index = providers.firstIndex(where: { $0.id == id }) else { return }
        let removed = providers.remove(at: index)
        Keychain.write("", for: removed.keyAccount)
        keyCache[id] = nil
        if activeProviderID == id { activeProviderID = providers[min(index, providers.count - 1)].id }
        // 用着这个服务商的任务改回跟随，并在设置里提示
        for (task, ref) in taskModels where ref.providerID == id {
            taskModels[task] = nil
            taskFallbacks[task] = removed.displayName
        }
    }

    /// 修改指定服务商（异步任务结束时用户可能已切换到别的服务商，因此按 ID 修改）。
    func updateProvider(_ id: UUID, _ change: (inout APIProvider) -> Void) {
        guard let index = providers.firstIndex(where: { $0.id == id }) else { return }
        change(&providers[index])
    }

    /// 改地址时，认得出的官方地址顺带更新接口类型；代理、中转等地址保留原来的类型。
    var baseURL: String {
        get { activeProvider.baseURL }
        set {
            activeProvider.baseURL = newValue
            let detected = ProviderPreset.detect(newValue)
            if detected != .custom { activeProvider.kind = detected }
        }
    }

    var model: String {
        get { activeProvider.model }
        set { activeProvider.model = newValue }
    }

    var thinking: Bool {
        get { activeProvider.thinking }
        set { activeProvider.thinking = newValue }
    }

    /// 正在用的服务商和模型可选的思考强度（含“默认”）；不能调时为空。
    var effortOptions: [ReasoningEffort] { activeProvider.kind.reasoningEfforts(model: effectiveModel) }

    /// 界面上显示的思考强度。改过接口类型后，保存的值可能不在新的选项里：显示为“默认”（请求里也不会发送）。
    var shownEffort: ReasoningEffort {
        effortOptions.contains(activeProvider.reasoningEffort) ? activeProvider.reasoningEffort : .auto
    }

    /// 现在能选强度：DeepSeek 要先开着深度思考。
    var showsEffort: Bool { !effortOptions.isEmpty && (thinking || !activeProvider.kind.hasThinkingToggle) }

    // MARK: - API Key

    /// 当前服务商是否可以发请求：有 Key，或者是不需要 Key 的本机 / 局域网服务（Ollama、LM Studio 等）、本机的 Codex CLI。
    var hasAPIKey: Bool { hasKey(for: activeProviderID) }

    func hasKey(for id: UUID) -> Bool {
        guard let provider = providers.first(where: { $0.id == id }) else { return false }
        return provider.kind.isCodex || provider.hasKey || environmentKey != nil || OpenAIClient.isLocal(provider.baseURL)
    }

    /// 这个任务用的服务商可以发请求。
    func canRequest(_ task: ModelTask) -> Bool {
        hasKey(for: resolved(task)?.provider.id ?? activeProviderID)
    }

    /// 钥匙串中保存的 Key（设置页显示的就是它）。
    func storedKey(for id: UUID) -> String {
        if let cached = keyCache[id] { return cached }
        guard let provider = providers.first(where: { $0.id == id }) else { return "" }
        let key = provider.hasKey ? (Keychain.read(provider.keyAccount) ?? "") : ""
        keyCache[id] = key
        return key
    }

    func apiKey(for id: UUID) -> String {
        let key = storedKey(for: id)
        return key.isEmpty ? (environmentKey ?? "") : key
    }

    func setAPIKey(_ key: String, for id: UUID) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let provider = providers.first(where: { $0.id == id }), trimmed != storedKey(for: id) else { return }
        keyCache[id] = trimmed
        Keychain.write(trimmed, for: provider.keyAccount)
        updateProvider(id) { $0.hasKey = !trimmed.isEmpty }
    }

    // MARK: - 模型

    var modelChoices: [String] { modelChoices(for: activeProviderID, current: effectiveModel) }

    /// 某个服务商的模型菜单：接口返回的列表加上正在用的模型。
    func modelChoices(for id: UUID, current: String) -> [String] {
        var seen = Set<String>()
        let fetched = providers.first { $0.id == id }?.fetchedModels ?? []
        return (fetched + [current]).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    var modelMenuChoices: [String] { modelMenuChoices(for: activeProviderID, current: effectiveModel) }

    /// 模型菜单里的顺序。模型多到要搜索时（如 OpenRouter 的几百个），当前模型和最近用过的排在前面，
    /// 不输入也能直接选到；其余靠输入名称搜索。模型少时保持原来的顺序。
    func modelMenuChoices(for id: UUID, current: String) -> [String] {
        let all = modelChoices(for: id, current: current)
        guard all.count > PopMenu.filterLimit else { return all }
        let available = Set(all)
        var seen = Set<String>()
        let recent = providers.first { $0.id == id }?.recentModels ?? []
        let front = ([current] + recent).filter { available.contains($0) && seen.insert($0).inserted }
        return front + all.filter { !seen.contains($0) }
    }

    /// 从模型菜单里选择模型，并记进最近使用。直接在输入框里改模型名不算（每输入一个字都会触发）。
    func chooseModel(_ name: String) {
        model = name
        noteRecentModel(name, for: activeProviderID)
    }

    private func noteRecentModel(_ name: String, for id: UUID) {
        updateProvider(id) { provider in
            var recent = provider.recentModels.filter { $0 != name }
            recent.insert(name, at: 0)
            provider.recentModels = Array(recent.prefix(6))
            // 从菜单里选过模型，说明已经看过列表，新模型的标记不再显示
            provider.newModels = []
        }
    }

    /// 记下接口返回的模型列表：测试连接、Codex CLI 的后台刷新共用。不替换已选的模型；
    /// `chooseDefault` 时（测试连接）还没选模型的，选上服务商推荐的（Codex 的默认模型），回答下方才显示得出模型名。
    /// Codex 的列表里没有上下文窗口（窗口在用量里报告，见 `learnContextWindow`），合并而不清空已记下的；
    /// 新出现的模型记进 `newModels`，菜单里标「新」。
    func applyListing(_ listing: ModelListing, to providerID: UUID, chooseDefault: Bool) {
        updateProvider(providerID) { provider in
            if provider.kind.isCodex {
                provider.newModels = Self.newModels(known: provider.fetchedModels, unseen: provider.newModels,
                                                    fetched: listing.names, preferred: listing.preferred)
                provider.detectedContextWindows.merge(listing.windows) { $1 }
            } else {
                provider.detectedContextWindows = listing.windows
            }
            provider.fetchedModels = listing.names
            provider.modelInfo = listing.infos
            if chooseDefault, provider.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let preferred = listing.preferred {
                provider.model = preferred
            }
        }
    }

    /// 刷新后要标「新」的模型：原来列表里没有的，加上之前标过、还没看过、现在仍在列表里的；服务商推荐的排在最前面。
    /// 原来的列表是空的（第一次测试连接）时，都不算新。
    static func newModels(known: [String], unseen: [String], fetched: [String], preferred: String?) -> [String] {
        guard !known.isEmpty else { return [] }
        let old = Set(known), available = Set(fetched)
        var seen = Set<String>()
        var result = (unseen + fetched.filter { !old.contains($0) }).filter { available.contains($0) && seen.insert($0).inserted }
        if let preferred, let index = result.firstIndex(of: preferred) { result.insert(result.remove(at: index), at: 0) }
        return result
    }

    /// `CodexHost` 顺便得知的事：后台刷新到的模型列表、模型的上下文窗口。服务商已经删掉或不是 Codex 时不记。
    func apply(_ discovery: CodexDiscovery) {
        switch discovery {
        case .models(let providerID, let listing):
            guard providers.first(where: { $0.id == providerID })?.kind.isCodex == true else { return }
            applyListing(listing, to: providerID, chooseDefault: false)
        case .contextWindow(let providerID, let model, let tokens):
            learnContextWindow(tokens, providerID: providerID, model: model)
        }
    }

    /// 不改用新模型，也不再标「新」。
    func dismissNewModels(for providerID: UUID) {
        guard providers.first(where: { $0.id == providerID })?.newModels.isEmpty == false else { return }
        updateProvider(providerID) { $0.newModels = [] }
    }

    /// 模型菜单右侧的灰字：价格（模型列表报告了价格时），或者 Codex 新出现的模型标「新」。
    func modelMenuDetail(_ providerID: UUID, _ model: String) -> String? {
        if let price = priceLabel(providerID, model) { return price }
        return providers.first { $0.id == providerID }?.newModels.contains(model) == true ? tr("新", "New") : nil
    }

    /// 实际请求使用的模型名，由用户填写或从接口返回的列表中选择。
    var effectiveModel: String {
        model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 这个模型是否会收到页面截图：请求中拒绝过图片，或模型列表里说不支持图片时都不发。
    func sendsImages(_ providerID: UUID, _ model: String) -> Bool {
        sendPageImage && !noVisionModels.contains(model) && modelInfo(providerID, model)?.acceptsImages != false
    }

    /// 测试连接时模型列表里报告的元数据。
    func modelInfo(_ providerID: UUID, _ model: String) -> ModelInfo? {
        providers.first { $0.id == providerID }?.modelInfo[model]
    }

    /// max_tokens 最多发多少：`limit` 和模型列表报告的上限中较小的那个。
    func outputCap(_ providerID: UUID, _ model: String, limit: Int) -> Int {
        min(limit, modelInfo(providerID, model)?.maxOutput ?? limit)
    }

    /// 模型菜单右侧显示的价格（每百万 token 的输入 / 输出）；模型列表没有报告时为空。
    func priceLabel(_ providerID: UUID, _ model: String) -> String? {
        modelInfo(providerID, model)?.price?.label
    }

    func markNoVision(_ model: String) {
        if !model.isEmpty, !noVisionModels.contains(model) { noVisionModels.append(model) }
    }

    // MARK: - 上下文预算

    /// 接口没有报告、也没有手动设置时使用的上下文窗口。
    static let defaultContextWindow = 128_000
    static let contextWindowPresets = [32_000, 64_000, 128_000, 200_000, 256_000, 1_000_000]

    /// 接口为当前模型报告的上下文窗口。
    var detectedContextWindow: Int? { activeProvider.detectedContextWindows[effectiveModel] }

    /// 当前服务商与模型的上下文窗口（token）：手动设置 > 接口报告 > 默认值。
    var contextWindow: Int { activeProvider.contextWindow ?? detectedContextWindow ?? Self.defaultContextWindow }

    /// 当前服务商与模型一次请求（课件 + 历史 + 当前提问）最多使用的 token 数。
    var contextTokenBudget: Int { contextTokenBudget(activeProviderID, effectiveModel) }

    func contextTokenBudget(_ providerID: UUID, _ model: String) -> Int {
        let budget = Int(Double(contextWindow(providerID, model)) * contextBudgetPercent)
        let overhead = fixedOverhead(providerID)
        return overhead == 0 ? budget : max(4_000, budget - overhead)
    }

    /// Codex CLI 每次请求自带的 token（工具定义、权限说明、环境信息），锁定工具后实测约 6k，按 7k 留出。
    /// 只取决于服务商，不随对话变化，系统提示里课件的摘取范围因此保持稳定（硬性原则 3）。
    static let codexOverhead = 7_000

    private func fixedOverhead(_ providerID: UUID) -> Int {
        providers.first { $0.id == providerID }?.kind.isCodex == true ? Self.codexOverhead : 0
    }

    /// 一次性调用（路线图大纲、录音整理）一次请求能放多少 token 的输入：上下文窗口 × 设置的比例，
    /// 扣掉留给输出的部分（最多窗口的四分之一）和提示本身的开销，不低于 `floor`。
    /// 估算偏低的模型按校准系数缩小，让实际用量仍落在设置的比例内。
    func inputBudget(_ config: ConnectionConfig, maxOutput: Int, overhead: Int, floor: Int) -> Int {
        let window = Double(contextWindow(config.providerID, config.model)) / (quirks(config.providerID, config.model).tokenScale ?? 1)
        return max(floor, Int(window * contextBudgetPercent) - min(maxOutput, Int(window) / 4) - overhead
                   - fixedOverhead(config.providerID))
    }

    /// “讲解与提问”的连接：正在使用的服务商和 AI 面板里选的模型。
    var connection: ConnectionConfig {
        let provider = activeProvider
        return connection(provider, model: effectiveModel, thinking: provider.thinking, reasoningEffort: provider.reasoningEffort)
    }

    /// 某个任务的连接。没有单独选模型、选的服务商已不存在或没填模型时，跟随“讲解与提问”。
    func connection(for task: ModelTask) -> ConnectionConfig {
        // 按任务降低强度之后，再按模型支持的调整一次
        guard let chosen = resolved(task) else { return modelSupported(Self.capped(connection, for: task)) }
        let (provider, ref) = chosen
        return connection(provider, model: ref.model.trimmingCharacters(in: .whitespacesAndNewlines),
                          thinking: ref.thinking ?? provider.thinking,
                          reasoningEffort: ref.reasoningEffort ?? provider.reasoningEffort)
    }

    /// 跟随“讲解与提问”时，按任务的上限降低思考强度；上限是“低”的任务同时关掉深度思考（DeepSeek）。
    static func capped(_ config: ConnectionConfig, for task: ModelTask) -> ConnectionConfig {
        guard let cap = task.effortCap else { return config }
        var config = config
        config.reasoningEffort = ReasoningEffort.capped(config.reasoningEffort, at: cap, supported: config.kind.reasoningEfforts(model: config.model))
        if let rank = cap.rank, rank <= ReasoningEffort.low.rank! { config.thinking = false }
        return config
    }

    /// 任务实际用的单独设置；跟随“讲解与提问”时为空。
    private func resolved(_ task: ModelTask) -> (provider: APIProvider, ref: ModelRef)? {
        guard let ref = taskModels[task], let provider = providers.first(where: { $0.id == ref.providerID }),
              !ref.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (provider, ref)
    }

    private func connection(_ provider: APIProvider, model: String, thinking: Bool, reasoningEffort: ReasoningEffort) -> ConnectionConfig {
        modelSupported(ConnectionConfig(providerID: provider.id, kind: provider.kind, baseURL: provider.baseURL,
                                        apiKey: apiKey(for: provider.id), model: model, thinking: thinking,
                                        reasoningEffort: reasoningEffort, longCache: provider.longCache, privacy: provider.privacy))
    }

    /// Codex 的模型各自声明支持哪些强度：选的这档这个模型不支持时，降到它支持的（plan.md #23）。
    private func modelSupported(_ config: ConnectionConfig) -> ConnectionConfig {
        guard config.kind.isCodex else { return config }
        var config = config
        config.reasoningEffort = CodexEffort.supported(config.reasoningEffort, advertised: modelInfo(config.providerID, config.model)?.efforts)
        return config
    }

    // MARK: - 按任务选择模型

    /// 给任务单独选模型；传入空值改回跟随“讲解与提问”。
    func setTaskModel(_ ref: ModelRef?, for task: ModelTask) {
        guard task.isConfigurable else { return }
        taskModels[task] = ref
        taskFallbacks[task] = nil
    }

    /// 从模型菜单里给任务选模型，并记进那个服务商的最近使用。
    func chooseTaskModel(_ name: String, for task: ModelTask) {
        guard var ref = taskModels[task] else { return }
        ref.model = name
        setTaskModel(ref, for: task)
        noteRecentModel(name, for: ref.providerID)
    }

    // MARK: - 系统提示词（v2.4.2）

    static let instructionsLimit = 12_000

    /// 当前界面语言下用户改过的写作说明；没改过时为空。
    var customInstructions: String? { systemPrompts[Localizer.shared.code] }

    /// 换成用户写的写作说明；为空或和内置的一样时恢复内置。
    /// 只在用户点「应用」时调用，不随打字变：系统提示每变一次，课件的缓存就要全价重写一次（硬性原则 3）。
    func setInstructions(_ text: String?) {
        let trimmed = String((text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.instructionsLimit))
        let value = trimmed.isEmpty || trimmed == PromptBuilder.defaultInstructions ? nil : trimmed
        if systemPrompts[Localizer.shared.code] != value { systemPrompts[Localizer.shared.code] = value }
    }

    // MARK: - 学习档案

    static let profileLimit = 1_000
    static let courseNotesLimit = 4_000

    func courseNotes(for course: URL) -> String {
        courseNotes[course.standardizedFileURL.path] ?? ""
    }

    /// 课程文件夹改了名、挪了位置：课程说明跟过去。新位置已经有说明时保留新的。
    func relocateCourseNotes(using remap: PathRemap) {
        var notes = courseNotes
        for (path, text) in courseNotes {
            guard let new = remap.folder(path), notes[new] == nil else { continue }
            notes[path] = nil
            notes[new] = text
        }
        if notes != courseNotes { courseNotes = notes }
    }

    func setCourseNotes(_ text: String, for course: URL) {
        let key = course.standardizedFileURL.path
        let trimmed = String(text.prefix(Self.courseNotesLimit))
        if trimmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            courseNotes[key] = nil
        } else if courseNotes[key] != trimmed {
            courseNotes[key] = trimmed
        }
    }

    // MARK: - 自动检测到的模型限制
    //
    // 按服务商和模型分别记录（异步请求结束时用户可能已经切换了服务商，因此都按 ID 读写）。

    func quirks(_ providerID: UUID, _ model: String) -> ModelQuirks {
        providers.first { $0.id == providerID }?.modelQuirks[model] ?? ModelQuirks()
    }

    func updateQuirks(_ providerID: UUID, _ model: String, _ change: (inout ModelQuirks) -> Void) {
        guard !model.isEmpty else { return }
        updateProvider(providerID) { provider in
            var quirks = provider.modelQuirks[model] ?? ModelQuirks()
            change(&quirks)
            provider.modelQuirks[model] = quirks.isEmpty ? nil : quirks
        }
    }

    /// 某个服务商与模型的上下文窗口：手动设置 > 接口报告 > 默认值。
    func contextWindow(_ providerID: UUID, _ model: String) -> Int {
        guard let provider = providers.first(where: { $0.id == providerID }) else { return Self.defaultContextWindow }
        return provider.contextWindow ?? provider.detectedContextWindows[model] ?? Self.defaultContextWindow
    }

    /// 接口报错说上下文超长并给出了真实上限：记下来。手动设置的值比它还大时说明设错了，改回自动。
    /// - Returns: 上下文窗口是否因此变小（变小了就不必再额外缩减预算）。
    @discardableResult
    func recordContextLimit(_ limit: Int, _ providerID: UUID, _ model: String) -> Bool {
        let before = contextWindow(providerID, model)
        guard limit >= 1024, limit < before else { return false }
        updateProvider(providerID) { provider in
            provider.detectedContextWindows[model] = limit
            if let manual = provider.contextWindow, manual > limit { provider.contextWindow = nil }
        }
        return true
    }

    /// Codex CLI 在用量里报告的模型上下文窗口（`modelContextWindow`）：记下来。每个模型只在第一次用（或者 Codex
    /// 报告的值变了）时变一次，课件的摘取范围也只跟着变这一次，之后保持稳定（硬性原则 3）。手动设置的窗口仍然优先。
    func learnContextWindow(_ tokens: Int, providerID: UUID, model: String) {
        guard tokens >= 1024, !model.isEmpty,
              let provider = providers.first(where: { $0.id == providerID }), provider.kind.isCodex,
              provider.detectedContextWindows[model] != tokens else { return }
        updateProvider(providerID) { $0.detectedContextWindows[model] = tokens }
    }

    /// 用接口返回的真实 prompt token 数校准本地估算。只在偏差超过 15% 时才调整，
    /// 校准值稳定下来后不再变化，避免课件摘取范围（也就是系统提示）跟着来回变动。
    func calibrate(_ providerID: UUID, _ model: String, actual: Int, estimate: Int) {
        guard actual > 0, estimate >= 2_000 else { return }
        let ratio = min(max(Double(actual) / Double(estimate), 0.5), 2.5)
        let current = quirks(providerID, model).tokenScale ?? 1
        guard abs(ratio - current) / current > 0.15 else { return }
        let updated = ((current + ratio) / 2 * 100).rounded() / 100
        updateQuirks(providerID, model) { $0.tokenScale = abs(updated - 1) < 0.05 ? nil : updated }
    }

    /// 设置页显示的当前模型自动检测结果。
    var detectionNotes: [String] {
        var notes: [String] = []
        if noVisionModels.contains(effectiveModel) { notes.append(tr("不支持图片", "No image input")) }
        let quirks = quirks(activeProviderID, effectiveModel)
        if let max = quirks.maxOutput {
            notes.append(max == 0 ? tr("不发送最大输出", "No max_tokens") : tr("最大输出 ", "Max output ") + TokenEstimate.label(max))
        }
        if !quirks.omit.isEmpty { notes.append(tr("不接受 ", "Rejects ") + quirks.omit.joined(separator: ", ")) }
        if let scale = quirks.tokenScale { notes.append(tr("token 估算 ×", "Token estimate ×") + String(format: "%.2f", scale)) }
        return notes
    }

    /// 清除当前模型的自动检测结果，下次请求重新检测。
    func resetDetection() {
        noVisionModels.removeAll { $0 == effectiveModel }
        updateProvider(activeProviderID) { $0.modelQuirks[effectiveModel] = nil }
    }
}
