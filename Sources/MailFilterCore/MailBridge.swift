import AppKit
import Foundation

public enum MailBridgeError: Error, LocalizedError {
    case mailNotRunning
    case scriptFailed(String)

    public var errorDescription: String? {
        switch self {
        case .mailNotRunning:
            return "Mail.app is not running"
        case .scriptFailed(let msg):
            return msg
        }
    }
}

public protocol MailBridging: Sendable {
    func isMailRunning() -> Bool
    func discoverAccounts() async throws -> [AccountConfig]
    func fetchRecentInboxHeaders(
        accountName: String,
        maxCount: Int,
        maxAgeHours: Int,
        skipIDs: [String]
    ) async throws -> [IncomingMessage]
    func fetchMessageSnippetResult(messageID: String, accountName: String) async -> MailBridge.SnippetResult
    func fetchMessageSnippets(messageIDs: [String], accountName: String) async throws -> [String: String]
    /// 1.5.15 Junk check: newest headers of any mailbox, received on/after `since`.
    func fetchRecentHeaders(accountName: String, mailboxName: String, maxCount: Int, since: Date) async throws -> [IncomingMessage]
    /// 1.5.15 Junk check: batch bodies from any mailbox.
    func fetchMessageSnippets(messageIDs: [String], accountName: String, mailboxName: String) async throws -> [String: String]
    /// 1.5.20 J2: topmost Authentication-Results header for up to 25 messages (messageID -> header text).
    func fetchAuthenticationResults(messageIDs: [String], accountName: String, mailboxName: String) async throws -> [String: String]
    func moveMessage(
        messageID: String,
        accountName: String,
        fromMailbox: String,
        toMailbox: String,
        scanWindow: Int,
        timeoutSeconds: Int
    ) async throws
    func moveMessagesBatch(
        messageIDs: [String],
        accountName: String,
        fromMailbox: String,
        toMailbox: String,
        maxMoves: Int,
        scanWindow: Int,
        timeoutSeconds: Int
    ) async throws -> [String]
    func openMessage(messageID: String, accountName: String, mailboxName: String) async throws
    func fetchSentRecipients(limit: Int) async throws -> [String]
}

public extension MailBridging {
    /// Default: no batch support, so callers fall back to per-message `fetchMessageSnippetResult`.
    func fetchMessageSnippets(messageIDs: [String], accountName: String) async throws -> [String: String] { [:] }
    func fetchRecentHeaders(accountName: String, mailboxName: String, maxCount: Int, since: Date) async throws -> [IncomingMessage] { [] }
    func fetchMessageSnippets(messageIDs: [String], accountName: String, mailboxName: String) async throws -> [String: String] { [:] }
    func fetchAuthenticationResults(messageIDs: [String], accountName: String, mailboxName: String) async throws -> [String: String] { [:] }
}

public struct MailBridge: MailBridging, Sendable {
    public static let recordSeparator = "\u{001E}"
    public static let unitSeparator = "\u{001F}"
    private static let scriptQueue = DispatchQueue(label: "io.github.kfattic.mailfilter.mailbridge")

    public init() {}

    public func isMailRunning() -> Bool {
        Self.isMailRunning()
    }

    public static func isMailRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty
    }

    public static func escapeAppleScriptString(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    public static func parseAppleScriptDate(_ s: String) -> Date? {
        let parts = s.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "-")
            .compactMap { Int($0) }
        guard parts.count == 4 else { return nil }
        var comps = DateComponents()
        comps.year = parts[0]
        comps.month = parts[1]
        comps.day = parts[2]
        let totalSecs = max(0, parts[3])
        comps.hour = totalSecs / 3600
        comps.minute = (totalSecs % 3600) / 60
        comps.second = totalSecs % 60
        return Calendar.current.date(from: comps)
    }

    public static func discoverAccountsScript() -> String {
        """
        if application "Mail" is not running then return ""
        set rs to character id 30
        set us to character id 31
        set outLines to {}
        with timeout of 25 seconds
            tell application "Mail"
                repeat with acct in every account
                    set acctName to name of acct as text
                    set emailList to ""
                    try
                        set addrs to email addresses of acct
                        if (count of addrs) > 0 then
                            set emailList to item 1 of addrs as text
                        end if
                    end try
                    set folderNames to {}
                    try
                        repeat with mb in every mailbox of acct
                            set end of folderNames to (name of mb as text)
                        end repeat
                    end try
                    set AppleScript's text item delimiters to ","
                    set foldersJoined to folderNames as text
                    set AppleScript's text item delimiters to ""
                    set end of outLines to (acctName & us & emailList & us & foldersJoined)
                end repeat
            end tell
        end timeout
        set AppleScript's text item delimiters to rs
        set resultText to outLines as text
        set AppleScript's text item delimiters to ""
        return resultText
        """
    }

    public func discoverAccounts() async throws -> [AccountConfig] {
        guard Self.isMailRunning() else { throw MailBridgeError.mailNotRunning }
        let raw = try await runAppleScript(Self.discoverAccountsScript())
        return Self.parseDiscoveredAccounts(raw)
    }

    public static func parseDiscoveredAccounts(_ raw: String) -> [AccountConfig] {
        let records = raw.components(separatedBy: recordSeparator).filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var accounts: [AccountConfig] = []
        for rec in records {
            let parts = rec.components(separatedBy: unitSeparator)
            guard parts.count >= 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let email = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let foldersRaw = parts.count >= 3 ? parts[2] : ""
            var folders = foldersRaw
                .components(separatedBy: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for suggested in ["Filtered"] where !folders.contains(where: { $0.caseInsensitiveCompare(suggested) == .orderedSame }) {
                folders.append(suggested)
            }
            accounts.append(
                AccountConfig(
                    id: name,
                    displayName: name,
                    emailHint: email,
                    enabled: true,
                    destinationFolder: "Filtered",
                    availableFolders: folders
                )
            )
        }
        return accounts
    }

    /// AppleScript that sets `targetBox` to the account's INBOX (default) or a named mailbox.
    static func mailboxLookupLines(_ mailboxName: String) -> String {
        if mailboxName.caseInsensitiveCompare("INBOX") == .orderedSame {
            return """
            try
                set targetBox to mailbox "INBOX" of acct
            on error
                try
                    set targetBox to mailbox "Inbox" of acct
                end try
            end try
            """
        }
        return """
        try
            set targetBox to mailbox "\(escapeAppleScriptString(mailboxName))" of acct
        end try
        """
    }

    public static func fetchRecentInboxHeadersScript(
        accountName: String,
        maxCount: Int,
        skipIDs: [String] = [],
        mailboxName: String = "INBOX"
    ) -> String {
        let safeAcct = escapeAppleScriptString(accountName)
        let mailboxLookup = mailboxLookupLines(mailboxName)
        let cap = max(1, min(maxCount, 200))
        let skipList = skipIDs.prefix(50)
            .map { "\"\(escapeAppleScriptString($0))\"" }
            .joined(separator: ", ")

        return """
        if application "Mail" is not running then return ""
        set rs to character id 30
        set us to character id 31
        set skipIDs to {\(skipList)}
        set outLines to {}
        set unseenKs to {}
        with timeout of 45 seconds
            tell application "Mail"
                set acct to account "\(safeAcct)"
                set targetBox to missing value
                \(mailboxLookup)
                if targetBox is missing value then return ""
                set totalMsgs to count of messages of targetBox
                if totalMsgs is 0 then return ""
                set fetchLimit to \(cap)
                if totalMsgs < fetchLimit then set fetchLimit to totalMsgs
                set startIdx to 1
                set endIdx to fetchLimit
                set reverseOrder to false
                if totalMsgs > 1 then
                    set firstDate to date received of (message 1 of targetBox)
                    set lastDate to date received of (message totalMsgs of targetBox)
                    if lastDate > firstDate then
                        set startIdx to totalMsgs - fetchLimit + 1
                        set endIdx to totalMsgs
                        set reverseOrder to true
                    end if
                end if
                set msgIDs to message id of messages startIdx thru endIdx of targetBox
                if class of msgIDs is not list then set msgIDs to {msgIDs}
                set itemCount to count of msgIDs
                if itemCount is 0 then return ""
                if reverseOrder then
                    set idxFrom to itemCount
                    set idxTo to 1
                    set idxStep to -1
                else
                    set idxFrom to 1
                    set idxTo to itemCount
                    set idxStep to 1
                end if
                repeat with k from idxFrom to idxTo by idxStep
                    set mid to ""
                    try
                        set mv to item k of msgIDs
                        if mv is not missing value then set mid to (mv as text)
                    end try
                    if mid is "" or (skipIDs does not contain mid) then
                        set end of unseenKs to k
                    end if
                end repeat
                set unseenCount to count of unseenKs
                if unseenCount is 0 then return ""

                if unseenCount <= 10 then
                    repeat with kVal in unseenKs
                        set k to kVal as integer
                        try
                            set msgIdx to startIdx + k - 1
                            set m to message msgIdx of targetBox
                            set d to date received of m
                            set ds to ((year of d) as string) & "-" & ((month of d as integer) as string) & "-" & ((day of d) as string) & "-" & ((time of d) as string)
                            set mid to ""
                            try
                                set mv to item k of msgIDs
                                if mv is not missing value then set mid to (mv as text)
                            end try
                            if mid is "" then set mid to "hdr-" & ds & "-" & (k as text)
                            set snd to ""
                            try
                                set sv to sender of m
                                if sv is not missing value then set snd to (sv as text)
                            end try
                            set subj to ""
                            try
                                set sbv to subject of m
                                if sbv is not missing value then set subj to (sbv as text)
                            end try
                            set rep to "0"
                            try
                                if (was replied to of m) is true then set rep to "1"
                            end try
                            set end of outLines to {mid, snd, subj, rep, ds}
                        end try
                    end repeat
                else
                    set msgSenders to sender of messages startIdx thru endIdx of targetBox
                    set msgSubjects to subject of messages startIdx thru endIdx of targetBox
                    set msgDates to date received of messages startIdx thru endIdx of targetBox
                    set msgReplieds to was replied to of messages startIdx thru endIdx of targetBox
                    if class of msgSenders is not list then set msgSenders to {msgSenders}
                    if class of msgSubjects is not list then set msgSubjects to {msgSubjects}
                    if class of msgDates is not list then set msgDates to {msgDates}
                    if class of msgReplieds is not list then set msgReplieds to {msgReplieds}
                    repeat with kVal in unseenKs
                        set k to kVal as integer
                        try
                            set d to item k of msgDates
                            set ds to ((year of d) as string) & "-" & ((month of d as integer) as string) & "-" & ((day of d) as string) & "-" & ((time of d) as string)
                            set mid to ""
                            try
                                set mv to item k of msgIDs
                                if mv is not missing value then set mid to (mv as text)
                            end try
                            if mid is "" then set mid to "hdr-" & ds & "-" & (k as text)
                            set snd to ""
                            try
                                set sv to item k of msgSenders
                                if sv is not missing value then set snd to (sv as text)
                            end try
                            set subj to ""
                            try
                                set sbv to item k of msgSubjects
                                if sbv is not missing value then set subj to (sbv as text)
                            end try
                            set rep to "0"
                            try
                                if (item k of msgReplieds) is true then set rep to "1"
                            end try
                            set end of outLines to {mid, snd, subj, rep, ds}
                        end try
                    end repeat
                end if
            end tell
        end timeout
        set formattedLines to {}
        repeat with rowItem in outLines
            set midVal to item 1 of rowItem
            set sndVal to my cleanField(item 2 of rowItem)
            set subjVal to my cleanField(item 3 of rowItem)
            set repVal to item 4 of rowItem
            set dsVal to item 5 of rowItem
            set end of formattedLines to (midVal & us & sndVal & us & subjVal & us & repVal & us & dsVal)
        end repeat
        set AppleScript's text item delimiters to rs
        set resultText to formattedLines as text
        set AppleScript's text item delimiters to ""
        return resultText

        on cleanField(t)
            set s to t as text
            set s to my replaceText(s, character id 30, " ")
            set s to my replaceText(s, character id 31, " ")
            set s to my replaceText(s, return, " ")
            set s to my replaceText(s, linefeed, " ")
            return s
        end cleanField

        on replaceText(src, findStr, repStr)
            set AppleScript's text item delimiters to findStr
            set itemsList to text items of src
            set AppleScript's text item delimiters to repStr
            set outStr to itemsList as text
            set AppleScript's text item delimiters to ""
            return outStr
        end replaceText
        """
    }

    public func fetchRecentInboxHeaders(
        accountName: String,
        maxCount: Int,
        maxAgeHours: Int,
        skipIDs: [String] = []
    ) async throws -> [IncomingMessage] {
        guard Self.isMailRunning() else { throw MailBridgeError.mailNotRunning }
        let script = Self.fetchRecentInboxHeadersScript(
            accountName: accountName,
            maxCount: maxCount,
            skipIDs: skipIDs
        )
        let raw = try await runAppleScript(script)
        let cutoff = Date().addingTimeInterval(-Double(max(1, maxAgeHours)) * 3600)
        return Self.parseHeaderRecords(raw, accountName: accountName, cutoffDate: cutoff)
    }

    public static func parseHeaderRecords(
        _ raw: String,
        accountName: String,
        cutoffDate: Date? = nil
    ) -> [IncomingMessage] {
        let records = raw.components(separatedBy: recordSeparator).filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var messages: [IncomingMessage] = []
        for rec in records {
            let parts = rec.components(separatedBy: unitSeparator)
            guard parts.count >= 5 else { continue }
            let mid = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !mid.isEmpty else { continue }
            let receivedAt = parseAppleScriptDate(parts[4]) ?? Date()
            if let cutoffDate, receivedAt < cutoffDate {
                continue
            }
            let senderRaw = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedSender = SenderParser.parse(senderRaw)
            let subject = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
            let replied = parts[3].trimmingCharacters(in: .whitespacesAndNewlines) == "1"
            messages.append(
                IncomingMessage(
                    messageID: mid,
                    accountName: accountName,
                    senderRaw: senderRaw,
                    senderName: parsedSender.name,
                    senderEmail: parsedSender.email,
                    subject: subject.isEmpty ? "(No Subject)" : subject,
                    snippet: "",
                    receivedAt: receivedAt,
                    wasRepliedTo: replied
                )
            )
        }
        return messages
    }

    /// AppleScript lines (Claude #18c) that set `targetMsg` (or leave it missing value) by scanning the newest
    /// `scanCount` message ids of mailbox variable `boxVar`, with an optional `whose` fallback for boxes <= 500.
    static func findMessageBlock(boxVar: String, safeID: String, scanCount: Int = 250, allowWhoseFallback: Bool) -> String {
        let fallback = allowWhoseFallback ? """
        if targetMsg is missing value and totalMsgs <= 500 then
            set hits to (every message of \(boxVar) whose message id is "\(safeID)")
            if (count of hits) > 0 then set targetMsg to item 1 of hits
        end if
        """ : ""
        return """
        set targetMsg to missing value
        set totalMsgs to count of messages of \(boxVar)
        if totalMsgs > 0 then
            set scanCount to \(scanCount)
            if totalMsgs < scanCount then set scanCount to totalMsgs
            set startIdx to 1
            set endIdx to scanCount
            if totalMsgs > 1 then
                set firstDate to date received of (message 1 of \(boxVar))
                set lastDate to date received of (message totalMsgs of \(boxVar))
                if lastDate > firstDate then
                    set startIdx to totalMsgs - scanCount + 1
                    set endIdx to totalMsgs
                end if
            end if
            set msgIDs to message id of messages startIdx thru endIdx of \(boxVar)
            if class of msgIDs is not list then set msgIDs to {msgIDs}
            repeat with k from (count of msgIDs) to 1 by -1
                try
                    set mv to item k of msgIDs
                    if mv is not missing value and (mv as text) is "\(safeID)" then
                        set msgIdx to startIdx + k - 1
                        set targetMsg to message msgIdx of \(boxVar)
                        exit repeat
                    end if
                end try
            end repeat
        end if
        \(fallback)
        """
    }

    public static func fetchMessageSnippetScript(messageID: String, accountName: String) -> String {
        let safeAcct = escapeAppleScriptString(accountName)
        let safeID = escapeAppleScriptString(messageID)

        return """
        if application "Mail" is not running then return ""
        with timeout of 12 seconds
            tell application "Mail"
                set acct to account "\(safeAcct)"
                set targetBox to missing value
                try
                    set targetBox to mailbox "INBOX" of acct
                on error
                    try
                        set targetBox to mailbox "Inbox" of acct
                    end try
                end try
                if targetBox is missing value then return ""
                \(findMessageBlock(boxVar: "targetBox", safeID: safeID, allowWhoseFallback: true))
                if targetMsg is missing value then return ""
                set rawBody to ""
                try
                    set rawBody to (content of targetMsg as text)
                end try
                if (length of rawBody) > 700 then
                    return text 1 thru 700 of rawBody
                end if
                return rawBody
            end tell
        end timeout
        """
    }

    public enum SnippetResult: Sendable {
        case text(String)
        case notFound
        case failed(String)
    }

    public func fetchMessageSnippetResult(messageID: String, accountName: String) async -> SnippetResult {
        guard Self.isMailRunning() else { return .failed("Mail not running") }
        let script = Self.fetchMessageSnippetScript(messageID: messageID, accountName: accountName)

        do {
            let raw = try await runAppleScript(script)
            let cleaned = PromptBuilder.truncateSnippet(raw, limit: 700)
            return cleaned.isEmpty ? .notFound : .text(cleaned)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    public func fetchMessageSnippet(messageID: String, accountName: String) async -> String {
        if case .text(let snippet) = await fetchMessageSnippetResult(messageID: messageID, accountName: accountName) {
            return snippet
        }
        return ""
    }

    /// One AppleScript round-trip (Claude #14) that reads the newest 250 ids once and returns
    /// `id<US>body` records joined by RS for up to 25 wanted message ids.
    public static func fetchMessageSnippetsScript(messageIDs: [String], accountName: String, maxChars: Int = 700, mailboxName: String = "INBOX", authHeaderOnly: Bool = false) -> String {
        let safeAcct = escapeAppleScriptString(accountName)
        let mailboxLookup = mailboxLookupLines(mailboxName)
        let wanted = messageIDs.prefix(25).map { "\"\(escapeAppleScriptString($0))\"" }.joined(separator: ", ")
        return """
        if application "Mail" is not running then return ""
        set rs to character id 30
        set us to character id 31
        set wantedIDs to {\(wanted)}
        set outLines to {}
        with timeout of 60 seconds
            tell application "Mail"
                set acct to account "\(safeAcct)"
                set targetBox to missing value
                \(mailboxLookup)
                if targetBox is missing value then return ""
                set totalMsgs to count of messages of targetBox
                if totalMsgs is 0 then return ""
                set scanCount to 250
                if totalMsgs < scanCount then set scanCount to totalMsgs
                set startIdx to 1
                set endIdx to scanCount
                if totalMsgs > 1 then
                    set firstDate to date received of (message 1 of targetBox)
                    set lastDate to date received of (message totalMsgs of targetBox)
                    if lastDate > firstDate then
                        set startIdx to totalMsgs - scanCount + 1
                        set endIdx to totalMsgs
                    end if
                end if
                set msgIDs to message id of messages startIdx thru endIdx of targetBox
                if class of msgIDs is not list then set msgIDs to {msgIDs}
                set foundCount to 0
                repeat with k from (count of msgIDs) to 1 by -1
                    try
                        set mv to item k of msgIDs
                        if mv is not missing value then
                            set mid to (mv as text)
                            if wantedIDs contains mid then
                                set msgIdx to startIdx + k - 1
                                set bodyText to ""
                                try
                                    \(authHeaderOnly
                                        ? "set bodyText to (all headers of (message msgIdx of targetBox)) as text"
                                        : "set bodyText to (content of (message msgIdx of targetBox)) as text")
                                end try
                                if (length of bodyText) > \(maxChars) then set bodyText to text 1 thru \(maxChars) of bodyText
                                set end of outLines to (mid & us & bodyText)
                                set foundCount to foundCount + 1
                                if foundCount >= (count of wantedIDs) then exit repeat
                            end if
                        end if
                    end try
                end repeat
            end tell
        end timeout
        set cleaned to {}
        repeat with ln in outLines
            set end of cleaned to my stripRS(ln as text)
        end repeat
        set AppleScript's text item delimiters to rs
        set resultText to cleaned as text
        set AppleScript's text item delimiters to ""
        return resultText

        on stripRS(t)
            set AppleScript's text item delimiters to character id 30
            set parts to text items of t
            set AppleScript's text item delimiters to " "
            set outStr to parts as text
            set AppleScript's text item delimiters to ""
            return outStr
        end stripRS
        """
    }

    /// 1.5.15 Junk check: newest headers of a named mailbox received on/after `since`.
    public func fetchRecentHeaders(accountName: String, mailboxName: String, maxCount: Int, since: Date) async throws -> [IncomingMessage] {
        guard Self.isMailRunning() else { throw MailBridgeError.mailNotRunning }
        let script = Self.fetchRecentInboxHeadersScript(accountName: accountName, maxCount: maxCount, mailboxName: mailboxName)
        let raw = try await runAppleScript(script)
        return Self.parseHeaderRecords(raw, accountName: accountName, cutoffDate: since)
    }

    public func fetchMessageSnippets(messageIDs: [String], accountName: String) async throws -> [String: String] {
        try await fetchMessageSnippets(messageIDs: messageIDs, accountName: accountName, mailboxName: "INBOX")
    }

    /// 1.5.20 J2: messageID -> the receiving server's Authentication-Results lines, joined with "\n"
    /// (raw `all headers` read per matched message; Mail's per-header read repeats the first duplicate).
    public func fetchAuthenticationResults(messageIDs: [String], accountName: String, mailboxName: String) async throws -> [String: String] {
        guard !messageIDs.isEmpty else { return [:] }
        guard Self.isMailRunning() else { throw MailBridgeError.mailNotRunning }
        let raw = try await runAppleScript(Self.fetchMessageSnippetsScript(
            messageIDs: messageIDs, accountName: accountName, maxChars: 12000, mailboxName: mailboxName, authHeaderOnly: true))
        var out: [String: String] = [:]
        for rec in raw.components(separatedBy: Self.recordSeparator) {
            let parts = rec.components(separatedBy: Self.unitSeparator)
            guard parts.count >= 2 else { continue }
            let id = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let raw = parts.dropFirst().joined(separator: " ")
            let trusted = MailKitIncomingEvent.trustedAuthenticationResults(rawHeaders: raw)
            if !id.isEmpty, !trusted.isEmpty { out[id] = trusted.joined(separator: "\n") }
        }
        return out
    }

    /// messageID -> snippet (whitespace-collapsed, <= 700 chars). Missing keys = not found.
    public func fetchMessageSnippets(messageIDs: [String], accountName: String, mailboxName: String) async throws -> [String: String] {
        guard !messageIDs.isEmpty else { return [:] }
        guard Self.isMailRunning() else { throw MailBridgeError.mailNotRunning }
        let raw = try await runAppleScript(Self.fetchMessageSnippetsScript(messageIDs: messageIDs, accountName: accountName, mailboxName: mailboxName))
        var out: [String: String] = [:]
        for rec in raw.components(separatedBy: Self.recordSeparator) {
            let parts = rec.components(separatedBy: Self.unitSeparator)
            guard parts.count >= 2 else { continue }
            let id = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let body = PromptBuilder.truncateSnippet(parts.dropFirst().joined(separator: " "), limit: 700)
            if !id.isEmpty, !body.isEmpty { out[id] = body }
        }
        return out
    }

    public static func moveMessageScript(
        messageID: String,
        accountName: String,
        fromMailbox: String,
        toMailbox: String,
        scanWindow: Int = 250,
        timeoutSeconds: Int = 12
    ) -> String {
        let safeAcct = escapeAppleScriptString(accountName)
        let safeID = escapeAppleScriptString(messageID)
        let safeFrom = escapeAppleScriptString(fromMailbox)
        let safeTo = escapeAppleScriptString(toMailbox)
        let clampedWindow = max(10, min(500, scanWindow))
        let clampedTimeout = max(5, min(60, timeoutSeconds))

        return """
        if application "Mail" is not running then error "Mail.app is not running"
        with timeout of \(clampedTimeout) seconds
            tell application "Mail"
                set acct to account "\(safeAcct)"
                set srcBox to missing value
                try
                    set srcBox to mailbox "\(safeFrom)" of acct
                on error
                    if "\(safeFrom)" is "INBOX" then
                        try
                            set srcBox to mailbox "Inbox" of acct
                        end try
                    end if
                end try
                if srcBox is missing value then error "Source mailbox not found"
                set dstBox to missing value
                try
                    set dstBox to mailbox "\(safeTo)" of acct
                on error
                    if "\(safeTo)" is "INBOX" then
                        try
                            set dstBox to mailbox "Inbox" of acct
                        end try
                    else
                        set dstBox to make new mailbox with properties {name:"\(safeTo)"} at acct
                    end if
                end try
                if dstBox is missing value then error "Destination mailbox not available"

                \(findMessageBlock(boxVar: "srcBox", safeID: safeID, scanCount: clampedWindow, allowWhoseFallback: true))
                if targetMsg is missing value then error "Message not found in recent \(safeFrom)"
                move targetMsg to dstBox
            end tell
        end timeout
        """
    }

    public func moveMessage(
        messageID: String,
        accountName: String,
        fromMailbox: String,
        toMailbox: String,
        scanWindow: Int = 250,
        timeoutSeconds: Int = 12
    ) async throws {
        guard Self.isMailRunning() else { throw MailBridgeError.mailNotRunning }
        let script = Self.moveMessageScript(
            messageID: messageID,
            accountName: accountName,
            fromMailbox: fromMailbox,
            toMailbox: toMailbox,
            scanWindow: scanWindow,
            timeoutSeconds: timeoutSeconds
        )
        _ = try await runAppleScript(script)
    }

    public static func sentRecipientsScript(limit: Int = 300) -> String {
        let takeCount = max(1, min(limit, 500))
        return """
        set rs to character id 30
        set outList to {}
        with timeout of 45 seconds
            tell application "Mail"
                set sentBox to sent mailbox
                set totalMsgs to count of messages of sentBox
                if totalMsgs is 0 then return ""
                set takeCount to \(takeCount)
                if totalMsgs < takeCount then set takeCount to totalMsgs
                set startIdx to 1
                set endIdx to takeCount
                if totalMsgs > 1 then
                    set firstDate to date sent of (message 1 of sentBox)
                    set lastDate to date sent of (message totalMsgs of sentBox)
                    if lastDate > firstDate then
                        set startIdx to totalMsgs - takeCount + 1
                        set endIdx to totalMsgs
                    end if
                end if
                repeat with msgIdx from startIdx to endIdx
                    try
                        set m to message msgIdx of sentBox
                        repeat with r in (to recipients of m)
                            set end of outList to (address of r as text)
                        end repeat
                        repeat with r in (cc recipients of m)
                            set end of outList to (address of r as text)
                        end repeat
                    end try
                end repeat
            end tell
        end timeout
        set AppleScript's text item delimiters to rs
        set resultText to outList as text
        set AppleScript's text item delimiters to ""
        return resultText
        """
    }

    public func fetchSentRecipients(limit: Int = 300) async throws -> [String] {
        guard Self.isMailRunning() else { throw MailBridgeError.mailNotRunning }
        let raw = try await runAppleScript(Self.sentRecipientsScript(limit: limit))
        return raw.components(separatedBy: Self.recordSeparator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && $0.contains("@") }
    }

    public static func moveMessagesBatchScript(
        messageIDs: [String],
        accountName: String,
        fromMailbox: String,
        toMailbox: String,
        maxMoves: Int = 25,
        scanWindow: Int = 100,
        timeoutSeconds: Int = 25
    ) -> String {
        let safeAcct = escapeAppleScriptString(accountName)
        let safeFrom = escapeAppleScriptString(fromMailbox)
        let safeTo = escapeAppleScriptString(toMailbox)
        let escapedList = messageIDs.map { "\"\(escapeAppleScriptString($0))\"" }.joined(separator: ", ")
        let capMoves = max(1, min(maxMoves, 100))
        let clampedWindow = max(25, min(250, scanWindow))
        let clampedTimeout = max(10, min(60, timeoutSeconds))

        return """
        if application "Mail" is not running then return ""
        set rs to character id 30
        set wantedIDs to {\(escapedList)}
        set movedIDs to {}
        set movedCount to 0
        with timeout of \(clampedTimeout) seconds
            tell application "Mail"
                set acct to account "\(safeAcct)"
                set srcBox to missing value
                try
                    set srcBox to mailbox "\(safeFrom)" of acct
                on error
                    if "\(safeFrom)" is "INBOX" then
                        try
                            set srcBox to mailbox "Inbox" of acct
                        end try
                    end if
                end try
                if srcBox is missing value then error "Source mailbox not found"
                set dstBox to missing value
                try
                    set dstBox to mailbox "\(safeTo)" of acct
                on error
                    if "\(safeTo)" is "INBOX" then
                        try
                            set dstBox to mailbox "Inbox" of acct
                        end try
                    else
                        set dstBox to make new mailbox with properties {name:"\(safeTo)"} at acct
                    end if
                end try
                if dstBox is missing value then error "Destination mailbox not available"

                set totalMsgs to count of messages of srcBox
                if totalMsgs is 0 then return ""
                set scanCount to \(clampedWindow)
                if totalMsgs < scanCount then set scanCount to totalMsgs
                set startIdx to 1
                set endIdx to scanCount
                if totalMsgs > 1 then
                    set firstDate to date received of (message 1 of srcBox)
                    set lastDate to date received of (message totalMsgs of srcBox)
                    if lastDate > firstDate then
                        set startIdx to totalMsgs - scanCount + 1
                        set endIdx to totalMsgs
                    end if
                end if
                set msgIDs to message id of messages startIdx thru endIdx of srcBox
                if class of msgIDs is not list then set msgIDs to {msgIDs}
                repeat with k from (count of msgIDs) to 1 by -1
                    try
                        set mv to item k of msgIDs
                        if mv is not missing value then
                            set mid to (mv as text)
                            if wantedIDs contains mid then
                                set msgIdx to startIdx + k - 1
                                move (message msgIdx of srcBox) to dstBox
                                set end of movedIDs to mid
                                set movedCount to movedCount + 1
                                if movedCount >= \(capMoves) then exit repeat
                            end if
                        end if
                    end try
                end repeat
            end tell
        end timeout
        set AppleScript's text item delimiters to rs
        set resultText to movedIDs as text
        set AppleScript's text item delimiters to ""
        return resultText
        """
    }

    public func moveMessagesBatch(
        messageIDs: [String],
        accountName: String,
        fromMailbox: String,
        toMailbox: String,
        maxMoves: Int = 25,
        scanWindow: Int = 100,
        timeoutSeconds: Int = 25
    ) async throws -> [String] {
        guard !messageIDs.isEmpty else { return [] }
        guard Self.isMailRunning() else { throw MailBridgeError.mailNotRunning }
        let script = Self.moveMessagesBatchScript(
            messageIDs: messageIDs,
            accountName: accountName,
            fromMailbox: fromMailbox,
            toMailbox: toMailbox,
            maxMoves: maxMoves,
            scanWindow: scanWindow,
            timeoutSeconds: timeoutSeconds
        )
        let raw = try await runAppleScript(script)
        return raw.components(separatedBy: Self.recordSeparator).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public static func openMessageScript(messageID: String, accountName: String, mailboxName: String) -> String {
        let safeAcct = escapeAppleScriptString(accountName)
        let safeID = escapeAppleScriptString(messageID)
        let safeBox = escapeAppleScriptString(mailboxName)

        return """
        with timeout of 25 seconds
            tell application "Mail"
                set acct to account "\(safeAcct)"
                set mb to missing value
                try
                    set mb to mailbox "\(safeBox)" of acct
                on error
                    try
                        set mb to mailbox "INBOX" of acct
                    on error
                        try
                            set mb to mailbox "Inbox" of acct
                        end try
                    end try
                end try
                if mb is missing value then error "Mailbox not found"
                \(findMessageBlock(boxVar: "mb", safeID: safeID, allowWhoseFallback: false))
                if targetMsg is not missing value then
                    open targetMsg
                    activate
                end if
            end tell
        end timeout
        """
    }

    public func openMessage(messageID: String, accountName: String, mailboxName: String) async throws {
        guard Self.isMailRunning() else { throw MailBridgeError.mailNotRunning }
        let script = Self.openMessageScript(messageID: messageID, accountName: accountName, mailboxName: mailboxName)
        _ = try await runAppleScript(script)
    }

    private func runAppleScript(_ source: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            Self.scriptQueue.async {
                guard let appleScript = NSAppleScript(source: source) else {
                    continuation.resume(throwing: MailBridgeError.scriptFailed("Could not compile AppleScript"))
                    return
                }
                var errorInfo: NSDictionary?
                let descriptor = appleScript.executeAndReturnError(&errorInfo)
                if let errorInfo {
                    let msg = (errorInfo[NSAppleScript.errorMessage] as? String)
                        ?? (errorInfo[NSAppleScript.errorBriefMessage] as? String)
                        ?? "Mail scripting failed"
                    continuation.resume(throwing: MailBridgeError.scriptFailed(msg))
                } else {
                    continuation.resume(returning: descriptor.stringValue ?? "")
                }
            }
        }
    }
}
