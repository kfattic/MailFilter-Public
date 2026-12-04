import MailFilterCore
import MailFilterEngine
import SwiftUI

enum MainTab: String, CaseIterable, Identifiable {
    case activity = "Activity"
    case subscriptions = "Subscriptions"
    case insights = "AI Insights"
    case rules = "Rules & Accounts"
    case trained = "Trained"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .activity: return "tray.full"
        case .subscriptions: return "envelope.badge.shield.half.filled"
        case .insights: return "chart.line.uptrend.xyaxis"
        case .rules: return "slider.horizontal.3"
        case .trained: return "sparkles"
        }
    }
}

struct MainWindowView: View {
    let engine: Engine
    @Binding var textSize: Double
    @State private var selectedTab: MainTab = .activity
    @Environment(\.uiFontSize) private var fontSize

    var body: some View {
        NavigationSplitView {
            SidebarView(
                engine: engine,
                selectedTab: $selectedTab,
                textSize: $textSize
            )
            .navigationSplitViewColumnWidth(min: 235, ideal: 268, max: 300)
        } detail: {
            VStack(spacing: 0) {
                if let alert = engine.visibleAlert {
                    ActiveAlertBannerView(engine: engine, alert: alert, fontSize: fontSize)
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                }
                Group {
                    switch selectedTab {
                    case .activity:
                        ActivityLogView(engine: engine)
                    case .subscriptions:
                        SubscriptionsView(engine: engine)
                    case .insights:
                        AIInsightsView(engine: engine)
                    case .rules:
                        RulesAccountsView(engine: engine)
                    case .trained:
                        TrainedExamplesView(engine: engine)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            await engine.refreshKnownSenders(requestContactsPrompt: true)
        }
    }
}

struct ActiveAlertBannerView: View {
    let engine: Engine
    let alert: AppAlert
    let fontSize: Double
    @State private var showDetails = false

    private var isCritical: Bool { alert.severity == .critical }
    private var tint: Color { isCritical ? .red : .orange }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("!")
                .font(.system(size: fontSize, weight: .heavy))
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: 3) {
                Text(alert.title)
                    .font(.system(size: fontSize - 0.5, weight: .bold))
                Text(alert.detail)
                    .font(.system(size: fontSize - 2))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if showDetails {
                    Text(alert.technicalDetail)
                        .font(.system(size: fontSize - 3, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if alert.canOpenMail {
                    Button("Open Mail.app") { engine.openMailApp() }
                        .buttonStyle(.borderedProminent)
                        .tint(tint)
                } else if alert.canRetry {
                    Button("Retry Now") { Task { await engine.retryActiveAlert() } }
                        .buttonStyle(.borderedProminent)
                        .tint(tint)
                }
                Button(showDetails ? "Hide" : "Details") { showDetails.toggle() }
                    .buttonStyle(.bordered)
                Button("Log") { engine.openLogFile() }
                    .buttonStyle(.bordered)
                Button {
                    engine.dismissActiveAlert()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.bordered)
                .help("Dismiss until the next new problem")
            }
            .font(.system(size: fontSize - 2, weight: .semibold))
            .fixedSize()
        }
        .padding(12)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(tint.opacity(0.45), lineWidth: 1.5))
    }
}

private struct SidebarView: View {
    let engine: Engine
    @Binding var selectedTab: MainTab
    @Binding var textSize: Double
    @Environment(\.uiFontSize) private var fontSize

    private var statusPillTitle: String {
        if let alert = engine.visibleAlert {
            if alert.id == "mail-not-running" { return "Mail Closed" }
            if alert.severity == .critical { return "Error" }
            if let tag = alert.accountTag { return "\(tag) Busy" }
            return "Issue"
        }
        if engine.paused { return "Paused" }
        if engine.dryRun { return "Training" }
        if engine.pollIntervalSeconds == 0 { return "Auto" }
        return "Active"
    }

    private var statusPillColor: Color {
        if let alert = engine.visibleAlert {
            return alert.severity == .critical ? .red : .orange
        }
        if engine.paused { return .yellow }
        if engine.dryRun { return .orange }
        return .green
    }

    private var showStatusLine: Bool {
        engine.isScanning || engine.isMovingQueued
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Text("MailFilter")
                    .font(.system(size: fontSize + 5, weight: .bold))
                    .lineLimit(1)

                Spacer()

                Button {
                    engine.togglePaused()
                } label: {
                    HStack(spacing: 5) {
                        if engine.visibleAlert != nil {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: fontSize - 4))
                        } else {
                            Circle()
                                .fill(statusPillColor)
                                .frame(width: 7, height: 7)
                        }
                        Text(statusPillTitle)
                            .font(.system(size: fontSize - 3, weight: .semibold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(statusPillColor.opacity(0.15), in: Capsule())
                    .overlay(Capsule().stroke(engine.visibleAlert != nil ? statusPillColor.opacity(0.5) : Color.clear, lineWidth: 1))
                    .foregroundStyle(statusPillColor == .yellow ? Color.orange : statusPillColor)
                }
                .buttonStyle(.plain)
                .help(engine.paused ? "Click to resume automatic filtering" : "Click to pause automatic filtering")
            }

            CombinedStatsCard(engine: engine, fontSize: fontSize)

            if showStatusLine {
                Text(engine.statusLine)
                    .font(.system(size: fontSize - 2.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            VStack(spacing: 3) {
                ForEach(MainTab.allCases) { tab in
                    SidebarNavButton(
                        tab: tab,
                        isSelected: selectedTab == tab,
                        badgeText: badgeText(for: tab),
                        badgeTint: tab == .insights ? Color.green : nil,
                        fontSize: fontSize
                    ) {
                        selectedTab = tab
                    }
                }
            }

            Spacer()

            VStack(spacing: 8) {
                if engine.pendingFlaggedCount > 0 {
                    Button {
                        Task { await engine.applyAndTrainFlagged() }
                    } label: {
                        Text(engine.isMovingQueued
                            ? "Moving to \(engine.pendingTargetFoldersSummary)…"
                            : (engine.dryRun
                                ? "Move Flagged (\(engine.pendingFlaggedCount))"
                                : "Move Now (\(engine.pendingFlaggedCount))"))
                            .font(.system(size: fontSize - 1.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(engine.isScanning || engine.isMovingQueued)
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await engine.scanNow(manual: true) }
                    } label: {
                        HStack(spacing: 5) {
                            if engine.isScanning {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text(engine.isScanning ? "Scanning" : "Scan")
                        }
                        .font(.system(size: fontSize - 1.5, weight: .semibold))
                        .foregroundStyle(engine.isScanning ? Color.secondary : Color.accentColor)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(engine.isScanning || engine.isMovingQueued)

                    Button {
                        engine.togglePaused()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: engine.paused ? "play.fill" : "pause.fill")
                            Text(engine.paused ? "Resume" : "Pause")
                        }
                        .font(.system(size: fontSize - 1.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text("Text:")
                        .font(.system(size: fontSize - 2.5))
                        .foregroundStyle(.secondary)
                    Button("A-") {
                        textSize = max(13.0, textSize - 1.0)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Text("\(Int(textSize))pt")
                        .font(.system(size: fontSize - 2.5, weight: .medium))
                        .monospacedDigit()

                    Button("A+") {
                        textSize = min(22.0, textSize + 1.0)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    Menu {
                        Button("Rescan Recent Inbox") {
                            Task { await engine.rescanRecent() }
                        }
                        .disabled(engine.isScanning || engine.isMovingQueued)

                        Toggle("Training Mode (Dry Run)", isOn: Binding(
                            get: { engine.dryRun },
                            set: { engine.setDryRun($0) }
                        ))

                        Divider()

                        Button("Open Login Items…") {
                            engine.openLoginItemsSettings()
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuIndicator(.hidden)
                    .controlSize(.small)
                    .help("Rescan, Training Mode, and Login Items")
                }

                HStack(spacing: 12) {
                    Button("Check for Updates…") {
                        Updates.shared.checkManually()
                    }
                    .font(.system(size: fontSize - 2.5))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)

                    Button("View Log…") {
                        engine.openLogFile()
                    }
                    .font(.system(size: fontSize - 2.5))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }

                // 1.5.19: current version, right under Check for Updates.
                Text(AppVersion.label)
                    .font(.system(size: fontSize - 3))
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)

                HStack(spacing: 5) {
                    Circle()
                        .fill(engine.aiAvailable ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(engine.ollamaFallbackEnabled
                         ? "\(engine.aiStatusLabel) · Local Ollama (\(engine.ollamaModel))"
                         : "\(engine.aiStatusLabel) · 0 cloud calls")
                        .font(.system(size: fontSize - 3))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(14)
    }

    private func badgeText(for tab: MainTab) -> String? {
        switch tab {
        case .activity: return engine.decisions.count > 0 ? "\(engine.decisions.count)" : nil
        case .subscriptions: return engine.activeSubscriptionsCount > 0 ? "\(engine.activeSubscriptionsCount)" : nil
        case .insights: return engine.aiTotalEvaluated > 0 ? "\(engine.aiAgreementPercent)%" : nil
        case .rules:
            let c = engine.rules.filter(\.enabled).count
            return c > 0 ? "\(c)" : nil
        case .trained: return engine.trainedExamples.count > 0 ? "\(engine.trainedExamples.count)" : nil
        }
    }
}

private struct CombinedStatsCard: View {
    let engine: Engine
    let fontSize: Double

    private let palette: [Color] = [.accentColor, .indigo, .teal, .purple]

    private var filteredToday: Int { engine.todayFilteredDecisions.count }
    private var totalToday: Int { engine.todayTotalCount }
    private var accountStats: [AccountStat] { Array(engine.todayFilteredByAccount.prefix(3)) }

    private func ringSpan(at index: Int) -> (start: CGFloat, end: CGFloat) {
        guard totalToday > 0 else { return (0, 0) }
        var start: CGFloat = 0
        for i in 0..<index {
            start += CGFloat(accountStats[i].count) / CGFloat(totalToday)
        }
        let frac = CGFloat(accountStats[index].count) / CGFloat(totalToday)
        return (start, min(1.0, start + frac))
    }

    private var filteredPercent: Int {
        guard totalToday > 0 else { return 0 }
        return Int((Double(filteredToday) / Double(totalToday) * 100.0).rounded())
    }

    private var maxDayCount: Int {
        max(1, engine.weekDailyStats.map(\.count).max() ?? 1)
    }

    private var ringSubLabel: String {
        if engine.isMovingQueued { return "moving" }
        let queuedToday = engine.todayFilteredDecisions.filter(\.isActivelyQueued).count
        if queuedToday > 0 {
            return engine.dryRun ? "flagged" : "queued"
        }
        return "filtered"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.09), lineWidth: 7.5)

                    ForEach(Array(accountStats.enumerated()), id: \.element.id) { idx, stat in
                        if stat.count > 0 {
                            let span = ringSpan(at: idx)
                            Circle()
                                .trim(from: span.start, to: span.end)
                                .stroke(palette[idx % palette.count], style: StrokeStyle(lineWidth: 7.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                    }

                    VStack(spacing: 1) {
                        Text("\(filteredToday)")
                            .font(.system(size: fontSize + 4, weight: .bold))
                            .monospacedDigit()
                            .lineLimit(1)
                        Text(ringSubLabel)
                            .font(.system(size: max(10, fontSize - 5), weight: .semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                }
                .frame(width: 86, height: 86)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Filtered Today")
                        .font(.system(size: fontSize - 1.5, weight: .semibold))
                        .lineLimit(1)

                    Text(totalToday > 0 ? "\(filteredPercent)% of \(totalToday) checked" : "0 checked today")
                        .font(.system(size: fontSize - 3.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)

                    if !accountStats.isEmpty {
                        HStack(spacing: 8) {
                            ForEach(Array(accountStats.enumerated()), id: \.element.id) { idx, stat in
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(palette[idx % palette.count])
                                        .frame(width: 6.5, height: 6.5)
                                    Text("\(stat.tag) \(stat.count)")
                                        .font(.system(size: fontSize - 3.5, weight: .semibold))
                                        .monospacedDigit()
                                }
                                .fixedSize()
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()
                .padding(.vertical, 9)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Filtered This Week")
                        .font(.system(size: fontSize - 3, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(engine.weekFilteredTotal)")
                        .font(.system(size: fontSize - 1, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                        .monospacedDigit()
                }

                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(engine.weekDailyStats) { day in
                        VStack(spacing: 4) {
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(day.isToday ? Color.accentColor : Color.primary.opacity(0.16))
                                .frame(height: barHeight(for: day.count))
                            Text(day.label)
                                .font(.system(size: max(9, fontSize - 5.5), weight: day.isToday ? .bold : .semibold))
                                .foregroundStyle(day.isToday ? Color.accentColor : .secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 54)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
        .overlay(
            RoundedRectangle(cornerRadius: 13)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func barHeight(for count: Int) -> CGFloat {
        guard count > 0 else { return 4 }
        let ratio = CGFloat(count) / CGFloat(maxDayCount)
        return max(6, 36 * ratio)
    }
}

private struct SidebarNavButton: View {
    let tab: MainTab
    let isSelected: Bool
    let badgeText: String?
    let badgeTint: Color?
    let fontSize: Double
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: tab.systemImage)
                    .frame(width: 18)
                Text(tab.rawValue)
                Spacer()
                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: fontSize - 3, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            isSelected
                                ? Color.white.opacity(0.25)
                                : (badgeTint?.opacity(0.15) ?? Color.primary.opacity(0.08)),
                            in: Capsule()
                        )
                        .foregroundStyle(
                            isSelected ? Color.white : (badgeTint ?? Color.primary)
                        )
                }
            }
            .font(.system(size: fontSize, weight: isSelected ? .semibold : .regular))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(isSelected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

struct TrainedExamplesView: View {
    let engine: Engine
    @Environment(\.uiFontSize) private var fontSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Trained Examples (\(engine.trainedExamples.count))")
                    .font(.system(size: fontSize + 4, weight: .bold))
                Spacer()
            }
            .padding([.horizontal, .top], 20)

            if !engine.alwaysFilterSenders.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Always Filter Senders (\(engine.alwaysFilterSenders.count))")
                        .font(.system(size: fontSize - 1, weight: .semibold))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(engine.alwaysFilterSenders, id: \.self) { sender in
                                HStack(spacing: 6) {
                                    Text(sender).font(.system(size: fontSize - 2))
                                    Button {
                                        engine.removeAlwaysFilterSender(sender)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.orange.opacity(0.12), in: Capsule())
                            }
                        }
                    }
                    Text("Receipts, codes, tracking and replies from these senders still go to Apple Intelligence.")
                        .font(.system(size: fontSize - 3))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
            }

            if engine.trainedExamples.isEmpty {
                ContentUnavailableView(
                    "No Trained Examples Yet",
                    systemImage: "brain",
                    description: Text("Click Keep & Allow or Filter on any message in Activity to teach MailFilter.")
                )
            } else {
                List {
                    ForEach(engine.trainedExamples) { ex in
                        HStack(spacing: 12) {
                            Text(ex.verdict == .keep ? "KEEP" : "FILTER")
                                .font(.system(size: fontSize - 3, weight: .bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(ex.verdict == .keep ? Color.green.opacity(0.15) : Color.orange.opacity(0.15), in: Capsule())
                                .foregroundStyle(ex.verdict == .keep ? Color.green : Color.orange)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(ex.sender)
                                    .font(.system(size: fontSize, weight: .semibold))
                                Text(ex.subject)
                                    .font(.system(size: fontSize - 1.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                engine.removeTrainedExample(ex.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listStyle(.inset)
            }
        }
    }
}

struct AccountTagPill: View {
    let tag: String
    @Environment(\.uiFontSize) private var fontSize

    private var tint: Color {
        let h = abs(tag.lowercased().hashValue) % 3
        switch h {
        case 0: return .blue
        case 1: return .indigo
        default: return .teal
        }
    }

    var body: some View {
        Text(tag)
            .font(.system(size: fontSize - 2.5, weight: .semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(tint.opacity(0.12), in: Capsule())
            .foregroundStyle(tint)
    }
}
