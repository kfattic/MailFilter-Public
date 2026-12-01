import MailFilterCore
import MailFilterEngine
import SwiftUI

struct AIInsightsView: View {
    let engine: Engine
    @Environment(\.uiFontSize) private var fontSize

    private var totalClassifiedWeek: Int {
        max(1, engine.ruleDecisionCount + engine.aiDecisionCount + engine.aiNoteDecisionCount)
    }

    private func percentString(_ part: Int) -> String {
        guard (engine.ruleDecisionCount + engine.aiDecisionCount + engine.aiNoteDecisionCount) > 0 else { return "0%" }
        let pct = Int((Double(part) / Double(totalClassifiedWeek) * 100.0).rounded())
        return "\(pct)%"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("AI Insights & Learning Proof")
                            .font(.system(size: fontSize + 4, weight: .bold))
                        Text("Separates deterministic sender rules from genuine on-device Apple Intelligence decisions.")
                            .font(.system(size: fontSize - 2))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(engine.ollamaFallbackEnabled ? "On-Device + Local Ollama" : "On-Device · 100% Private")
                        .font(.system(size: fontSize - 2.5, weight: .semibold))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background((engine.ollamaFallbackEnabled ? Color.teal : Color.green).opacity(0.14), in: Capsule())
                        .foregroundStyle(engine.ollamaFallbackEnabled ? Color.teal : Color.green)
                        .fixedSize()
                }
                .padding(16)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))

                // Card 1: Rules vs Apple Intelligence Split
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("1. How Decisions Were Made (Last 7 Days)")
                            .font(.system(size: fontSize, weight: .bold))
                        Spacer()
                        Text("Rules handle repeat mail · AI judges unknowns")
                            .font(.system(size: fontSize - 2.5))
                            .foregroundStyle(.secondary)
                    }

                    GeometryReader { geo in
                        let w = max(1, geo.size.width)
                        let rW = CGFloat(engine.ruleDecisionCount) / CGFloat(totalClassifiedWeek) * w
                        let aW = CGFloat(engine.aiDecisionCount) / CGFloat(totalClassifiedWeek) * w
                        let nW = max(0, w - rW - aW)
                        HStack(spacing: 0) {
                            if engine.ruleDecisionCount > 0 {
                                Rectangle().fill(Color.secondary.opacity(0.65)).frame(width: rW)
                            }
                            if engine.aiDecisionCount > 0 {
                                Rectangle().fill(Color.cyan).frame(width: aW)
                            }
                            if engine.aiNoteDecisionCount > 0 {
                                Rectangle().fill(Color.purple).frame(width: nW)
                            }
                            if engine.ruleDecisionCount + engine.aiDecisionCount + engine.aiNoteDecisionCount == 0 {
                                Rectangle().fill(Color.primary.opacity(0.08))
                            }
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 16)

                    HStack(spacing: 10) {
                        BreakdownBox(
                            color: Color.secondary.opacity(0.75),
                            title: "\(percentString(engine.ruleDecisionCount)) Exact Rules (\(engine.ruleDecisionCount))",
                            subtitle: "0ms deterministic Keep / Filter matches on known senders.",
                            fontSize: fontSize
                        )
                        BreakdownBox(
                            color: Color.cyan,
                            title: "\(percentString(engine.aiDecisionCount)) Apple Intelligence (\(engine.aiDecisionCount))",
                            subtitle: engine.avgAILatencyMs > 0
                                ? "~\(engine.avgAILatencyMs)ms avg · Unseen senders judged fresh."
                                : "Unseen senders judged fresh with similar examples.",
                            fontSize: fontSize
                        )
                        BreakdownBox(
                            color: Color.purple,
                            title: "\(percentString(engine.aiNoteDecisionCount)) AI + Smart Notes (\(engine.aiNoteDecisionCount))",
                            subtitle: "Nuanced senders (Smart Notes & Nuanced Domains) reading Subject + Body.",
                            fontSize: fontSize
                        )
                    }
                }
                .padding(16)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))

                // Card 2: Unseen-Sender AI Agreement Trend
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("2. Is Apple Intelligence Getting Smarter on New Senders?")
                                .font(.system(size: fontSize, weight: .bold))
                            Text("Agreement rate on AI-only calls (excludes exact repeat-sender rules)")
                                .font(.system(size: fontSize - 2.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(engine.aiTotalEvaluated > 0 ? "\(engine.aiAgreementPercent)%" : "—")
                                .font(.system(size: fontSize + 8, weight: .bold))
                                .foregroundStyle(Color.green)
                                .monospacedDigit()
                            Text(engine.aiTotalEvaluated > 0 ? "\(engine.aiOverrideCount) overrides / \(engine.aiTotalEvaluated) AI calls" : "No AI calls recorded yet")
                                .font(.system(size: fontSize - 3))
                                .foregroundStyle(.secondary)
                        }
                    }

                    AccuracyTrendChart(stats: engine.aiDailyAgreementTrend, fontSize: fontSize)
                        .frame(height: 120)
                        .padding(10)
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.06), lineWidth: 1))

                    Text("Prompt Context Upgrade: Instead of pasting only the 10 newest examples into Apple Intelligence, MailFilter now retrieves the 10 most similar examples across your \(engine.trainedExamples.count) trained items using sender domain and subject overlap.")
                        .font(.system(size: fontSize - 2))
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))

                // Card 3: Active Teach Why Smart Notes
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("3. Active “Teach Why” Smart Notes (\(engine.senderNotes.count))")
                            .font(.system(size: fontSize, weight: .bold))
                        Spacer()
                        Text("Edit any sender via Why? / Teach Why in Activity")
                            .font(.system(size: fontSize - 2.5))
                            .foregroundStyle(.secondary)
                    }

                    ForEach(engine.senderNotes) { note in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(note.displayName.isEmpty ? note.sender : "\(note.displayName) (\(note.sender))")
                                    .font(.system(size: fontSize - 1, weight: .semibold))
                                Text(note.note)
                                    .font(.system(size: fontSize - 2))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                engine.removeSenderNote(note.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if engine.senderNotes.isEmpty && engine.nuancedDomains.isEmpty {
                        Text("No custom Smart Notes or Nuanced Domains yet. Click Why? on any email or add Nuanced Domains under Rules & Accounts.")
                            .font(.system(size: fontSize - 2))
                            .foregroundStyle(.secondary)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if !engine.nuancedDomains.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(engine.nuancedDomains.joined(separator: ", "))
                                    .font(.system(size: fontSize - 1, weight: .semibold))
                                Text("Nuanced Domains")
                                    .font(.system(size: fontSize - 3, weight: .semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.purple.opacity(0.14), in: Capsule())
                                    .foregroundStyle(Color.purple)
                            }
                            Text("Never blanket-filtered; always inspects Subject + Body and keeps direct requests or replies.")
                                .font(.system(size: fontSize - 2))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(16)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct BreakdownBox: View {
    let color: Color
    let title: String
    let subtitle: String
    let fontSize: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title)
                    .font(.system(size: fontSize - 2, weight: .bold))
                    .lineLimit(1)
            }
            Text(subtitle)
                .font(.system(size: fontSize - 2.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.06), lineWidth: 1))
    }
}

private struct AccuracyTrendChart: View {
    let stats: [DailyAccuracyStat]
    let fontSize: Double

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let active = stats.filter { $0.totalAI > 0 }
                if active.isEmpty {
                    Text("Collecting new-sender AI evaluations…")
                        .font(.system(size: fontSize - 2))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let w = max(1, geo.size.width - 24)
                    let h = max(1, geo.size.height - 16)
                    let pts: [CGPoint] = active.enumerated().map { idx, item in
                        let x = active.count == 1 ? w / 2 : 12 + (CGFloat(idx) / CGFloat(active.count - 1)) * w
                        let norm = CGFloat(max(50, min(100, item.percent)) - 50) / 50.0
                        let y = 8 + (1.0 - norm) * h
                        return CGPoint(x: x, y: y)
                    }
                    ZStack {
                        Path { path in
                            for frac in [0.0, 0.5, 1.0] {
                                let y = 8 + frac * h
                                path.move(to: CGPoint(x: 12, y: y))
                                path.addLine(to: CGPoint(x: 12 + w, y: y))
                            }
                        }
                        .stroke(Color.primary.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                        if pts.count >= 2 {
                            Path { path in
                                path.move(to: CGPoint(x: pts[0].x, y: 8 + h))
                                for pt in pts { path.addLine(to: pt) }
                                path.addLine(to: CGPoint(x: pts.last!.x, y: 8 + h))
                                path.closeSubpath()
                            }
                            .fill(Color.green.opacity(0.14))

                            Path { path in
                                path.move(to: pts[0])
                                for pt in pts.dropFirst() { path.addLine(to: pt) }
                            }
                            .stroke(Color.green, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        }

                        ForEach(Array(pts.enumerated()), id: \.offset) { _, pt in
                            Circle()
                                .fill(Color.green)
                                .frame(width: 8, height: 8)
                                .position(pt)
                        }
                    }
                }
            }

            HStack {
                ForEach(stats) { item in
                    VStack(spacing: 1) {
                        Text(item.totalAI > 0 ? "\(item.percent)%" : "—")
                            .font(.system(size: max(9, fontSize - 4.5), weight: .semibold))
                            .foregroundStyle(item.totalAI > 0 ? Color.green : .secondary)
                            .monospacedDigit()
                        Text(item.label)
                            .font(.system(size: max(9, fontSize - 5)))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}
