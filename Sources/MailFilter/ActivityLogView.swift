import MailFilterCore
import MailFilterEngine
import SwiftUI

private struct DayGroup: Identifiable {
    let id: Date
    let title: String
    let subtitle: String
    let rows: [FilterDecision]

    var keptCount: Int { rows.filter { !$0.status.isFilteredOrWouldMove && $0.status != .error }.count }
    var queuedCount: Int { rows.filter(\.isActivelyQueued).count }
    var movedCount: Int { rows.filter { $0.status == .moved }.count }
}

struct ActivityLogView: View {
    let engine: Engine

    @State private var accountFilter = "All"
    @State private var searchText = ""
    @State private var confirmRescueAll = false
    @State private var selectedDecisionID: UUID?
    @Environment(\.uiFontSize) private var fontSize

    private var accountTags: [String] {
        var tags: [String] = []
        for acct in engine.accounts where !tags.contains(acct.shortTag) {
            tags.append(acct.shortTag)
        }
        for d in engine.decisions where !d.accountTag.isEmpty && !tags.contains(d.accountTag) {
            tags.append(d.accountTag)
        }
        return tags
    }

    private func count(forTag tag: String) -> Int {
        engine.decisions.filter { $0.accountTag.caseInsensitiveCompare(tag) == .orderedSame }.count
    }

    private var filteredDecisions: [FilterDecision] {
        engine.decisions.filter { item in
            let matchesAccount = accountFilter == "All" || item.accountTag.caseInsensitiveCompare(accountFilter) == .orderedSame
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matchesSearch = q.isEmpty
                || item.senderName.lowercased().contains(q)
                || item.senderEmail.lowercased().contains(q)
                || item.subject.lowercased().contains(q)
                || item.reason.lowercased().contains(q)
            return matchesAccount && matchesSearch
        }
        .sorted { $0.receivedAt > $1.receivedAt }
    }

    private var groupedDays: [DayGroup] {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        let weekCutoff = cal.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart

        var buckets: [Date: [FilterDecision]] = [:]
        for item in filteredDecisions {
            let day = cal.startOfDay(for: item.receivedAt)
            buckets[day, default: []].append(item)
        }

        return buckets.keys.sorted(by: >).map { day in
            let rows = (buckets[day] ?? []).sorted { $0.receivedAt > $1.receivedAt }
            if cal.isDateInToday(day) {
                return DayGroup(
                    id: day,
                    title: "Today",
                    subtitle: day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()),
                    rows: rows
                )
            } else if cal.isDateInYesterday(day) {
                return DayGroup(
                    id: day,
                    title: "Yesterday",
                    subtitle: day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()),
                    rows: rows
                )
            } else if day >= weekCutoff {
                return DayGroup(
                    id: day,
                    title: day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()),
                    subtitle: "",
                    rows: rows
                )
            } else {
                return DayGroup(
                    id: day,
                    title: day.formatted(.dateTime.month(.abbreviated).day().year()),
                    subtitle: "",
                    rows: rows
                )
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Picker("Account", selection: $accountFilter) {
                    Text("All (\(engine.decisions.count))").tag("All")
                    ForEach(accountTags, id: \.self) { tag in
                        Text("\(tag) (\(count(forTag: tag)))").tag(tag)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(minWidth: 190, maxWidth: 320)

                Spacer()

                TextField("Filter messages…", text: $searchText)
                    .font(.system(size: fontSize))
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 130, maxWidth: 250)
            }
            .padding(16)
            .background(Color(nsColor: .controlBackgroundColor))

            if engine.pendingFlaggedCount > 0 {
                HStack(spacing: 10) {
                    Image(systemName: engine.isMovingQueued ? "arrow.triangle.2.circlepath" : (engine.dryRun ? "info.circle.fill" : "clock.fill"))
                        .foregroundStyle(engine.dryRun ? Color.orange : Color.accentColor)
                    Text(
                        engine.isMovingQueued
                            ? "Moving \(engine.pendingFlaggedCount) messages to \(engine.pendingTargetFoldersSummary)…"
                            : (engine.dryRun
                                ? "\(engine.pendingFlaggedCount) flagged messages ready to move to \(engine.pendingTargetFoldersSummary) (Training Mode)."
                                : (engine.autoRetryCandidates().isEmpty
                                    ? "\(engine.pendingFlaggedCount) messages waiting for \(engine.pendingTargetFoldersSummary) · Click Move Now or Clear"
                                    : "\(engine.pendingFlaggedCount) messages queued to move to \(engine.pendingTargetFoldersSummary) · Retrying automatically"))
                    )
                    .font(.system(size: fontSize - 1, weight: .medium))
                    Spacer()
                    if !engine.dryRun {
                        Button("Clear") {
                            engine.clearPendingQueue()
                        }
                        .font(.system(size: fontSize - 1))
                        .buttonStyle(.bordered)
                        .disabled(engine.isScanning || engine.isMovingQueued)
                    }
                    Button(engine.dryRun ? "Move Flagged (\(engine.pendingFlaggedCount))" : "Move Now (\(engine.pendingFlaggedCount))") {
                        Task { await engine.applyAndTrainFlagged() }
                    }
                    .font(.system(size: fontSize - 1, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .disabled(engine.isScanning || engine.isMovingQueued)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(engine.dryRun ? Color.orange.opacity(0.1) : Color.accentColor.opacity(0.08))
            } else if engine.dryRun {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                    Text("Training Mode (Dry Run) is ON — flagged messages stay in your Inbox until you switch to Auto.")
                        .font(.system(size: fontSize - 1, weight: .medium))
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.orange.opacity(0.1))
            }

            if !engine.junkFindings.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "lifepreserver.fill")
                        .foregroundStyle(.green)
                    Text(junkBannerText)
                        .font(.system(size: fontSize - 1, weight: .medium))
                    Spacer()
                    Button("Leave All") { engine.leaveAllInJunk() }
                        .font(.system(size: fontSize - 1))
                        .buttonStyle(.bordered)
                    Button("Rescue All (\(engine.junkFindings.count))") {
                        confirmRescueAll = true
                    }
                    .font(.system(size: fontSize - 1, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    // 1.5.20: Rescue All moves mail to the Inbox and trains Keep, so ask first.
                    .confirmationDialog(
                        "Move \(engine.junkFindings.count) emails from Junk to your Inbox?",
                        isPresented: $confirmRescueAll
                    ) {
                        Button("Rescue \(engine.junkFindings.count) to Inbox") {
                            Task { await engine.rescueAllFromJunk() }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(rescueAllSummary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.green.opacity(0.09))
            }

            Divider()

            if filteredDecisions.isEmpty && engine.junkFindings.isEmpty {
                ContentUnavailableView(
                    "No Messages Scored Yet",
                    systemImage: "tray",
                    description: Text("Click Scan in the sidebar to check recent Inbox emails.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if !engine.junkFindings.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Found in Junk")
                                    .font(.system(size: fontSize, weight: .bold))
                                ForEach(engine.junkFindings) { finding in
                                    JunkFindingRow(engine: engine, finding: finding, fontSize: fontSize)
                                }
                            }
                        }
                        ForEach(groupedDays) { group in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(group.title)
                                        .font(.system(size: fontSize, weight: .bold))
                                    if !group.subtitle.isEmpty {
                                        Text(group.subtitle)
                                            .font(.system(size: fontSize - 2))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    DayCountChips(group: group, dryRun: engine.dryRun, fontSize: fontSize)
                                }
                                .padding(.horizontal, 4)

                                VStack(spacing: 0) {
                                    ForEach(Array(group.rows.enumerated()), id: \.element.id) { idx, decision in
                                        VStack(spacing: 0) {
                                            ActivityRow(
                                                decision: decision,
                                                dryRun: engine.dryRun,
                                                isMoving: engine.isMovingQueued,
                                                hasSmartNote: engine.senderNote(for: decision.senderEmail) != nil,
                                                isInspectorOpen: selectedDecisionID == decision.id,
                                                fontSize: fontSize,
                                                onToggleInspector: {
                                                    selectedDecisionID = (selectedDecisionID == decision.id) ? nil : decision.id
                                                },
                                                onKeep: { Task { await engine.keepInInbox(decision, alsoAllowSender: true) } },
                                                onFilter: { Task { await engine.filterNow(decision) } },
                                                onOpen: { Task { await engine.openInMail(decision) } }
                                            )
                                            .padding(.horizontal, 15)
                                            .padding(.vertical, 11)

                                            if selectedDecisionID == decision.id {
                                                Divider()
                                                DecisionInspectorDrawer(
                                                    engine: engine,
                                                    decision: decision,
                                                    fontSize: fontSize,
                                                    onClose: { selectedDecisionID = nil }
                                                )
                                                .padding(14)
                                                .background(Color(nsColor: .windowBackgroundColor).opacity(0.65))
                                            }
                                        }
                                        if idx < group.rows.count - 1 {
                                            Divider()
                                        }
                                    }
                                }
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                                )
                            }
                        }
                    }
                    .padding(16)
                }
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private extension ActivityLogView {
    /// 1.5.20: body of the Rescue All confirmation.
    var rescueAllSummary: String {
        let shown: [String] = engine.junkFindings.prefix(6).map { finding in
            let who: String = finding.senderName.isEmpty ? finding.senderEmail : finding.senderName
            return "• " + who + ": " + finding.subject
        }
        var text: String = shown.joined(separator: "\n")
        let extra: Int = engine.junkFindings.count - 6
        if extra > 0 { text += "\n…and \(extra) more" }
        return text + "\n\nEach one also counts as a Keep for that sender."
    }

    var junkBannerText: String {
        let n = engine.junkFindings.count
        var text = "\(n) wanted email\(n == 1 ? "" : "s") found in Junk"
        var extras: [String] = []
        if let since = engine.junkCheckedSince {
            extras.append("checked since \(since.formatted(date: .abbreviated, time: .shortened))")
        }
        if engine.junkLeftAloneCount > 0 {
            extras.append("\(engine.junkLeftAloneCount) junk emails left alone")
        }
        if !extras.isEmpty { text += " (" + extras.joined(separator: " · ") + ")" }
        return text
    }
}

/// 1.5.15: one wanted email found in the server's Junk folder.
private struct JunkFindingRow: View {
    // 1.5.17: passed in explicitly — Engine is not in the SwiftUI environment (1.5.15 crash).
    let engine: Engine
    let finding: FilterDecision
    let fontSize: Double
    @State private var working = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Found in Junk")
                .font(.system(size: fontSize - 3, weight: .bold))
                .foregroundStyle(.green)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.green.opacity(0.15)))
                .frame(width: 112)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(finding.senderName.isEmpty ? finding.senderEmail : finding.senderName) · \(finding.subject)")
                    .font(.system(size: fontSize - 1, weight: .semibold))
                    .lineLimit(1)
                Text("\(finding.senderEmail) · \(finding.accountTag) \(finding.destinationFolder) · \(finding.receivedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: fontSize - 2))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("\(finding.reason) (\(finding.engineUsed ?? "AI") · \(finding.confidence)%)")
                    .font(.system(size: fontSize - 2))
                    .lineLimit(2)
            }
            Spacer()
            Button("Leave in Junk") { engine.leaveInJunk(finding) }
                .font(.system(size: fontSize - 2))
                .buttonStyle(.bordered)
                .disabled(working)
            Button(working ? "Rescuing…" : "Rescue to Inbox") {
                working = true
                Task {
                    await engine.rescueFromJunk(finding)
                    working = false
                }
            }
            .font(.system(size: fontSize - 2, weight: .semibold))
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(working)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.green.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.green.opacity(0.45)))
    }
}

private struct DayCountChips: View {
    let group: DayGroup
    let dryRun: Bool
    let fontSize: Double

    var body: some View {
        HStack(spacing: 6) {
            if group.keptCount > 0 {
                Text("\(group.keptCount) kept")
                    .font(.system(size: fontSize - 3, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 1))
                    .foregroundStyle(.secondary)
            }
            if group.queuedCount > 0 {
                Text("\(group.queuedCount) \(dryRun ? "flagged" : "queued")")
                    .font(.system(size: fontSize - 3, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.16), in: Capsule())
                    .foregroundStyle(Color.orange)
            }
            if group.movedCount > 0 {
                Text("\(group.movedCount) moved")
                    .font(.system(size: fontSize - 3, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.blue.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.blue)
            }
        }
    }
}

private struct ActivityRow: View {
    let decision: FilterDecision
    let dryRun: Bool
    let isMoving: Bool
    let hasSmartNote: Bool
    let isInspectorOpen: Bool
    let fontSize: Double
    let onToggleInspector: () -> Void
    let onKeep: () -> Void
    let onFilter: () -> Void
    let onOpen: () -> Void

    private var actionVerb: String {
        switch decision.status {
        case .wouldMove, .error:
            if decision.notFoundInInbox == true { return "No longer in Inbox" }
            if isMoving { return "Moving to \(decision.destinationFolder) now…" }
            return dryRun ? "Would move to \(decision.destinationFolder)" : "Waiting to move to \(decision.destinationFolder)"
        case .moved:
            return "Moved to \(decision.destinationFolder)"
        case .kept, .undone:
            return "Kept in Inbox"
        }
    }

    private var sourcePillLabel: String {
        let eng = (decision.engineUsed ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if eng == "AI + Note" || hasSmartNote {
            return decision.latencyMs.map { "AI + Note · \($0)ms" } ?? "AI + Note"
        }
        if eng.lowercased().contains("apple") || eng.lowercased().contains("ollama") {
            return decision.latencyMs.map { "AI · \($0)ms" } ?? "AI"
        }
        if eng.isEmpty {
            return decision.confidence == 100 ? "Rule · 0ms" : "AI"
        }
        return "Rule · 0ms"
    }

    private var sourcePillColor: Color {
        let label = sourcePillLabel
        if label.hasPrefix("AI + Note") { return .purple }
        if label.hasPrefix("AI") { return .cyan }
        return .secondary
    }

    private var showCheckedLag: Bool {
        decision.processedAt.timeIntervalSince(decision.receivedAt) > 120
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    StatusBadge(
                        status: decision.status,
                        dryRun: dryRun,
                        isMoving: isMoving,
                        notFoundInInbox: decision.notFoundInInbox == true,
                        fontSize: fontSize
                    )
                    AccountTagPill(tag: decision.accountTag)

                    Button(action: onToggleInspector) {
                        Text(sourcePillLabel)
                            .font(.system(size: fontSize - 3, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(sourcePillColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(sourcePillColor)
                    }
                    .buttonStyle(.plain)
                    .help("Inspect why MailFilter made this decision or add a Smart Sender Note")

                    Text(decision.senderName)
                        .font(.system(size: fontSize, weight: .semibold))
                        .lineLimit(1)
                }

                Text(decision.subject)
                    .font(.system(size: fontSize, weight: .medium))
                    .lineLimit(2)

                Text("\(actionVerb) · \(decision.reason) (\(decision.confidence)%)")
                    .font(.system(size: fontSize - 1.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 4) {
                Text(decision.receivedAt, format: .dateTime.hour().minute())
                    .font(.system(size: fontSize - 2))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                if showCheckedLag {
                    Text("checked \(decision.processedAt.formatted(.dateTime.hour().minute()))")
                        .font(.system(size: max(10, fontSize - 4)))
                        .foregroundStyle(.orange)
                        .monospacedDigit()
                }

                HStack(spacing: 6) {
                    Button(hasSmartNote ? "AI Note ✓" : "Train", action: onToggleInspector)
                        .font(.system(size: fontSize - 1.5))
                        .buttonStyle(.bordered)
                        .tint(isInspectorOpen ? Color.accentColor : (hasSmartNote ? Color.purple : nil))

                    if decision.status.isFilteredOrWouldMove || decision.status == .error {
                        Button("Keep & Allow", action: onKeep)
                            .font(.system(size: fontSize - 1.5))
                            .buttonStyle(.bordered)
                    } else {
                        Button("Filter", action: onFilter)
                            .font(.system(size: fontSize - 1.5))
                            .buttonStyle(.bordered)
                    }
                    Button("Open", action: onOpen)
                        .font(.system(size: fontSize - 1.5))
                        .buttonStyle(.bordered)
                }
            }
        }
        .background(decision.isActivelyQueued && !dryRun ? Color.orange.opacity(0.03) : Color.clear)
    }
}

private struct DecisionInspectorDrawer: View {
    let engine: Engine
    let decision: FilterDecision
    let fontSize: Double
    let onClose: () -> Void

    @State private var mode: SenderBehaviorMode = .smartNote
    @State private var noteDraft: String = ""
    @State private var retentionDays: Int = 0
    /// 1.5.19: shown after a save; the mode loaded from the engine (so loading never triggers a save).
    @State private var savedText: String?
    @State private var loadedMode: SenderBehaviorMode?
    /// 1.5.22 (mockup C): picking Always Filter asks first; Cancel puts the menu back.
    @State private var confirmAlwaysFilter = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Why “\(decision.senderName)” was \(decision.status.displayLabel(dryRun: engine.dryRun, isMoving: engine.isMovingQueued))")
                        .font(.system(size: fontSize - 0.5, weight: .bold))
                    Text("\(decision.senderEmail.isEmpty ? decision.senderName : decision.senderEmail) · Confidence \(decision.confidence)%")
                        .font(.system(size: fontSize - 2.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close", action: onClose)
                    .font(.system(size: fontSize - 2))
                    .buttonStyle(.bordered)
            }

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("DECISION PIPELINE")
                        .font(.system(size: max(10, fontSize - 4), weight: .bold))
                        .foregroundStyle(.secondary)

                    TraceStepCard(
                        title: "1. Sender / Thread Check",
                        detail: engine.senderNote(for: decision.senderEmail) != nil
                            ? "Bypassed blanket allowlist so AI inspects this issue with your Smart Note."
                            : (decision.engineUsed == "Rule Bypass" ? decision.reason : "Passed to triage rules"),
                        fontSize: fontSize
                    )
                    TraceStepCard(
                        title: "2. Classifier Stage",
                        detail: "\(decision.engineUsed ?? "On-Device AI")\(decision.latencyMs.map { " · \($0)ms" } ?? "")",
                        fontSize: fontSize
                    )
                    TraceStepCard(
                        title: "3. Verdict & Target",
                        detail: "\(decision.reason) · Target folder: \(decision.destinationFolder)\(decision.decisionNote.map { " (\($0))" } ?? "")",
                        fontSize: fontSize
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 8) {
                    Text("TEACH WHY (PER-SENDER NUANCE)")
                        .font(.system(size: max(10, fontSize - 4), weight: .bold))
                        .foregroundStyle(.secondary)

                    Picker("Behavior", selection: $mode) {
                        Text("Smart Note (AI inspects)").tag(SenderBehaviorMode.smartNote)
                        Text("Always Keep (100%)").tag(SenderBehaviorMode.alwaysKeep)
                        Text("Always Filter (100%)").tag(SenderBehaviorMode.alwaysFilter)
                    }
                    .labelsHidden()
                    // 1.5.19: Always Keep / Always Filter save the moment they are picked (before, only the
                    // Save Note button saved, so picking Always Keep and leaving changed nothing).
                    .onChange(of: mode) { _, newMode in
                        savedText = nil
                        guard let loadedMode, newMode != loadedMode, newMode != .smartNote else { return }
                        if newMode == .alwaysFilter {
                            confirmAlwaysFilter = true
                        } else {
                            save(newMode)
                        }
                    }
                    .confirmationDialog(
                        "Always filter \(decision.senderEmail.isEmpty ? decision.senderName : decision.senderEmail)?",
                        isPresented: $confirmAlwaysFilter,
                        titleVisibility: .visible
                    ) {
                        Button("Always Filter", role: .destructive) {
                            loadedMode = .alwaysFilter   // so the dismiss check below doesn't undo it
                            save(.alwaysFilter)
                        }
                        Button("Cancel", role: .cancel) { mode = loadedMode ?? .smartNote }
                    } message: {
                        Text("This moves this email now and every future email from this sender, with no AI check. You can change it back here later.")
                    }
                    // 1.5.23 (review): Escape / click outside also puts the menu back.
                    .onChange(of: confirmAlwaysFilter) { _, showing in
                        if !showing, mode == .alwaysFilter, loadedMode != .alwaysFilter {
                            mode = loadedMode ?? .smartNote
                        }
                    }

                    if let savedText {
                        Text(savedText)
                            .font(.system(size: max(10, fontSize - 3), weight: .semibold))
                            .foregroundStyle(Color.green)
                    }

                    if mode == .smartNote {
                        if engine.alwaysAllow.contains(where: { $0.caseInsensitiveCompare(decision.senderEmail) == .orderedSame }) {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                Text("Replaces Always Keep — AI will inspect each email using your note.")
                            }
                            .font(.system(size: max(10, fontSize - 3), weight: .semibold))
                            .foregroundStyle(Color.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        }
                        TextEditor(text: $noteDraft)
                            .font(.system(size: fontSize - 1.5))
                            .frame(height: 68)
                            .padding(4)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.12), lineWidth: 1))

                        // Claude R1 (mockup A, approved 2026-12-04): explicit "Filter after" age limit.
                        HStack(spacing: 8) {
                            Text("Filter after:")
                                .font(.system(size: fontSize - 2, weight: .semibold))
                            Picker("Filter after", selection: $retentionDays) {
                                ForEach(PromptBuilder.retentionChoices, id: \.self) { days in
                                    Text(days == 0 ? "Off" : "\(days)").tag(days)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                            if retentionDays > 0 {
                                Text("days")
                                    .font(.system(size: max(10, fontSize - 3)))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(retentionDays > 0
                            ? "Emails older than \(retentionDays) days move to your filter folder automatically (never receipts, codes or mail you kept)."
                            : "No age limit: the AI decides with your note only.")
                            .font(.system(size: max(10, fontSize - 3.5)))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack {
                        Text(mode == .smartNote
                            ? "Tell AI what has value vs. junk for THIS sender only."
                            : "Applies only to \(decision.senderEmail.isEmpty ? decision.senderName : decision.senderEmail).")
                            .font(.system(size: max(10, fontSize - 3.5)))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if mode == .smartNote {
                            Button("Save Note") { save(.smartNote) }
                                .font(.system(size: fontSize - 1.5, weight: .semibold))
                                .buttonStyle(.borderedProminent)
                                .disabled(noteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // 1.5.19: reload the sender's real setting whenever a different email is shown (onAppear
        // only ran once, so a reused panel could show the previous sender's choice).
        .task(id: decision.id) {
            loadedMode = nil
            savedText = nil
            mode = engine.behaviorMode(for: decision.senderEmail)
            noteDraft = engine.senderNote(for: decision.senderEmail)?.note ?? ""
            retentionDays = engine.senderNote(for: decision.senderEmail)?.retentionDays ?? 0
            loadedMode = mode
        }
    }

    private func save(_ newMode: SenderBehaviorMode) {
        let sender = decision.senderEmail.isEmpty ? decision.senderName : decision.senderEmail
        Task {
            await engine.saveSenderBehavior(decision: decision, mode: newMode, noteText: noteDraft, retentionDays: retentionDays)
            loadedMode = engine.behaviorMode(for: decision.senderEmail)
            savedText = Engine.behaviorSavedText(mode: newMode, sender: sender)
        }
    }
}

private struct TraceStepCard: View {
    let title: String
    let detail: String
    let fontSize: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: fontSize - 2, weight: .semibold))
            Text(detail)
                .font(.system(size: fontSize - 2.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.07), lineWidth: 1))
    }
}

private struct StatusBadge: View {
    let status: DecisionStatus
    let dryRun: Bool
    let isMoving: Bool
    var notFoundInInbox: Bool = false
    let fontSize: Double

    private var color: Color {
        switch status {
        case .wouldMove, .error:
            if notFoundInInbox { return .secondary }
            if isMoving { return .indigo }
            return dryRun ? .secondary : .orange
        case .moved: return .blue
        case .kept, .undone: return .green
        }
    }

    private var icon: String {
        switch status {
        case .wouldMove, .error:
            if notFoundInInbox { return "" }
            return isMoving ? "↻ " : (dryRun ? "" : "⏱ ")
        case .moved, .kept, .undone: return "✓ "
        }
    }

    private var label: String {
        if notFoundInInbox && (status == .wouldMove || status == .error) {
            return "Cleared"
        }
        return status.displayLabel(dryRun: dryRun, isMoving: isMoving)
    }

    var body: some View {
        Text(icon + label)
            .font(.system(size: fontSize - 2.5, weight: .semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
}
