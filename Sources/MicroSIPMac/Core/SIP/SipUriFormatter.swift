import Foundation

public enum SipUriFormatter: Sendable {
    private static let dialCharactersToStrip: Set<Character> = ["-", "(", ")", ".", "/"]

    /// Strips whitespace and common PSTN formatting characters (`-`, `(`, `)`, `.`, `/`)
    /// while preserving leading `+`, `*`, `#`, digits, and other dialable characters.
    public static func sanitize(_ raw: String) -> String {
        var result = String()
        result.reserveCapacity(raw.count)
        for char in raw {
            if char.isWhitespace || char.isNewline || dialCharactersToStrip.contains(char) {
                continue
            }
            result.append(char)
        }
        return result
    }

    /// Builds a normalized SIP dial URI from user input.
    ///
    /// - Returns: A ready-to-dial SIP URI, or `nil` if the input is empty, malformed,
    ///   or requires an account domain that is not available.
    public static func buildDialURI(
        input: String,
        account: SipAccount?,
        useLocalAccount: Bool
    ) -> String? {
        var trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Unwrap enclosing angle brackets if the user pasted `<sip:...>`.
        if trimmed.hasPrefix("<"), trimmed.hasSuffix(">"), trimmed.count > 2 {
            let inner = String(trimmed.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if hasSipScheme(inner) {
                trimmed = inner
            }
        }

        // Case 1: Explicit `sip:` or `sips:` URI — preserve without double-wrapping.
        if hasSipScheme(trimmed) {
            guard !containsWhitespace(trimmed) else { return nil }
            let schemeLen = trimmed.lowercased().hasPrefix("sips:") ? 5 : 4
            let remainder = String(trimmed.dropFirst(schemeLen))
            guard isValidSipRemainder(remainder) else { return nil }
            return appendTransportIfNeeded(
                to: trimmed,
                account: account,
                useLocalAccount: useLocalAccount
            )
        }

        // Case 2: Bare `user@host[:port][;params]` — prepend `sip:`.
        if trimmed.contains("@") {
            guard !containsWhitespace(trimmed) else { return nil }
            guard isValidUserAtHost(trimmed) else { return nil }
            let uri = "sip:\(trimmed)"
            return appendTransportIfNeeded(
                to: uri,
                account: account,
                useLocalAccount: useLocalAccount
            )
        }

        // Case 3: PSTN number, extension, or feature code — sanitize and attach account domain.
        let sanitized = sanitize(trimmed)
        guard !sanitized.isEmpty else { return nil }

        // Local peer-to-peer mode has no registrar domain, so bare numbers cannot be routed.
        guard !useLocalAccount,
              let account,
              !account.effectiveDomain.isEmpty else {
            return nil
        }

        let domain = account.effectiveDomain
        let uri = "sip:\(sanitized)@\(domain)"
        return appendTransportIfNeeded(
            to: uri,
            account: account,
            useLocalAccount: false
        )
    }

    /// Combines a call-pickup prefix (for example `**`) with a sanitized target extension
    /// and constructs a dialable SIP URI for the active account.
    public static func buildPickupURI(
        target: String,
        prefix: String,
        account: SipAccount?
    ) -> String? {
        let cleanPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let extractedTarget = target.contains("@") || hasSipScheme(target)
            ? extractDisplayNumber(from: target)
            : target
        let cleanTarget = sanitize(extractedTarget)
        guard !cleanTarget.isEmpty else { return nil }

        let combined = "\(cleanPrefix)\(cleanTarget)"
        return buildDialURI(input: combined, account: account, useLocalAccount: false)
    }

    /// Extracts the user/number portion from a SIP address or URI.
    ///
    /// Examples:
    /// - `"Alice" <sip:101@pbx.local;transport=tcp>` -> `"101"`
    /// - `sip:101@10.0.0.5` -> `"101"`
    /// - `101@pbx.local` -> `"101"`
    public static func extractDisplayNumber(from sipURI: String) -> String {
        let trimmed = sipURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var working = trimmed
        if let openBracket = working.firstIndex(of: "<"),
           let closeBracket = working[openBracket...].firstIndex(of: ">"),
           openBracket < closeBracket {
            let afterOpen = working.index(after: openBracket)
            working = String(working[afterOpen..<closeBracket])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let lower = working.lowercased()
        if lower.hasPrefix("sips:") {
            working = String(working.dropFirst(5))
        } else if lower.hasPrefix("sip:") {
            working = String(working.dropFirst(4))
        }

        // Strip SIP headers (`?...`).
        if let queryIndex = working.firstIndex(of: "?") {
            working = String(working[..<queryIndex])
        }

        // If `@` is present, extract the user portion before `@`.
        if let atIndex = working.firstIndex(of: "@") {
            var userPart = String(working[..<atIndex])
            // Strip optional `:password` or `;user-param` inside userinfo.
            if let semiIndex = userPart.firstIndex(of: ";") {
                userPart = String(userPart[..<semiIndex])
            }
            if let colonIndex = userPart.firstIndex(of: ":") {
                userPart = String(userPart[..<colonIndex])
            }
            return userPart.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Otherwise strip URI parameters (`;...`).
        if let semiIndex = working.firstIndex(of: ";") {
            working = String(working[..<semiIndex])
        }

        return working.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extracts the optional display name preceding `<sip:...>` if present.
    ///
    /// Example: `"Alice" <sip:101@pbx.local;transport=tcp>` -> `"Alice"`.
    public static func extractDisplayName(from sipURI: String) -> String? {
        let trimmed = sipURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let openBracket = trimmed.firstIndex(of: "<"),
              let closeBracket = trimmed[openBracket...].firstIndex(of: ">"),
              openBracket < closeBracket else {
            return nil
        }

        var prefix = String(trimmed[..<openBracket])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty else { return nil }

        if prefix.hasPrefix("\""), prefix.hasSuffix("\""), prefix.count >= 2 {
            prefix = String(prefix.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return prefix.isEmpty ? nil : prefix
    }

    // MARK: - Private Helpers

    private static func hasSipScheme(_ value: String) -> Bool {
        let lower = value.lowercased()
        return lower.hasPrefix("sip:") || lower.hasPrefix("sips:")
    }

    private static func containsWhitespace(_ value: String) -> Bool {
        value.contains { $0.isWhitespace || $0.isNewline }
    }

    private static func isValidSipRemainder(_ remainder: String) -> Bool {
        let beforeHeaders = remainder.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let beforeParams = beforeHeaders.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard !beforeParams.isEmpty else { return false }

        if beforeParams.contains("@") {
            return isValidUserAtHost(beforeParams)
        }
        // Host-only SIP URI (e.g. `sip:10.0.0.5:5060`), must not start with `:`.
        return !beforeParams.hasPrefix(":")
    }

    private static func isValidUserAtHost(_ value: String) -> Bool {
        let beforeHeaders = value.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let beforeParams = beforeHeaders.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let parts = beforeParams.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let user = parts[0]
        let host = parts[1]
        return !user.isEmpty && !host.isEmpty && !host.hasPrefix(":")
    }

    private static func hasTransportParameter(_ uri: String) -> Bool {
        let beforeHeaders = uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? uri
        return beforeHeaders.lowercased().range(of: ";transport=") != nil
    }

    private static func appendTransportIfNeeded(
        to uri: String,
        account: SipAccount?,
        useLocalAccount: Bool
    ) -> String {
        guard !useLocalAccount, let account else { return uri }

        let suffix: String
        switch account.transport {
        case .udp:
            return uri
        case .tcp:
            suffix = ";transport=tcp"
        case .tls:
            suffix = ";transport=tls"
        }

        guard !hasTransportParameter(uri) else { return uri }

        if let queryIndex = uri.firstIndex(of: "?") {
            var copy = uri
            copy.insert(contentsOf: suffix, at: queryIndex)
            return copy
        }
        return uri + suffix
    }
}
