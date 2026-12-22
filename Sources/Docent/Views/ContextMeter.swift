import SwiftUI

/// AI 面板顶部的上下文用量：一个小圆环和百分比，点开看每部分占多少、缓存是否还有效、学习记录整理到哪里
/// （参考 Claude Code 的 /context 与 /usage）。
struct ContextMeter: View {
    @Environment(AppModel.self) private var model
    @ViewState private var showing = false

    var body: some View {
        let chat = model.chat
        // 还没发过请求时没有用量数据，但有对话就显示：刚打开的长对话也能压缩、看学习记录
        if chat.report != nil || chat.hasMessages {
            let report = chat.report
            Button {
                showing.toggle()
            } label: {
                HStack(spacing: 4) {
                    Ring(fraction: report?.windowFraction ?? 0, busy: chat.isRecording)
                    Text(report.map { StatsFormat.percent($0.windowFraction) } ?? "–")
                        .font(.system(size: 11).monospacedDigit())
                }
                .foregroundStyle(Theme.text3)
            }
            .buttonStyle(TextButtonStyle(font: .system(size: 11)))
            .help(tr("上下文用量与缓存", "Context and cache"))
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                ContextDetail(chat: chat, report: report)
            }
        }
    }

    private struct Ring: View {
        let fraction: Double
        let busy: Bool

        var body: some View {
            ZStack {
                Circle().stroke(Theme.text3.opacity(0.3), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: max(0.02, fraction))
                    .stroke(fraction > 0.85 ? Theme.danger : Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 11, height: 11)
            .opacity(busy ? 0.5 : 1)
        }
    }
}

private struct ContextDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let chat: ChatController
    let report: ContextReport?
    @ViewState private var showRecord = false

    private var record: StudyRecord? { chat.record }
    private var isRecording: Bool { chat.isRecording }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(tr("上下文", "Context"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(report.map(summary) ?? tr("提问后显示每部分的用量", "Usage appears after the next question"))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Theme.text3)
            }

            if let report {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(rows(report), id: \.label) { row in
                        PartRow(label: row.label, tokens: row.tokens, total: max(report.breakdown.total, 1), color: row.color)
                    }
                }

                Divider()
                cache(report)
            }

            Divider()
            recordSection

            // 正在用的服务商还剩多少额度（DeepSeek、Kimi）；查不到时不显示，原因在设置里看
            if case .loaded(let balance, _) = model.balances.states[settings.activeProviderID] {
                Divider()
                Text(tr("剩余额度：", "Balance: ") + balance.summary)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(balance.isLow ? Theme.danger : Theme.text2)
                    .help(balance.detail() ?? "")
            }

            Button(tr("编辑学习档案…", "Edit study notes…")) { SettingsWindow.show(.notes) }
                .buttonStyle(TextButtonStyle(font: .system(size: 12)))
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
        .background(Theme.panel)
        .onAppear { model.balances.refreshIfStale(settings.connection) }
    }

    private func summary(_ report: ContextReport) -> String {
        let used = TokenEstimate.label(report.usage?.prompt ?? report.estimatedTokens)
        let fraction = StatsFormat.percent(report.windowFraction)
        return tr("上次请求约 \(used)，占上下文窗口 \(TokenEstimate.label(report.window)) 的 \(fraction)",
                  "Last request about \(used), \(fraction) of the \(TokenEstimate.label(report.window)) window")
    }

    private func rows(_ report: ContextReport) -> [(label: String, tokens: Int, color: Color)] {
        let scale = report.tokenScale
        let b = report.breakdown
        let items: [(String, Int, Color)] = [
            (tr("写作说明", "Instructions"), b.instructions, Theme.text3),
            (tr("学习档案", "Study notes"), b.memory, Theme.text2),
            (tr("课件", "Deck"), b.courseware, Theme.accent),
            (tr("学习记录", "Study record"), b.record, Theme.text2),
            (tr("历史对话", "Earlier messages"), b.history, Theme.text2),
            (tr("本轮提问", "This question"), b.question, Theme.text),
            (tr("页面截图", "Screenshot"), b.image, Theme.text3),
        ]
        return items.filter { $0.1 > 0 }.map { ($0.0, Int(Double($0.1) * scale), $0.2) }
    }

    @ViewBuilder
    private func cache(_ report: ContextReport) -> some View {
        // 每 30 秒刷新一次，判断缓存是否已过期
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            VStack(alignment: .leading, spacing: 4) {
                Text(cacheLine(report))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text2)
                if report.cacheLikelyExpired(at: timeline.date), let lifetime = report.cacheLifetime {
                    let minutes = Int(lifetime / 60)
                    Text(tr("距上次提问已超过 \(minutes) 分钟，缓存可能已失效，下次提问的课件部分将按全价计费。",
                            "Over \(minutes) min since the last request; the cache may have expired, so the deck will be billed at full price next time."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func cacheLine(_ report: ContextReport) -> String {
        guard let rate = report.cacheHitRate else { return tr("缓存：等待用量数据", "Cache: awaiting usage") }
        var line = tr("缓存命中 ", "Cache hit ") + StatsFormat.percent(rate)
        if let write = report.usage?.cacheWrite, write > 0 {
            line += tr(" · 写入 ", " · wrote ") + TokenEstimate.label(write)
        }
        return line
    }

    @ViewBuilder
    private var recordSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isRecording {
                Text(tr("正在将较早的对话整理为学习记录…", "Condensing earlier messages into a study record…"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text2)
            }
            if let error = chat.compactionError {
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let record {
                Button {
                    withAnimation(Motion.content) { showRecord.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(tr("学习记录：已整理较早的 \(record.messageCount) 条消息", "Study record: \(record.messageCount) earlier messages condensed"))
                        Image(systemName: showRecord ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                }
                .buttonStyle(TextButtonStyle(font: .system(size: 12)))
                if showRecord {
                    ScrollView {
                        Text(record.text)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.text2)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 180)
                }
            }
            // 手动压缩（v2.3）：不等超出预算，把最后一轮之前的对话整理进学习记录
            HStack(spacing: 12) {
                Button(tr("立即压缩", "Compact Now")) { chat.compactNow() }
                    .buttonStyle(TextButtonStyle(font: .system(size: 12)))
                    .disabled(!chat.canCompact)
                    .help(tr("把最后一轮问答之前的对话整理为学习记录，减少每次请求的长度",
                             "Condense everything before the last exchange into the study record to shorten each request"))
                if record != nil {
                    Button(tr("清除记录", "Clear Record")) { chat.clearRecord() }
                        .buttonStyle(TextButtonStyle(font: .system(size: 12)))
                        .disabled(isRecording)
                        .help(tr("之前整理掉的对话重新作为历史发送", "Send the condensed messages as history again"))
                }
            }
        }
    }

    private struct PartRow: View {
        let label: String
        let tokens: Int
        let total: Int
        let color: Color

        var body: some View {
            HStack(spacing: 8) {
                Text(label)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text2)
                    .frame(width: 70, alignment: .leading)
                GeometryReader { proxy in
                    Capsule()
                        .fill(color.opacity(0.75))
                        .frame(width: max(2, proxy.size.width * Double(tokens) / Double(total)))
                        .frame(maxHeight: .infinity)
                }
                .frame(height: 5)
                Text(TokenEstimate.label(tokens))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.text3)
                    .frame(width: 40, alignment: .trailing)
            }
        }
    }
}
