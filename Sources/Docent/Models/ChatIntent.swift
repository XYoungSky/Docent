import Foundation

/// 用户可以触发的讲解动作。
enum ChatIntent {
    case explainPage(auto: Bool)
    case selection(SelectionAction, String)
    /// 框选区域：截图和框内文字一起提问。
    case region(SelectionAction, PageRegion, text: String)
    case question(String, selection: String?, region: PageRegion? = nil)
    case quick(QuickAction)
    /// 上一条回答达到长度上限被截断，接着写。
    case continuation
}

extension ChatIntent {
    /// 记在消息上的操作类型（`ChatMessage.intent`）。
    var name: String {
        switch self {
        case .explainPage, .quick(.explainPage): "explainPage"
        case .selection(let action, _): "selection." + action.rawValue
        case .region(let action, _, _): "region." + action.rawValue
        case .question: "question"
        case .quick(let action): "quick." + action.rawValue
        case .continuation: "continuation"
        }
    }
}

enum SelectionAction: String, CaseIterable {
    case explain, translate, example, ask

    /// 选中工具条和右键菜单上的名字。
    var title: String {
        switch self {
        case .explain: tr("解释", "Explain")
        case .translate: tr("翻译", "Translate")
        case .example: tr("举例", "Examples")
        case .ask: tr("提问", "Ask")
        }
    }

    var symbol: String {
        switch self {
        case .explain: "sparkles"
        case .translate: "character.bubble"
        case .example: "lightbulb"
        case .ask: "text.bubble"
        }
    }
}

enum QuickAction: String, CaseIterable {
    case explainPage, summary, outline, quiz

    var title: String {
        switch self {
        case .explainPage: tr("讲解本页", "Explain page")
        case .summary: tr("总结课件", "Summarize")
        case .outline: tr("知识框架", "Concept map")
        case .quiz: tr("练习题", "Quiz me")
        }
    }

    var symbol: String {
        switch self {
        case .explainPage: "sparkles"
        case .summary: "list.bullet.rectangle"
        case .outline: "point.3.connected.trianglepath.dotted"
        case .quiz: "checklist"
        }
    }
}

// MARK: - 提问指令

/// 每种操作发给模型的指令，以及界面上显示的提问。发出前由 `PromptBuilder.composeText` 加上页码、选中内容和讲解方式。
extension PromptBuilder {
    static func userMessage(for intent: ChatIntent, page: Int) -> ChatMessage {
        var message = baseMessage(for: intent, page: page)
        message.intent = intent.name
        return message
    }

    /// 回答被截断后接着写的指令（AI 面板和录音问答共用）。
    static var continuationPrompt: String {
        tr("上一条回答达到长度上限，在中途断开了。从断开的地方直接接着写，不要重复已经写过的内容，也不要加开场白。如果正好断在公式、表格、代码块或图（SVG / Mermaid）的中间，就把这一个公式、表格、代码块或图从头完整地重写一遍。",
           "Your last answer hit the length limit and was cut off. Carry on from exactly where it stopped, without repeating anything or adding an introduction. If it stopped in the middle of a formula, table, code block or diagram (SVG / Mermaid), rewrite that one item in full from the start.")
    }

    private static func baseMessage(for intent: ChatIntent, page: Int) -> ChatMessage {
        switch intent {
        case .explainPage(let auto):
            var message = ChatMessage(role: .user, content: tr("讲解第 \(page) 页", "Explain page \(page)"), prompt: explainPrompt(page), page: page)
            message.isAuto = auto
            message.explainsPage = page
            return message
        case .selection(let action, let text):
            let (title, prompt): (String, String) = switch action {
            case .explain: (
                tr("解释选中内容", "Explain selection"),
                tr("解释一下我选中的这段：它是什么意思，为什么这么说，放在这一页和整份课件里起什么作用。",
                   "Explain the passage I selected: what it means, why it's true, and what it's doing on this page and in the deck as a whole."))
            case .translate: (
                tr("翻译选中内容", "Translate selection"),
                tr("把我选中的内容翻译一下（外文译成中文，中文译成英文），直接给译文。公式和专业术语保留原文；有难懂的术语，在译文后面结合课件简单注一下。",
                   "Translate the passage I selected (into English, or into Chinese if it's already English). Give the translation straight away, keeping formulas and technical terms as they are; if any terms are hard to follow, add a short note after the translation using the deck's context."))
            case .example: (
                tr("举例说明选中内容", "Give examples"),
                tr("针对我选中的内容举 1–2 个具体的例子，数值例子、生活里的类比或代码都行，并说明例子和课件里的知识点是怎么对应的。",
                   "Give 1–2 concrete examples of the passage I selected (numbers, an everyday analogy or code all work), and show how each one maps onto the ideas in the deck."))
            case .ask: (
                tr("就选中内容提问", "About the selection"),
                tr("解释一下我选中的这段内容。", "Explain the passage I selected."))
            }
            return ChatMessage(role: .user, content: title, prompt: prompt, page: page, selection: text)
        case .region(let action, let region, let text):
            let (title, prompt): (String, String) = switch action {
            case .explain: (
                tr("解释框选内容", "Explain selected area"),
                tr("解释一下我在课件上框出来的这块内容（图、公式或文字）：它是什么意思，为什么这样，放在这一页和整份课件里起什么作用。",
                   "Explain the area I boxed on the slide (a figure, formula or text): what it means, why it's so, and what it's doing on this page and in the deck as a whole."))
            case .translate: (
                tr("翻译框选内容", "Translate selected area"),
                tr("把我框出来的这块内容翻译一下（外文译成中文，中文译成英文），直接给译文。公式和专业术语保留原文；有难懂的术语，在译文后面结合课件简单注一下。图里的文字也一并翻译。",
                   "Translate the area I boxed (into English, or into Chinese if it's already English). Give the translation straight away, keeping formulas and technical terms as they are; if any terms are hard to follow, add a short note after it using the deck's context. Translate any text inside figures too."))
            case .example: (
                tr("举例说明框选内容", "Examples for selected area"),
                tr("针对我框出来的这块内容举 1–2 个具体的例子，数值例子、生活里的类比或代码都行，并说明例子和课件里的知识点是怎么对应的。",
                   "Give 1–2 concrete examples of the area I boxed (numbers, an everyday analogy or code all work), and show how each one maps onto the ideas in the deck."))
            case .ask: (
                tr("就框选内容提问", "About the selected area"),
                tr("解释一下我框出来的这块内容。", "Explain the area I boxed."))
            }
            return ChatMessage(role: .user, content: title, prompt: prompt, page: region.page,
                               selection: text.isEmpty ? nil : text, region: region)
        case .question(let text, let selection, let region):
            return ChatMessage(role: .user, content: text, page: region?.page ?? page, selection: selection, region: region)
        case .continuation:
            return ChatMessage(role: .user, content: tr("继续", "Continue"), prompt: continuationPrompt, page: page)
        case .quick(let action):
            switch action {
            case .explainPage:
                return baseMessage(for: .explainPage(auto: false), page: page)
            case .summary:
                return ChatMessage(role: .user, content: tr("总结整份课件", "Summarize the deck"), prompt: tr(
                    "总结一下整份课件：用分层列表理出主要内容，标出核心概念、重要结论和公式，说明各部分之间怎么联系，并注明页码。",
                    "Summarize the whole deck as a nested list: the main topics, key concepts, results and formulas, and how the parts connect, with page numbers."), page: page)
            case .outline:
                return ChatMessage(role: .user, content: tr("梳理知识框架", "Concept map"), prompt: tr(
                    "帮我理一下整份课件的知识框架。先把各部分的层次和联系展示出来（Mermaid 思维导图、SVG 或分层列表，哪种最清楚用哪种），再说说建议的学习顺序、重点和难点，注明页码。",
                    "Map out how the deck's ideas fit together. First show the parts and how they connect (a Mermaid mind map, an SVG or a nested list, whichever is clearest), then suggest a study order and point out the key and hard parts, with page numbers."), page: page)
            case .quiz:
                return ChatMessage(role: .user, content: tr("出几道练习题", "Quiz me"), prompt: tr(
                    "围绕整份课件出 3 道练习题，侧重第 \(page) 页附近的内容，由浅入深，选择题和计算/简答题都要有。每道题的答案和解析放在题目下面，用 <details><summary>查看答案</summary> … </details> 折叠起来。",
                    "Write 3 practice questions on the deck, focusing on the material around page \(page), from easy to hard, with both multiple choice and calculation/short answer. Put each answer and its explanation right under the question inside <details><summary>Answer</summary> … </details>."), page: page)
            }
        }
    }

    /// 手动和自动讲解共用：不规定固定的段落顺序，详略、图示和例题交给系统提示里的讲解方式。
    private static func explainPrompt(_ page: Int) -> String {
        tr("讲一下第 \(page) 页：这一页在说什么，为什么是这样，关键的公式或图是什么意思。这一页主要是图的话，结合截图来讲；如果只是标题页、目录或过渡页，一两句话带过就行。",
           "Walk me through page \(page): what it's saying, why it's true, and what its key formulas or figures mean. If the page is mostly figures, work from the screenshot; if it's just a title, contents or transition page, a sentence or two is enough.")
    }
}
