import MailFilterCore
import MailFilterEngine
import SwiftUI

struct RulesAccountsView: View {
    let engine: Engine

    @State private var showingAddRule = false
    @State private var newRuleTitle = ""
    @State private var newRuleDetails = ""
    @State private var newAllowText = ""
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
                            Text("Protecting \(engine.knownSendersCount) addresses from Contacts")
                                .font(.system(size: fontSize - 2.5))
                                .foregroundStyle(Color.green)
                                .padding(.leading, 22)
                                .padding(.top, -8)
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

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Always Allow (senders or @domains):")
                                .font(.system(size: fontSize, weight: .medium))

                            FlowChipRow(items: engine.alwaysAllow, fontSize: fontSize) { item in
                                engine.removeAllowEntry(item)
                            }

                            HStack(spacing: 10) {
                                TextField("e.g. @company.com or colleague@example.com", text: $newAllowText)
                                    .font(.system(size: fontSize))
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit {
                                        engine.addAllowEntry(newAllowText)
                                        newAllowText = ""
                                    }
                                Button("Add") {
                                    engine.addAllowEntry(newAllowText)
                                    newAllowText = ""
                                }
                                .font(.system(size: fontSize - 1))
                                .disabled(newAllowText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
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
