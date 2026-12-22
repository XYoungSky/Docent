import Foundation
import Testing
@testable import Docent

/// 系统提示词可以改、可以恢复（v2.4.2）。
@Suite("系统提示词")
@MainActor
struct SystemPromptTests {
    private func context(_ instructions: String? = nil) -> PromptBuilder.Context {
        var context = PromptBuilder.Context(title: "Signals", pageCount: 1, currentPage: 1, text: DocumentText(pages: ["PAGE-ONE"]), latestText: nil,
                                            charLimit: 50_000, historyLimit: 20, tokenBudget: 64_000, pageImageJPEG: nil)
        context.profile = "PROFILE"
        context.record = "RECORD"
        context.instructions = instructions
        return context
    }

    @Test("改的只是写作说明：学习档案、课件、学习记录照旧接在后面")
    func customInstructions() throws {
        let builtIn = PromptBuilder.systemPrompt(context())
        let custom = PromptBuilder.systemPrompt(context("MY-RULES"))
        #expect(builtIn.hasPrefix(PromptBuilder.defaultInstructions + "\n\n"))
        #expect(custom.hasPrefix("MY-RULES\n\n"))
        #expect(builtIn.dropFirst(PromptBuilder.defaultInstructions.count) == custom.dropFirst("MY-RULES".count))
        for part in ["PROFILE", "Signals", "<courseware>\n", "PAGE-ONE", "\n</courseware>\n\n<study_record>", "RECORD"] {
            #expect(custom.contains(part), "\(part)")
        }
    }

    @Test("内置的两版都在预留的 token 以内；用户改得更长时从课件预算里扣")
    func allowance() throws {
        for text in [PromptBuilder.chineseInstructions, PromptBuilder.englishInstructions] {
            #expect(TokenEstimate.of(text) <= PromptBuilder.instructionsAllowance, "\(TokenEstimate.of(text))")
            #expect(text.contains("```svg") && text.contains("```mermaid"))
        }
        #expect(context().coursewareTokenBudget == context("短").coursewareTokenBudget)
        let long = String(repeating: "长", count: 10_000)
        #expect(try #require(context(long).coursewareTokenBudget) == #require(context().coursewareTokenBudget) - 3_000)
    }

    @Test("保存后重新读取仍在；清空、改回和内置一样时恢复内置，不留副本")
    func storage() {
        let name = "DocentTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.customInstructions == nil)
        settings.setInstructions("  MY-RULES\n")
        #expect(AppSettings(defaults: defaults).customInstructions == "MY-RULES")
        for reset in [nil, "  ", PromptBuilder.defaultInstructions] {
            settings.setInstructions("MY-RULES")
            settings.setInstructions(reset)
            #expect(settings.customInstructions == nil)
            #expect(AppSettings(defaults: defaults).systemPrompts.isEmpty)
        }
    }

    @Test("自定义要求分行写的，发给模型时保留分行；只有一行时格式不变")
    func customRequests() {
        #expect(ExplanationStyle(custom: "用英文\n").block.hasSuffix(tr("：", ": ") + "用英文"))
        #expect(ExplanationStyle(custom: "范围：全讲\n\n 图：用英文 ").block.hasSuffix("\n  范围：全讲\n  图：用英文"))
    }
}
