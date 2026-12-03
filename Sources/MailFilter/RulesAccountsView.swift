import MailFilterCore
import MailFilterEngine
import SwiftUI

struct RulesAccountsView: View {
    let engine: Engine

    @State private var showingAddRule = false
    @State private var newRuleTitle = ""
    @State private var newRuleDetails = ""
    @State private var newAllowText = ""
    @State private var allowSearch = ""
    @State private var allowFilter: AllowListFilter = .all
    @State private var showingContactAudit = false
    @State private var newNuancedDomainText = ""
    @AppStorage("restartMailAfterUpdate") private var restartMailAfterUpdate: Bool = true
    @AppStorage("notifyOnKeptEmails") private var notifyOnKeptEmails: Bool = false
    @Environment(\.uiFontSize) private var fontSize

    var body: some View {
        @Bindable var engine = engine

        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Section 1: Accounts & Folders
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Accounts & Folders")
                            .font(.system(size: fontSize + 2.5, weight: .bold))
                        Spacer()
                        Button("Refresh from Mail") {
                            Task { await engine.refreshAccountsFromMail() }
                        }
                        .font(.system(size: fontSize - 1))
                        .buttonStyle(.bordered)
                    }

                    VStack(spacing: 0) {
                        if engine.accounts.isEmpty {
                            HStack {
                                Text("Click “Refresh from Mail” while Mail.app is open to load your accounts.")
                                    .font(.system(size: fontSize))
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(14)
                        } else {
                            ForEach($engine.accounts) { $account in
                                AccountRow(account: $account, fontSize: fontSize)
                                if account.id != engine.accounts.last?.id {
                                    Divider().padding(.horizontal, 14)
                                }
                            }
                        }
                    }
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))

                    HStack(spacing: 12) {
                        Text("Cloud rules:")
                            .font(.system(size: fontSize - 2, weight: .medium))
                            .foregroundStyle(.secondary)
                        Link("Office 365 Rules ↗", destination: URL(string: "https://outlook.office.com/mail/options/mail/rules")!)
                            .font(.system(size: fontSize - 2))
                        Link("iCloud Mail Rules ↗", destination: URL(string: "https://www.icloud.com/mail/")!)
                            .font(.system(size: fontSize - 2))
                        Link("Gmail Filters ↗", destination: URL(string: "https://mail.google.com/mail/u/0/#settings/filters")!)
                            .font(.system(size: fontSize - 2))
                        Spacer()
                    }
                    Text("Server-side cloud rules run before MailFilter sees your Inbox.")
                        .font(.system(size: fontSize - 3))
                        .foregroundStyle(.secondary)
                }

                // Section 2: Plain-English Filter Rules
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("What to Filter (Plain-English Rules · Apple Intelligence)")
                            .font(.system(size: fontSize + 2.5, weight: .bold))
                        Spacer()
                        Button("+ Add Rule") {
                            showingAddRule = true
                        }
                        .font(.system(size: fontSize - 1))
                        .buttonStyle(.bordered)
                    }

                    VStack(spacing: 10) {
                        ForEach($engine.rules) { $rule in
                            RuleRow(rule: $rule, fontSize: fontSize) {
                                engine.removeRule(rule.id)
                            }
                        }
                    }
                }

                // Section 3: Safety & Scan Options
                VStack(alignment: .leading, spacing: 10) {
                    Text("Safety & Scanning")
                        .font(.system(size: fontSize + 2.5, weight: .bold))

                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            Toggle(
                                "Launch MailFilter at login",
                                isOn: Binding(
                                    get: { engine.launchAtLogin },
                                    set: { engine.setLaunchAtLogin($0) }
                                )
                            )
                            .font(.system(size: fontSize, weight: .medium))

                            Spacer()

                            if !engine.launchAtLoginStatusText.isEmpty {
                                Text(engine.launchAtLoginStatusText)
                                    .font(.system(size: fontSize - 2))
                                    .foregroundStyle(engine.launchAtLoginNeedsApproval ? Color.orange : (engine.launchAtLogin ? Color.green : .secondary))
                            }

                            Button("Login Items…") {
                                engine.openLoginItemsSettings()
                            }
                            .font(.system(size: fontSize - 2))
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Toggle(
                            "Training Mode (Dry Run — flag without moving messages)",
                            isOn: Binding(
                                get: { engine.dryRun },
                                set: { engine.setDryRun($0) }
                            )
                        )
                        .font(.system(size: fontSize, weight: .medium))

                        Toggle(
                            "Restart Apple Mail after MailFilter updates (reloads Mail extension)",
                            isOn: $restartMailAfterUpdate
                        )
                        .font(.system(size: fontSize, weight: .medium))

                        Toggle(
                            "Notify when a new email is kept (mute Outlook/Mail alerts to avoid junk banners)",
                            isOn: Binding(
                                get: { notifyOnKeptEmails },
                                set: { newValue in
                                    notifyOnKeptEmails = newValue
                                    if newValue {
                                        Notifications.shared.requestAuthorization()
                                    }
                                }
                            )
                        )
                        .font(.system(size: fontSize, weight: .medium))

                        Toggle(
                            "Never filter people in Contacts or threads I replied to",
                            isOn: Binding(
                                get: { engine.protectRepliedThreads },
                                set: { engine.setProtectRepliedThreads($0) }
                            )
                        )
                        .font(.system(size: fontSize, weight: .medium))

                        if engine.knownSendersCount > 0 {
                            HStack(spacing: 10) {
                                let excludedSuffix = engine.excludedContactEmails.isEmpty ? "" : " · \(engine.excludedContactEmails.count) excluded"
                                Text("Protecting \(engine.knownSendersCount) addresses from Contacts\(excludedSuffix)")
                                    .font(.system(size: fontSize - 2.5))
                                    .foregroundStyle(Color.green)
                                Button("Audit with AI…") {
                                    showingContactAudit = true
                                }
                                .font(.system(size: fontSize - 2.5))
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            .padding(.leading, 22)
                            .padding(.top, -6)
                        }

                        Toggle(
                            "Also read message body snippets (leave off while Mail is syncing)",
                            isOn: Binding(
                                get: { engine.includeMessageBody },
                                set: { engine.setIncludeMessageBody($0) }
                            )
                        )
                        .font(.system(size: fontSize, weight: .medium))

                        HStack(spacing: 22) {
                            HStack(spacing: 8) {
                                Text("Check every:")
                                    .font(.system(size: fontSize - 1))
                                    .foregroundStyle(.secondary)
                                Picker("Check interval", selection: Binding(
                                    get: { engine.pollIntervalSeconds },
                                    set: { engine.setPollInterval($0) }
                                )) {
                                    Text("Auto (MailKit plugin)").tag(0)
                                    Text("15 sec").tag(15)
                                    Text("30 sec").tag(30)
                                    Text("60 sec").tag(60)
                                    Text("2 min").tag(120)
                                    Text("5 min").tag(300)
                                    Text("10 min").tag(600)
                                }
                                .labelsHidden()
                                .frame(width: 175)
                            }

                            HStack(spacing: 8) {
                                Text("Lookback:")
                                    .font(.system(size: fontSize - 1))
                                    .foregroundStyle(.secondary)
                                Picker("Lookback", selection: Binding(
                                    get: { engine.maxAgeHours },
                                    set: { engine.setMaxAgeHours($0) }
                                )) {
                                    Text("12 hours").tag(12)
                                    Text("24 hours").tag(24)
                                    Text("3 days").tag(72)
                                    Text("7 days").tag(168)
                                    Text("14 days").tag(336)
                                    Text("30 days").tag(720)
                                }
                                .labelsHidden()
                                .frame(width: 120)
                            }
                        }

                        HStack(spacing: 22) {
                            HStack(spacing: 8) {
                                Text("Max per account:")
                                    .font(.system(size: fontSize - 1))
                                    .foregroundStyle(.secondary)
                                Picker("Max per account", selection: Binding(
                                    get: { engine.maxMessagesPerAccount },
                                    set: { engine.setMaxMessagesPerAccount($0) }
                                )) {
                                    Text("10").tag(10)
                                    Text("25").tag(25)
                                    Text("50").tag(50)
                                    Text("100").tag(100)
                                    Text("200").tag(200)
                                }
                                .labelsHidden()
                                .frame(width: 90)
                            }

                            HStack(spacing: 8) {
                                Text("Fallback:")
                                    .font(.system(size: fontSize - 1))
                                    .foregroundStyle(.secondary)
                                Picker("Guardrail fallback", selection: Binding(
                                    get: { engine.ollamaFallbackEnabled },
                                    set: { engine.setOllamaFallback($0) }
                                )) {
                                    Text("Off (Apple AI only)").tag(false)
                                    Text("Local Ollama (\(engine.ollamaModel))").tag(true)
                                }
                                .labelsHidden()
                                .frame(width: 195)
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("Mail Extension (Instant Trigger):")
                                    .font(.system(size: fontSize - 1, weight: .medium))
                                Text(engine.mailKitTriggerCount > 0 ? "Active · \(engine.mailKitTriggerCount) instant trigger(s)" : "Enable MailFilter in Mail → Settings → Extensions (after updating MailFilter, quit & reopen Mail once so macOS loads the new plugin version).")
                                    .font(.system(size: fontSize - 1.5))
                                    .foregroundStyle(engine.mailKitTriggerCount > 0 ? Color.green : .secondary)
                            }
                            Text("Auto-checks scan only the newest 15 messages per account; manual Scan Now uses Max per account.")
                                .font(.system(size: fontSize - 2))
                                .foregroundStyle(.secondary)
                            Text("Nuanced Domains always inspect both subject and body so work tickets and direct requests stay in Inbox.")
                                .font(.system(size: fontSize - 2))
                                .foregroundStyle(.secondary)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Nuanced Domains (always inspect Subject + Body):")
                                .font(.system(size: fontSize, weight: .medium))

                            FlowChipRow(items: engine.nuancedDomains, fontSize: fontSize) { item in
                                engine.removeNuancedDomain(item)
                            }

                            HStack(spacing: 10) {
                                TextField("e.g. @company.com or @university.edu", text: $newNuancedDomainText)
                                    .font(.system(size: fontSize))
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit {
                                        engine.addNuancedDomain(newNuancedDomainText)
                                        newNuancedDomainText = ""
                                    }
                                Button("Add") {
                                    engine.addNuancedDomain(newNuancedDomainText)
                                    newNuancedDomainText = ""
                                }
                                .font(.system(size: fontSize - 1))
                                .disabled(newNuancedDomainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }

                        AllowListVerticalView(
                            items: engine.alwaysAllow,
                            searchText: $allowSearch,
                            filter: $allowFilter,
                            newEntryText: $newAllowText,
                            placeholder: "e.g. @company.com or colleague@example.com",
                            fontSize: fontSize,
                            onAdd: { val in engine.addAllowEntry(val) },
                            onRemove: { item in engine.removeAllowEntry(item) }
                        )
                    }
                    .padding(14)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))
                }
            }
            .padding(24)
        }
        .onAppear {
            engine.refreshLaunchAtLoginStatus()
        }
        .sheet(isPresented: $showingContactAudit) {
            ContactAuditSheet(engine: engine, fontSize: fontSize)
        }
        .sheet(isPresented: $showingAddRule) {
            AddRuleSheet(
                title: $newRuleTitle,
                details: $newRuleDetails,
                fontSize: fontSize,
                onSave: {
                    engine.addRule(title: newRuleTitle, details: newRuleDetails)
                    newRuleTitle = ""
                    newRuleDetails = ""
                    showingAddRule = false
                },
                onCancel: {
                    newRuleTitle = ""
                    newRuleDetails = ""
                    showingAddRule = false
                }
            )
        }
    }
}

private struct AccountRow: View {
    @Binding var account: AccountConfig
    let fontSize: Double
    @State private var customFolder = ""
    @State private var editingCustom = false

    var body: some View {
        HStack(spacing: 12) {
            Toggle(isOn: $account.enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.displayName)
                        .font(.system(size: fontSize, weight: .semibold))
                    if !account.emailHint.isEmpty {
                        Text(account.emailHint)
                            .font(.system(size: fontSize - 2))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.checkbox)

            Spacer()

            Text("Move to:")
                .font(.system(size: fontSize - 1.5))
                .foregroundStyle(.secondary)

            if editingCustom {
                TextField("Folder name", text: $customFolder)
                    .font(.system(size: fontSize - 1))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                    .onSubmit { applyCustomFolder() }
                Button("Set") { applyCustomFolder() }
                    .font(.system(size: fontSize - 1.5))
            } else {
                Picker("Destination", selection: $account.destinationFolder) {
                    ForEach(account.availableFolders, id: \.self) { folder in
                        Text(folder).tag(folder)
                    }
                }
                .labelsHidden()
                .frame(width: 165)

                Button("New…") {
                    customFolder = account.destinationFolder
                    editingCustom = true
                }
                .font(.system(size: fontSize - 1.5))
                .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func applyCustomFolder() {
        let trimmed = customFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            if !account.availableFolders.contains(trimmed) {
                account.availableFolders.insert(trimmed, at: 0)
            }
            account.destinationFolder = trimmed
        }
        editingCustom = false
    }
}

private struct RuleRow: View {
    @Binding var rule: FilterRule
    let fontSize: Double
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle(isOn: $rule.enabled) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(rule.title)
                        .font(.system(size: fontSize, weight: .semibold))
                    Text(rule.details)
                        .font(.system(size: fontSize - 1.5))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)

            Spacer()

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: fontSize - 1))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Delete rule")
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.08)))
    }
}

private struct FlowChipRow: View {
    let items: [String]
    let fontSize: Double
    let onRemove: (String) -> Void

    var body: some View {
        if items.isEmpty {
            Text("None added yet. Click Keep & Allow on any email or add a sender/@domain below.")
                .font(.system(size: fontSize - 1.5))
                .foregroundStyle(.secondary)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items, id: \.self) { item in
                        HStack(spacing: 6) {
                            Text(item)
                                .font(.system(size: fontSize - 1.5))
                            Button {
                                onRemove(item)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: fontSize - 2))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
                        .overlay(Capsule().stroke(Color.primary.opacity(0.14)))
                    }
                }
            }
        }
    }
}

private struct AddRuleSheet: View {
    @Binding var title: String
    @Binding var details: String
    let fontSize: Double
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Plain-English Filter Rule")
                .font(.system(size: fontSize + 2, weight: .bold))
            TextField("Short title (e.g. Event invitations I won't attend)", text: $title)
                .font(.system(size: fontSize))
                .textFieldStyle(.roundedBorder)
            TextField("Description for Apple Intelligence", text: $details)
                .font(.system(size: fontSize))
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Add Rule", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}

private enum AllowListFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case senders = "Senders"
    case domains = "Domains"
    var id: String { rawValue }
}

private struct AllowListVerticalView: View {
    let items: [String]
    @Binding var searchText: String
    @Binding var filter: AllowListFilter
    @Binding var newEntryText: String
    let placeholder: String
    let fontSize: Double
    let onAdd: (String) -> Void
    let onRemove: (String) -> Void

    private var filteredItems: [String] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { entry in
            let isDomain = entry.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("@")
            switch filter {
            case .all: break
            case .senders: if isDomain { return false }
            case .domains: if !isDomain { return false }
            }
            return q.isEmpty || entry.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Always Allow (senders or @domains):")
                    .font(.system(size: fontSize, weight: .medium))
                Spacer()
                Text("\(filteredItems.count) of \(items.count)")
                    .font(.system(size: fontSize - 2.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }

            HStack(spacing: 10) {
                TextField("Search senders or domains…", text: $searchText)
                    .font(.system(size: fontSize - 0.5))
                    .textFieldStyle(.roundedBorder)

                Picker("Filter", selection: $filter) {
                    ForEach(AllowListFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    if filteredItems.isEmpty {
                        Text(items.isEmpty ? "No entries yet" : "No matching entries")
                            .font(.system(size: fontSize - 1))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    } else {
                        ForEach(filteredItems, id: \.self) { entry in
                            let isDomain = entry.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("@")
                            HStack(spacing: 10) {
                                Image(systemName: isDomain ? "at" : "person.fill")
                                    .font(.system(size: fontSize - 3, weight: .semibold))
                                    .foregroundStyle(isDomain ? Color.accentColor : .secondary)
                                    .frame(width: 22, height: 22)
                                    .background(
                                        isDomain ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 6)
                                    )

                                Text(entry)
                                    .font(.system(size: fontSize - 0.5, weight: .medium))
                                    .textSelection(.enabled)

                                Text(isDomain ? "Domain" : "Sender")
                                    .font(.system(size: fontSize - 3, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.06), in: Capsule())

                                Spacer()

                                Button {
                                    onRemove(entry)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: fontSize - 3, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 22, height: 22)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Remove \(entry)")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)

                            if entry != filteredItems.last {
                                Divider().padding(.leading, 42)
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 110, maxHeight: 220)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.1)))

            HStack(spacing: 10) {
                TextField(placeholder, text: $newEntryText)
                    .font(.system(size: fontSize))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        onAdd(newEntryText)
                        newEntryText = ""
                    }
                Button("Add") {
                    onAdd(newEntryText)
                    newEntryText = ""
                }
                .font(.system(size: fontSize - 1))
                .disabled(newEntryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

private enum ContactAuditTab: String, CaseIterable, Identifiable {
    case suspect = "Suspect"
    case excluded = "Excluded"
    case all = "All"
    var id: String { rawValue }
}

private struct ContactAuditSheet: View {
    let engine: Engine
    let fontSize: Double
    @Environment(\.dismiss) private var dismiss

    @State private var results: [ContactAuditResult] = []
    @State private var selectedExcluded: Set<String> = []
    @State private var isAuditing = true
    @State private var progressDone = 0
    @State private var progressTotal = 0
    @State private var searchText = ""
    @State private var tab: ContactAuditTab = .suspect

    private var suspectCount: Int { results.filter(\.isSuspect).count }

    private var filteredResults: [ContactAuditResult] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return results.filter { item in
            switch tab {
            case .suspect: if !item.isSuspect { return false }
            case .excluded: if !selectedExcluded.contains(item.entry.email) { return false }
            case .all: break
            }
            return q.isEmpty
                || item.entry.email.localizedCaseInsensitiveContains(q)
                || item.entry.displayName.localizedCaseInsensitiveContains(q)
                || item.entry.organization.localizedCaseInsensitiveContains(q)
                || item.reason.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI Contacts Audit")
                        .font(.system(size: fontSize + 3, weight: .bold))
                    Text("Excludes companies or automated addresses from MailFilter auto-protection without modifying Apple Contacts.")
                        .font(.system(size: fontSize - 2))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if isAuditing {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(progressTotal > 0
                         ? "Analyzing contacts with on-device Apple Intelligence… \(progressDone) / \(progressTotal)"
                         : "Loading Apple Contacts…")
                        .font(.system(size: fontSize - 1))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }

            HStack(spacing: 10) {
                TextField("Search name, email, org, or reason…", text: $searchText)
                    .font(.system(size: fontSize - 0.5))
                    .textFieldStyle(.roundedBorder)

                Picker("Tab", selection: $tab) {
                    Text("Suspect (\(suspectCount))").tag(ContactAuditTab.suspect)
                    Text("Excluded (\(selectedExcluded.count))").tag(ContactAuditTab.excluded)
                    Text("All (\(results.count))").tag(ContactAuditTab.all)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    if !isAuditing && filteredResults.isEmpty {
                        Text("No contacts in this view")
                            .font(.system(size: fontSize - 1))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 36)
                    } else {
                        ForEach(filteredResults) { item in
                            let isChecked = selectedExcluded.contains(item.entry.email)
                            HStack(spacing: 10) {
                                Toggle("", isOn: Binding(
                                    get: { isChecked },
                                    set: { val in
                                        if val { selectedExcluded.insert(item.entry.email) }
                                        else { selectedExcluded.remove(item.entry.email) }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.checkbox)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.entry.email)
                                        .font(.system(size: fontSize - 0.5, weight: .medium))
                                    HStack(spacing: 6) {
                                        Text(item.entry.displayName)
                                            .font(.system(size: fontSize - 2.5))
                                            .foregroundStyle(.secondary)
                                        if !item.entry.organization.isEmpty && item.entry.organization != item.entry.displayName {
                                            Text("· \(item.entry.organization)")
                                                .font(.system(size: fontSize - 2.5))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }

                                Spacer()

                                Text(item.reason)
                                    .font(.system(size: fontSize - 3, weight: .medium))
                                    .foregroundStyle(item.isSuspect ? Color.orange : Color.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        (item.isSuspect ? Color.orange : Color.primary).opacity(0.1),
                                        in: Capsule()
                                    )
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)

                            if item.id != filteredResults.last?.id {
                                Divider().padding(.leading, 34)
                            }
                        }
                    }
                }
            }
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.1)))

            HStack(spacing: 10) {
                Button("Exclude All Suspect") {
                    for item in results where item.isSuspect {
                        selectedExcluded.insert(item.entry.email)
                    }
                }
                .disabled(isAuditing || suspectCount == 0)

                Button("Clear Exclusions") {
                    selectedExcluded.removeAll()
                }
                .disabled(isAuditing || selectedExcluded.isEmpty)

                Spacer()

                Button("Cancel") { dismiss() }
                Button("Save Exclusions") {
                    let chosen = Array(selectedExcluded)
                    Task {
                        await engine.setExcludedContactEmails(chosen)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isAuditing)
            }
        }
        .padding(20)
        .frame(width: 660, height: 520)
        .task {
            selectedExcluded = Set(engine.excludedContactEmails.map { $0.lowercased() })
            results = await engine.auditContactsWithAI { done, total in
                progressDone = done
                progressTotal = total
            }
            isAuditing = false
        }
    }
}
