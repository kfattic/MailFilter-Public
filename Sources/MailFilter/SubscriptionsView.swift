import AppKit
import MailFilterCore
import MailFilterEngine
import SwiftUI

private enum SubscriptionTabFilter: String, CaseIterable, Identifiable {
    case active = "Active"
    case unsubscribed = "Unsubscribed"
    case ignoring = "Ignoring"
    var id: String { rawValue }
}

struct SubscriptionsView: View {
    let engine: Engine
    @Environment(\.uiFontSize) private var fontSize

    @State private var searchText = ""
    @State private var tabFilter: SubscriptionTabFilter = .active
    @State private var selectedEmails: Set<String> = []
    @State private var busyEmails: Set<String> = []
    /// 1.5.22 (U1, mockup A): bulk unsubscribe asks first.
    @State private var confirmBatch: [String]?

    private var ignoringCount: Int {
        engine.subscriptions.filter { $0.status == .ignoresUnsubscribe }.count
    }

    private var filteredSubscriptions: [SubscriptionRecord] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return engine.subscriptions.filter { rec in
            switch tabFilter {
            case .active:
                guard rec.status == .active || rec.status == .returnedAfterFirstTry else { return false }
            case .unsubscribed:
                guard rec.status == .unsubscribed else { return false }
            case .ignoring:
                guard rec.status == .ignoresUnsubscribe else { return false }
            }
            return q.isEmpty
                || rec.senderName.localizedCaseInsensitiveContains(q)
                || rec.senderEmail.localizedCaseInsensitiveContains(q)
                || rec.accountTag.localizedCaseInsensitiveContains(q)
        }
    }

    private var selectedOneClickCount: Int {
        selectedEmails.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Subscriptions")
                    .font(.system(size: fontSize + 5, weight: .bold))
                Text("Senders detected with an unsubscribe header. Senders that keep mailing 48 hours after two unsubscribes show under Ignoring, so you can choose Always Filter.")
                    .font(.system(size: fontSize - 1.5))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                TextField("Search mailing lists…", text: $searchText)
                    .font(.system(size: fontSize - 0.5))
                    .textFieldStyle(.roundedBorder)

                Picker("View", selection: $tabFilter) {
                    Text("Active (\(engine.activeSubscriptionsCount))").tag(SubscriptionTabFilter.active)
                    Text("Unsubscribed").tag(SubscriptionTabFilter.unsubscribed)
                    Text("Ignoring (\(ignoringCount))").tag(SubscriptionTabFilter.ignoring)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 310)

                Button("Instant Unsubscribe (\(selectedOneClickCount))") {
                    confirmBatch = Array(selectedEmails).sorted()
                }
                .buttonStyle(.bordered)
                .disabled(selectedOneClickCount == 0)
                .confirmationDialog(
                    "Unsubscribe from \(confirmBatch?.count ?? 0) sender\((confirmBatch?.count ?? 0) == 1 ? "" : "s")?",
                    isPresented: Binding(get: { confirmBatch != nil }, set: { if !$0 { confirmBatch = nil } }),
                    titleVisibility: .visible
                ) {
                    Button("Unsubscribe \(confirmBatch?.count ?? 0)") {
                        let batch = confirmBatch ?? []
                        confirmBatch = nil
                        selectedEmails.subtract(batch)
                        Task {
                            for email in batch {
                                _ = await engine.unsubscribeSender(email)
                            }
                        }
                    }
                    Button("Cancel", role: .cancel) { confirmBatch = nil }
                } message: {
                    Text(Self.batchSummary(confirmBatch ?? []) + "\n\nMailFilter sends each sender's one-click unsubscribe request. This can't be undone from MailFilter.")
                }
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    if filteredSubscriptions.isEmpty {
                        VStack(spacing: 6) {
                            Text(engine.subscriptions.isEmpty ? "No mailing lists detected yet" : "No mailing lists in this view")
                                .font(.system(size: fontSize, weight: .semibold))
                            Text("Incoming newsletters and promos with List-Unsubscribe headers appear here automatically.")
                                .font(.system(size: fontSize - 2))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 48)
                    } else {
                        ForEach(filteredSubscriptions) { rec in
                            subscriptionRow(rec)
                            if rec.id != filteredSubscriptions.last?.id {
                                Divider().padding(.leading, 38)
                            }
                        }
                    }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
        }
        .padding(24)
    }

    /// 1.5.22: names up to 6 senders for the bulk-unsubscribe confirmation.
    static func batchSummary(_ emails: [String]) -> String {
        let shown = emails.prefix(6).joined(separator: "\n")
        return emails.count > 6 ? shown + "\n…and \(emails.count - 6) more" : shown
    }

    @ViewBuilder
    private func subscriptionRow(_ rec: SubscriptionRecord) -> some View {
        let canBulkSelect = (rec.status == .active || rec.status == .returnedAfterFirstTry) && rec.unsubscribe.supportsOneClick
        let isBusy = busyEmails.contains(rec.senderEmail)
        let filteredPct = rec.seenCount > 0 ? Int(round(Double(rec.filteredCount) * 100.0 / Double(rec.seenCount))) : 0

        HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { selectedEmails.contains(rec.senderEmail) },
                set: { val in
                    if val { selectedEmails.insert(rec.senderEmail) }
                    else { selectedEmails.remove(rec.senderEmail) }
                }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(!canBulkSelect || isBusy)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(rec.senderName)
                        .font(.system(size: fontSize, weight: .semibold))
                    Text(rec.accountTag)
                        .font(.system(size: fontSize - 3, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())

                    if rec.status == .returnedAfterFirstTry {
                        Text("↻ Returned after 1st try")
                            .font(.system(size: fontSize - 3, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    } else if rec.status == .ignoresUnsubscribe {
                        Text("⚠ Ignores Unsubscribe")
                            .font(.system(size: fontSize - 3, weight: .semibold))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.red.opacity(0.12), in: Capsule())
                    }
                }

                Text("\(rec.senderEmail) · \(rec.seenCount) email\(rec.seenCount == 1 ? "" : "s") · \(filteredPct)% filtered")
                    .font(.system(size: fontSize - 2))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            actionButton(for: rec, isBusy: isBusy)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func actionButton(for rec: SubscriptionRecord, isBusy: Bool) -> some View {
        switch rec.status {
        case .unsubscribed:
            Text("Unsubscribed ✓")
                .font(.system(size: fontSize - 1.5, weight: .semibold))
                .foregroundStyle(.green)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.green.opacity(0.12), in: Capsule())
        case .ignoresUnsubscribe:
            // 1.5.22 (U1, mockup B): the user decides; senders auto-filtered by older versions stay filtered.
            if engine.isAlwaysFiltered(rec.senderEmail) {
                HStack(spacing: 8) {
                    Text("Always Filtered ✓")
                        .font(.system(size: fontSize - 1.5, weight: .semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.green.opacity(0.12), in: Capsule())
                    Button("Stop filtering") { engine.stopFilteringSubscriptionSender(rec.senderEmail) }
                        .font(.system(size: fontSize - 1.5))
                        .buttonStyle(.bordered)
                }
            } else {
                Button("Always Filter this sender") { engine.alwaysFilterSubscriptionSender(rec.senderEmail) }
                    .font(.system(size: fontSize - 1.5, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .help("Every future email from \(rec.senderEmail) goes to your filter folder")
            }
        case .active, .returnedAfterFirstTry:
            let isRetry = (rec.status == .returnedAfterFirstTry)
            let label: String = {
                if rec.unsubscribe.supportsOneClick {
                    return isRetry ? "Retry Instant" : "Instant Unsubscribe"
                } else if rec.unsubscribe.httpURL != nil {
                    return isRetry ? "Retry Opt-Out ↗" : "Open Opt-Out Page ↗"
                } else {
                    return isRetry ? "Retry Email ↗" : "Send Opt-Out Email ↗"
                }
            }()
            let helpText: String = rec.unsubscribe.supportsOneClick
                ? "Sends a silent RFC 8058 one-click unsubscribe request in the background"
                : (rec.unsubscribe.httpURL != nil
                    ? "Opens the sender's unsubscribe page in your web browser"
                    : "Opens a pre-addressed unsubscribe email draft in Mail")

            Button(isBusy ? "Working…" : label) {
                busyEmails.insert(rec.senderEmail)
                selectedEmails.remove(rec.senderEmail)
                Task {
                    let url = await engine.unsubscribeSender(rec.senderEmail)
                    busyEmails.remove(rec.senderEmail)
                    if let url {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            .font(.system(size: fontSize - 1.5, weight: .semibold))
            .buttonStyle(.bordered)
            .tint(isRetry ? .red : .orange)
            .disabled(isBusy)
            .help(helpText)
        }
    }
}
