import Foundation
import Observation

public enum SipLogDirection: String, Sendable {
    case tx
    case rx
    case system
}

public enum SipLogFilter: String, CaseIterable, Sendable, Identifiable {
    case all
    case signalingOnly
    case inviteCalls
    case register
    case errors

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "All"
        case .signalingOnly: return "SIP Only"
        case .inviteCalls: return "INVITE / Calls"
        case .register: return "REGISTER"
        case .errors: return "Errors"
        }
    }
}

public struct SipLogEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let level: Int
    public let direction: SipLogDirection
    public let isSipPacket: Bool
    public let methodOrStatus: String?
    public let statusCode: Int?
    public let callID: String?
    public let summary: String
    public let rawText: String

    public init(
        id: UUID = UUID(),
        timestamp: Date,
        level: Int,
        direction: SipLogDirection,
        isSipPacket: Bool,
        methodOrStatus: String?,
        statusCode: Int?,
        callID: String?,
        summary: String,
        rawText: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.direction = direction
        self.isSipPacket = isSipPacket
        self.methodOrStatus = methodOrStatus
        self.statusCode = statusCode
        self.callID = callID
        self.summary = summary
        self.rawText = rawText
    }
}

public enum SipLogParser: Sendable {
    private static let sipMethods: Set<String> = [
        "INVITE", "REGISTER", "BYE", "CANCEL", "ACK",
        "OPTIONS", "REFER", "NOTIFY", "SUBSCRIBE", "MESSAGE",
        "UPDATE", "PRACK", "INFO"
    ]

    public static func parse(level: Int, rawText: String, timestamp: Date = Date()) -> SipLogEntry {
        let lines = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        let direction = detectDirection(in: lines)
        var isSipPacket = rawText.contains("--begin msg--") || rawText.contains("--end msg--")
        var hasParsedStartLine = false
        var methodOrStatus: String?
        var statusCode: Int?
        var fallbackMethodOrStatus: String?
        var fallbackStatusCode: Int?
        var requestTarget: String?
        var callID: String?
        var cseqMethod: String?

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            // Detect PJSIP transport framing header (e.g. `TX 842 bytes Request msg INVITE/cseq=1 ...`).
            if let framing = parsePjsipFramingLine(line) {
                isSipPacket = true
                if fallbackMethodOrStatus == nil {
                    fallbackMethodOrStatus = framing.methodOrStatus
                }
                if fallbackStatusCode == nil {
                    fallbackStatusCode = framing.statusCode
                }
                if cseqMethod == nil {
                    cseqMethod = framing.cseqMethod
                }
            }

            // Detect SIP response start-line (`SIP/2.0 401 Unauthorized` or `RX SIP/2.0 401 Unauthorized`).
            if !hasParsedStartLine, let response = parseSipResponseLine(line) {
                isSipPacket = true
                hasParsedStartLine = true
                statusCode = response.code
                methodOrStatus = response.reason.isEmpty
                    ? "\(response.code)"
                    : "\(response.code) \(response.reason)"
            }

            // Detect SIP request start-line (`INVITE sip:101@pbx SIP/2.0` or `TX INVITE sip:101@pbx`).
            if !hasParsedStartLine, let request = parseSipRequestLine(line) {
                isSipPacket = true
                hasParsedStartLine = true
                methodOrStatus = request.method
                requestTarget = request.target
            }

            // Extract Call-ID header (`Call-ID:` or compact `i:`).
            if callID == nil, let extractedCallID = parseCallIDHeader(line, allowCompact: isSipPacket) {
                callID = extractedCallID
            }

            // Extract CSeq method (`CSeq: 123 REGISTER`).
            if cseqMethod == nil, let extractedCSeq = parseCSeqMethod(line) {
                cseqMethod = extractedCSeq
            }
        }

        if !hasParsedStartLine {
            methodOrStatus = fallbackMethodOrStatus
            statusCode = fallbackStatusCode
        }

        if direction != .system && (methodOrStatus != nil || statusCode != nil || callID != nil) {
            isSipPacket = true
        }

        let summary = buildSummary(
            direction: direction,
            isSipPacket: isSipPacket,
            methodOrStatus: methodOrStatus,
            statusCode: statusCode,
            requestTarget: requestTarget,
            cseqMethod: cseqMethod,
            lines: lines
        )

        return SipLogEntry(
            timestamp: timestamp,
            level: level,
            direction: direction,
            isSipPacket: isSipPacket,
            methodOrStatus: methodOrStatus,
            statusCode: statusCode,
            callID: callID,
            summary: summary,
            rawText: rawText
        )
    }

    // MARK: - Internal Helpers for Filtering

    static func extractCSeqMethod(from rawText: String) -> String? {
        let lines = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if let method = parseCSeqMethod(line) {
                return method
            }
            if let framing = parsePjsipFramingLine(line), let method = framing.cseqMethod {
                return method
            }
        }
        return nil
    }

    // MARK: - Private Parsing Helpers

    private static func detectDirection(in lines: [String]) -> SipLogDirection {
        for rawLine in lines.prefix(3) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if matchesDirectionToken(line, token: "TX") {
                return .tx
            }
            if matchesDirectionToken(line, token: "RX") {
                return .rx
            }
        }
        return .system
    }

    private static func matchesDirectionToken(_ line: String, token: String) -> Bool {
        // Matches PJSIP `.TX 842 bytes`, `TX 842 bytes`, `TX INVITE ...`, `TX SIP/2.0 ...`
        let markers = ["\(token) ", ".\(token) ", " \(token) "]
        for marker in markers {
            guard let range = line.range(of: marker) else { continue }
            if marker == "\(token) " && range.lowerBound != line.startIndex {
                continue
            }
            let after = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if after.hasPrefix("SIP/2.0") || after.contains("bytes") {
                return true
            }
            if let firstWord = after.split(separator: " ", maxSplits: 1).first,
               sipMethods.contains(String(firstWord).uppercased()) {
                return true
            }
        }
        return false
    }

    private struct PjsipFramingInfo {
        let methodOrStatus: String?
        let statusCode: Int?
        let cseqMethod: String?
    }

    private static func parsePjsipFramingLine(_ line: String) -> PjsipFramingInfo? {
        if let reqRange = line.range(of: "Request msg ") {
            let tail = line[reqRange.upperBound...]
            let token = tail.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
            let method = token.split(separator: "/", maxSplits: 1).first.map(String.init)?.uppercased()
            if let method, sipMethods.contains(method) {
                return PjsipFramingInfo(methodOrStatus: method, statusCode: nil, cseqMethod: method)
            }
            return PjsipFramingInfo(methodOrStatus: nil, statusCode: nil, cseqMethod: nil)
        }

        if let respRange = line.range(of: "Response msg ") {
            let tail = line[respRange.upperBound...]
            let token = tail.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
            let parts = token.split(separator: "/")
            let code = parts.first.flatMap { Int($0) }
            let method: String? = parts.count > 1 ? String(parts[1]).uppercased() : nil
            let validMethod = method.flatMap { sipMethods.contains($0) ? $0 : nil }
            let statusStr = code.map { String($0) }
            return PjsipFramingInfo(methodOrStatus: statusStr, statusCode: code, cseqMethod: validMethod)
        }

        return nil
    }

    private static func parseSipResponseLine(_ line: String) -> (code: Int, reason: String)? {
        let candidate: Substring
        if line.hasPrefix("SIP/2.0 ") {
            candidate = line.dropFirst("SIP/2.0 ".count)
        } else if line.hasPrefix("TX SIP/2.0 ") {
            candidate = line.dropFirst("TX SIP/2.0 ".count)
        } else if line.hasPrefix("RX SIP/2.0 ") {
            candidate = line.dropFirst("RX SIP/2.0 ".count)
        } else {
            return nil
        }

        let trimmed = candidate.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let codeToken = parts.first,
              codeToken.count == 3,
              let code = Int(codeToken),
              (100...699).contains(code) else {
            return nil
        }
        let reason = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
        return (code, reason)
    }

    private static func parseSipRequestLine(_ line: String) -> (method: String, target: String?)? {
        var working = line
        if working.hasPrefix("TX ") {
            working = String(working.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        } else if working.hasPrefix("RX ") {
            working = String(working.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        }

        let tokens = working.split(separator: " ", omittingEmptySubsequences: true)
        guard tokens.count >= 2 else { return nil }

        let first = String(tokens[0])
        guard sipMethods.contains(first) else { return nil }

        let second = String(tokens[1])
        let secondLower = second.lowercased()
        let hasSipTarget = secondLower.hasPrefix("sip:") || secondLower.hasPrefix("sips:") || secondLower.hasPrefix("tel:")
        let hasSipVersion = tokens.count >= 3 && tokens[2].uppercased().hasPrefix("SIP/")

        guard hasSipTarget || hasSipVersion else { return nil }
        return (first, second)
    }

    private static func parseCallIDHeader(_ line: String, allowCompact: Bool) -> String? {
        let lower = line.lowercased()
        if lower.hasPrefix("call-id:") {
            let value = String(line.dropFirst("call-id:".count)).trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        if allowCompact, lower.hasPrefix("i:") {
            let value = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        return nil
    }

    private static func parseCSeqMethod(_ line: String) -> String? {
        let lower = line.lowercased()
        guard lower.hasPrefix("cseq:") else { return nil }
        let value = String(line.dropFirst("cseq:".count)).trimmingCharacters(in: .whitespaces)
        let parts = value.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[1]).uppercased()
        return sipMethods.contains(method) ? method : nil
    }

    private static func buildSummary(
        direction: SipLogDirection,
        isSipPacket: Bool,
        methodOrStatus: String?,
        statusCode: Int?,
        requestTarget: String?,
        cseqMethod: String?,
        lines: [String]
    ) -> String {
        if isSipPacket, let methodOrStatus {
            let dirPrefix: String
            switch direction {
            case .tx: dirPrefix = "TX "
            case .rx: dirPrefix = "RX "
            case .system: dirPrefix = ""
            }

            if statusCode != nil {
                if let cseqMethod {
                    return "\(dirPrefix)\(methodOrStatus) (\(cseqMethod))"
                }
                return "\(dirPrefix)\(methodOrStatus)"
            }

            if let requestTarget {
                return "\(dirPrefix)\(methodOrStatus) \(requestTarget)"
            }
            return "\(dirPrefix)\(methodOrStatus)"
        }

        let firstLine = lines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? ""
        return firstLine
    }
}

@Observable
@MainActor
public final class SipLogStore {
    private static let callSignalingMethods: Set<String> = [
        "INVITE", "ACK", "BYE", "CANCEL", "REFER", "UPDATE", "PRACK", "INFO"
    ]

    public private(set) var entries: [SipLogEntry] = []
    public let maxEntries: Int
    public var filter: SipLogFilter = .all
    public var searchText: String = ""
    public var isPaused: Bool = false {
        didSet {
            if !isPaused {
                flushPendingEntries()
            }
        }
    }

    private var pendingEntries: [SipLogEntry] = []

    public var pendingCount: Int {
        pendingEntries.count
    }

    public init(maxEntries: Int = 5000) {
        self.maxEntries = max(1, maxEntries)
    }

    public var filteredEntries: [SipLogEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        return entries.filter { entry in
            guard matchesFilter(entry, filter: filter) else { return false }
            guard !query.isEmpty else { return true }

            if entry.summary.localizedCaseInsensitiveContains(query) { return true }
            if entry.rawText.localizedCaseInsensitiveContains(query) { return true }
            if let callID = entry.callID, callID.localizedCaseInsensitiveContains(query) { return true }
            if let methodOrStatus = entry.methodOrStatus, methodOrStatus.localizedCaseInsensitiveContains(query) { return true }
            return false
        }
    }

    public func setPaused(_ paused: Bool) {
        isPaused = paused
    }

    public func append(level: Int, rawText: String, timestamp: Date = Date()) {
        let entry = SipLogParser.parse(level: level, rawText: rawText, timestamp: timestamp)
        if isPaused {
            pendingEntries.append(entry)
            if pendingEntries.count > maxEntries {
                pendingEntries.removeFirst(pendingEntries.count - maxEntries)
            }
        } else {
            entries.append(entry)
            if entries.count > maxEntries {
                entries.removeFirst(entries.count - maxEntries)
            }
        }
    }

    public func clear() {
        entries.removeAll()
        pendingEntries.removeAll()
    }

    public func exportLogText() -> String {
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return entries.map { entry in
            let ts = entry.timestamp.formatted(style)
            let dir = entry.direction.rawValue.uppercased()
            return "[\(ts)] [\(dir)] [L\(entry.level)] \(entry.rawText)"
        }.joined(separator: "\n")
    }

    // MARK: - Private Helpers

    private func flushPendingEntries() {
        guard !pendingEntries.isEmpty else { return }
        entries.append(contentsOf: pendingEntries)
        pendingEntries.removeAll()
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
    }

    private func matchesFilter(_ entry: SipLogEntry, filter: SipLogFilter) -> Bool {
        switch filter {
        case .all:
            return true
        case .signalingOnly:
            return entry.isSipPacket
        case .inviteCalls:
            guard entry.isSipPacket else { return false }
            if let method = entry.methodOrStatus?.uppercased(),
               Self.callSignalingMethods.contains(method) {
                return true
            }
            if let cseq = SipLogParser.extractCSeqMethod(from: entry.rawText),
               Self.callSignalingMethods.contains(cseq) {
                return true
            }
            return false
        case .register:
            guard entry.isSipPacket else { return false }
            if entry.methodOrStatus?.uppercased() == "REGISTER" {
                return true
            }
            if SipLogParser.extractCSeqMethod(from: entry.rawText) == "REGISTER" {
                return true
            }
            return false
        case .errors:
            if let code = entry.statusCode, code >= 400 {
                return true
            }
            return entry.level <= 2
        }
    }
}
