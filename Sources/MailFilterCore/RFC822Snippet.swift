import Foundation

public enum RFC822Snippet {
    /// Extracts a clean plain-text snippet (up to `limit` characters) from raw RFC822 message data.
    /// Never throws; returns `""` on malformed or unreadable payloads.
    public static func extract(from rawData: Data, limit: Int = 700) -> String {
        guard !rawData.isEmpty else { return "" }
        let head = rawData.prefix(256 * 1024)
        let raw = String(data: head, encoding: .utf8) ?? String(data: head, encoding: .isoLatin1) ?? ""
        guard !raw.isEmpty else { return "" }
        let extracted = extractPart(from: raw, depth: 0)
        return PromptBuilder.truncateSnippet(extracted, limit: limit)
    }

    private static func extractPart(from raw: String, depth: Int) -> String {
        guard depth <= 4 else { return "" }
        let (headers, body) = splitHeadersAndBody(raw)
        let contentType = headers["content-type"] ?? "text/plain"
        let encoding = (headers["content-transfer-encoding"] ?? "7bit").lowercased()
        let lowerCT = contentType.lowercased()

        if lowerCT.contains("multipart/"), let boundary = extractBoundary(from: contentType) {
            let parts = splitMultipartBody(body, boundary: boundary)
            var htmlFallback = ""
            for part in parts {
                let (partHeaders, _) = splitHeadersAndBody(part)
                let partCT = (partHeaders["content-type"] ?? "text/plain").lowercased()
                let text = extractPart(from: part, depth: depth + 1)
                if text.isEmpty { continue }
                if partCT.contains("text/plain") {
                    return text
                }
                if htmlFallback.isEmpty {
                    htmlFallback = text
                }
            }
            return htmlFallback
        }

        let decoded = decodeBody(body, transferEncoding: encoding)
        if lowerCT.contains("text/html") {
            return stripHTML(decoded)
        }
        if lowerCT.contains("text/plain") || !lowerCT.contains("/") || lowerCT.hasPrefix("text/") {
            return decoded
        }
        return ""
    }

    private static func splitHeadersAndBody(_ raw: String) -> ([String: String], String) {
        let headerBlock: String
        let body: String
        if let range = raw.range(of: "\r\n\r\n") {
            headerBlock = String(raw[..<range.lowerBound])
            body = String(raw[range.upperBound...])
        } else if let range = raw.range(of: "\n\n") {
            headerBlock = String(raw[..<range.lowerBound])
            body = String(raw[range.upperBound...])
        } else {
            return ([:], raw)
        }

        // Unfold RFC822 folded header lines (\r\n[ \t]+ or \n[ \t]+ -> single space).
        let unfolded = headerBlock
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n[ \\t]+", with: " ", options: .regularExpression)

        var headers: [String: String] = [:]
        for line in unfolded.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty, headers[key] == nil {
                headers[key] = val
            }
        }
        return (headers, body)
    }

    private static func extractBoundary(from contentType: String) -> String? {
        let pattern = #"boundary\s*=\s*(?:"([^"]+)"|([^;\s]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let nsRange = NSRange(contentType.startIndex..<contentType.endIndex, in: contentType)
        guard let match = regex.firstMatch(in: contentType, range: nsRange) else { return nil }
        for group in 1...2 {
            let r = match.range(at: group)
            if r.location != NSNotFound, let swiftRange = Range(r, in: contentType) {
                let b = String(contentType[swiftRange])
                if !b.isEmpty { return b }
            }
        }
        return nil
    }

    private static func splitMultipartBody(_ body: String, boundary: String) -> [String] {
        let marker = "--" + boundary
        let sections = body.components(separatedBy: marker)
        var parts: [String] = []
        // Skip preamble (index 0) and epilogue after closing `--`.
        for section in sections.dropFirst() {
            if section.hasPrefix("--") { break }
            var cleaned = section
            if cleaned.hasPrefix("\r\n") {
                cleaned.removeFirst(2)
            } else if cleaned.hasPrefix("\n") {
                cleaned.removeFirst(1)
            }
            if !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parts.append(cleaned)
            }
        }
        return parts
    }

    private static func decodeBody(_ body: String, transferEncoding: String) -> String {
        if transferEncoding.contains("quoted-printable") {
            return decodeQuotedPrintable(body)
        }
        if transferEncoding.contains("base64") {
            let cleaned = body.components(separatedBy: .whitespacesAndNewlines).joined()
            if let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) {
                return String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1)
                    ?? ""
            }
        }
        return body
    }

    private static func decodeQuotedPrintable(_ input: String) -> String {
        let softUnwrapped = input
            .replacingOccurrences(of: "=\r\n", with: "")
            .replacingOccurrences(of: "=\n", with: "")
        var bytes: [UInt8] = []
        bytes.reserveCapacity(softUnwrapped.utf8.count)

        let chars = Array(softUnwrapped.utf8)
        var i = 0
        while i < chars.count {
            if chars[i] == 0x3D /* '=' */, i + 2 < chars.count,
               let hi = hexValue(chars[i + 1]),
               let lo = hexValue(chars[i + 2]) {
                bytes.append((hi << 4) | lo)
                i += 3
            } else {
                bytes.append(chars[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }

    private static func stripHTML(_ html: String) -> String {
        var text = html
        text = text.replacingOccurrences(
            of: #"(?is)<style\b[^>]*>.*?</style>"#,
            with: " ",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"(?is)<script\b[^>]*>.*?</script>"#,
            with: " ",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"<[^>]+>"#,
            with: " ",
            options: .regularExpression
        )
        let entities: [(String, String)] = [
            ("&nbsp;", " "),
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
        ]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement, options: .caseInsensitive)
        }
        return text
    }
}
