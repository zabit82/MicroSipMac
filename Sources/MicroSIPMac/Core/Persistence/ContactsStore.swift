import Foundation
import SQLite3

public struct ContactItem: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var name: String
    public var number: String
    public var notes: String
    public var starred: Bool

    public init(
        id: Int64 = 0,
        name: String,
        number: String,
        notes: String = "",
        starred: Bool = false
    ) {
        self.id = id
        self.name = name
        self.number = number
        self.notes = notes
        self.starred = starred
    }
}

public actor ContactsStore {
    private let connection: SQLiteConnection

    public init(databaseURL: URL) throws {
        self.connection = try SQLiteConnection(databaseURL: databaseURL)
        try connection.execute(
            """
            CREATE TABLE IF NOT EXISTS contacts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL DEFAULT '',
                number TEXT NOT NULL DEFAULT '',
                notes TEXT NOT NULL DEFAULT '',
                starred INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS idx_contacts_number
                ON contacts (number);
            CREATE INDEX IF NOT EXISTS idx_contacts_starred_name
                ON contacts (starred DESC, name COLLATE NOCASE ASC);
            """
        )
    }

    @discardableResult
    public func upsert(_ contact: ContactItem) throws -> Int64 {
        if contact.id == 0 {
            let sql = """
                INSERT INTO contacts (name, number, notes, starred)
                VALUES (?, ?, ?, ?)
                RETURNING id;
                """
            let statement = try connection.prepare(sql)
            defer { sqlite3_finalize(statement) }

            SQLiteConnection.bindText(statement, index: 1, value: contact.name)
            SQLiteConnection.bindText(statement, index: 2, value: contact.number)
            SQLiteConnection.bindText(statement, index: 3, value: contact.notes)
            sqlite3_bind_int(statement, 4, contact.starred ? 1 : 0)

            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw SQLiteError.stepFailed(connection.lastErrorMessage)
            }
            return sqlite3_column_int64(statement, 0)
        } else {
            let sql = """
                INSERT INTO contacts (id, name, number, notes, starred)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    number = excluded.number,
                    notes = excluded.notes,
                    starred = excluded.starred
                RETURNING id;
                """
            let statement = try connection.prepare(sql)
            defer { sqlite3_finalize(statement) }

            sqlite3_bind_int64(statement, 1, contact.id)
            SQLiteConnection.bindText(statement, index: 2, value: contact.name)
            SQLiteConnection.bindText(statement, index: 3, value: contact.number)
            SQLiteConnection.bindText(statement, index: 4, value: contact.notes)
            sqlite3_bind_int(statement, 5, contact.starred ? 1 : 0)

            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw SQLiteError.stepFailed(connection.lastErrorMessage)
            }
            return sqlite3_column_int64(statement, 0)
        }
    }

    public func fetchAll(search: String = "") throws -> [ContactItem] {
        let sql = """
            SELECT id, name, number, notes, starred
            FROM contacts
            ORDER BY starred DESC, name COLLATE NOCASE ASC, id ASC;
            """
        let statement = try connection.prepare(sql)
        defer { sqlite3_finalize(statement) }

        var items: [ContactItem] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_ROW {
                let id = sqlite3_column_int64(statement, 0)
                let name = SQLiteConnection.columnString(statement, index: 1)
                let number = SQLiteConnection.columnString(statement, index: 2)
                let notes = SQLiteConnection.columnString(statement, index: 3)
                let starred = sqlite3_column_int(statement, 4) != 0

                items.append(
                    ContactItem(
                        id: id,
                        name: name,
                        number: number,
                        notes: notes,
                        starred: starred
                    )
                )
            } else if status == SQLITE_DONE {
                break
            } else {
                throw SQLiteError.stepFailed(connection.lastErrorMessage)
            }
        }

        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return items
        }

        return items.filter { item in
            item.name.localizedCaseInsensitiveContains(trimmed)
                || item.number.localizedCaseInsensitiveContains(trimmed)
                || item.notes.localizedCaseInsensitiveContains(trimmed)
        }
    }

    public func delete(id: Int64) throws {
        let statement = try connection.prepare("DELETE FROM contacts WHERE id = ?;")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, id)
        let status = sqlite3_step(statement)
        guard status == SQLITE_DONE else {
            throw SQLiteError.stepFailed(connection.lastErrorMessage)
        }
    }

    public func resolveName(forNumber number: String) throws -> String? {
        let trimmedInput = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else {
            return nil
        }

        let contacts = try fetchAll()
        guard !contacts.isEmpty else {
            return nil
        }

        let candidates = Self.lookupCandidates(for: trimmedInput)

        // 1. Exact trimmed match (case-insensitive)
        for candidate in candidates {
            if let match = contacts.first(where: {
                let stored = $0.number.trimmingCharacters(in: .whitespacesAndNewlines)
                return !stored.isEmpty && stored.caseInsensitiveCompare(candidate) == .orderedSame
            }) {
                return match.name
            }
        }

        // 2. Normalized formatting match (strips spaces, -, (, ), .)
        let normalizedCandidates = candidates
            .map(Self.normalizeFormatting)
            .filter { !$0.isEmpty }

        for normalized in normalizedCandidates {
            if let match = contacts.first(where: {
                let storedNormalized = Self.normalizeFormatting($0.number)
                return !storedNormalized.isEmpty
                    && storedNormalized.caseInsensitiveCompare(normalized) == .orderedSame
            }) {
                return match.name
            }
        }

        // 3. Digit-only phone match (also strips leading '+', only for pure phone-like strings)
        let digitCandidates = candidates
            .compactMap(Self.digitsOnlyIfPhoneLike)

        for digits in digitCandidates {
            if let match = contacts.first(where: {
                guard let storedDigits = Self.digitsOnlyIfPhoneLike($0.number) else {
                    return false
                }
                return storedDigits == digits
            }) {
                return match.name
            }
        }

        return nil
    }

    private static func lookupCandidates(for raw: String) -> [String] {
        var result: [String] = [raw]

        // Extract inner URI from `"Display" <sip:user@host;params>` if present
        var working = raw
        if let open = working.firstIndex(of: "<"),
           let close = working.lastIndex(of: ">"),
           open < close {
            working = String(working[working.index(after: open)..<close])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let lowered = working.lowercased()
        if lowered.hasPrefix("sip:") || lowered.hasPrefix("sips:") {
            let withoutScheme = String(working.dropFirst(lowered.hasPrefix("sips:") ? 5 : 4))
            let withoutParams = withoutScheme.split(separator: ";", maxSplits: 1).first.map(String.init) ?? withoutScheme
            if !withoutParams.isEmpty && !result.contains(withoutParams) {
                result.append(withoutParams)
            }
            if let atIndex = withoutParams.firstIndex(of: "@") {
                let userPart = String(withoutParams[..<atIndex])
                if !userPart.isEmpty && !result.contains(userPart) {
                    result.append(userPart)
                }
            }
        } else if let atIndex = working.firstIndex(of: "@") {
            let userPart = String(working[..<atIndex])
            if !userPart.isEmpty && !result.contains(userPart) {
                result.append(userPart)
            }
        }

        return result
    }

    private static func normalizeFormatting(_ value: String) -> String {
        let strippedScalars = value.unicodeScalars.filter { scalar in
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                return false
            }
            switch scalar {
            case "-", "(", ")", ".":
                return false
            default:
                return true
            }
        }
        return String(String.UnicodeScalarView(strippedScalars))
    }

    private static func digitsOnlyIfPhoneLike(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        var digits = ""
        for scalar in trimmed.unicodeScalars {
            if scalar >= "0" && scalar <= "9" {
                digits.unicodeScalars.append(scalar)
            } else if CharacterSet.whitespacesAndNewlines.contains(scalar)
                || scalar == "+" || scalar == "-" || scalar == "(" || scalar == ")" || scalar == "." {
                continue
            } else {
                // Contains non-phone characters (letters, '*', '#', '@', etc.)
                return nil
            }
        }
        return digits.isEmpty ? nil : digits
    }
}
