import Foundation
import SQLite3

public enum SQLiteError: Error, LocalizedError, Equatable, Sendable {
    case openFailed(String)
    case executeFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let message):
            return "SQLite open failed: \(message)"
        case .executeFailed(let message):
            return "SQLite execute failed: \(message)"
        case .prepareFailed(let message):
            return "SQLite prepare failed: \(message)"
        case .stepFailed(let message):
            return "SQLite step failed: \(message)"
        }
    }
}

internal final class SQLiteConnection: @unchecked Sendable {
    let handle: OpaquePointer

    static let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(databaseURL: URL) throws {
        let parentDirectory = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)

        var pointer: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(databaseURL.path, &pointer, flags, nil)
        guard status == SQLITE_OK, let opened = pointer else {
            let message = pointer.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "Error code \(status)"
            if let pointer {
                sqlite3_close(pointer)
            }
            throw SQLiteError.openFailed(message)
        }
        self.handle = opened
        try execute("PRAGMA busy_timeout=5000; PRAGMA journal_mode=WAL;")
    }

    deinit {
        sqlite3_close(handle)
    }

    var lastErrorMessage: String {
        sqlite3_errmsg(handle).map { String(cString: $0) } ?? "Unknown SQLite error"
    }

    func execute(_ sql: String) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(handle, sql, nil, nil, &errorPointer)
        if status != SQLITE_OK {
            let message = errorPointer.map { String(cString: $0) } ?? lastErrorMessage
            sqlite3_free(errorPointer)
            throw SQLiteError.executeFailed(message)
        }
    }

    func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard status == SQLITE_OK, let prepared = statement else {
            throw SQLiteError.prepareFailed(lastErrorMessage)
        }
        return prepared
    }

    func inTransaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try execute("COMMIT;")
            return result
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    static func bindText(_ statement: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(statement, index, value, -1, transientDestructor)
    }

    static func columnString(_ statement: OpaquePointer, index: Int32) -> String {
        guard let cString = sqlite3_column_text(statement, index) else {
            return ""
        }
        return String(cString: cString)
    }
}

public struct CallRecord: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var callID: String
    public var accountLabel: String
    public var number: String
    public var displayName: String
    public var direction: CallDirection
    public var timestamp: Date
    public var duration: Int
    public var statusCode: Int
    public var statusText: String
    public var codec: String

    public init(
        id: Int64 = 0,
        callID: String,
        accountLabel: String = "",
        number: String,
        displayName: String = "",
        direction: CallDirection,
        timestamp: Date = Date(),
        duration: Int = 0,
        statusCode: Int = 0,
        statusText: String = "",
        codec: String = ""
    ) {
        self.id = id
        self.callID = callID
        self.accountLabel = accountLabel
        self.number = number
        self.displayName = displayName
        self.direction = direction
        self.timestamp = timestamp
        self.duration = duration
        self.statusCode = statusCode
        self.statusText = statusText
        self.codec = codec
    }
}

public actor CallHistoryStore {
    public static let maxRecords = 1_000

    private let connection: SQLiteConnection

    public init(databaseURL: URL) throws {
        self.connection = try SQLiteConnection(databaseURL: databaseURL)
        try connection.execute(
            """
            CREATE TABLE IF NOT EXISTS call_log (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                call_id TEXT NOT NULL UNIQUE,
                account_label TEXT NOT NULL DEFAULT '',
                number TEXT NOT NULL DEFAULT '',
                display_name TEXT NOT NULL DEFAULT '',
                direction INTEGER NOT NULL DEFAULT 0,
                timestamp REAL NOT NULL,
                duration INTEGER NOT NULL DEFAULT 0,
                status_code INTEGER NOT NULL DEFAULT 0,
                status_text TEXT NOT NULL DEFAULT '',
                codec TEXT NOT NULL DEFAULT ''
            );
            CREATE INDEX IF NOT EXISTS idx_call_log_timestamp
                ON call_log (timestamp DESC, id DESC);
            """
        )
    }

    @discardableResult
    public func addOrUpdate(_ record: CallRecord) throws -> Int64 {
        try connection.inTransaction {
            let upsertSQL = """
                INSERT INTO call_log (
                    call_id, account_label, number, display_name, direction,
                    timestamp, duration, status_code, status_text, codec
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(call_id) DO UPDATE SET
                    account_label = excluded.account_label,
                    number = excluded.number,
                    display_name = excluded.display_name,
                    direction = excluded.direction,
                    timestamp = excluded.timestamp,
                    duration = excluded.duration,
                    status_code = excluded.status_code,
                    status_text = excluded.status_text,
                    codec = excluded.codec
                RETURNING id;
                """

            let rowID: Int64 = try {
                let statement = try connection.prepare(upsertSQL)
                defer { sqlite3_finalize(statement) }

                SQLiteConnection.bindText(statement, index: 1, value: record.callID)
                SQLiteConnection.bindText(statement, index: 2, value: record.accountLabel)
                SQLiteConnection.bindText(statement, index: 3, value: record.number)
                SQLiteConnection.bindText(statement, index: 4, value: record.displayName)
                sqlite3_bind_int(statement, 5, Int32(record.direction.rawValue))
                sqlite3_bind_double(statement, 6, record.timestamp.timeIntervalSince1970)
                sqlite3_bind_int(statement, 7, Int32(record.duration))
                sqlite3_bind_int(statement, 8, Int32(record.statusCode))
                SQLiteConnection.bindText(statement, index: 9, value: record.statusText)
                SQLiteConnection.bindText(statement, index: 10, value: record.codec)

                let stepResult = sqlite3_step(statement)
                guard stepResult == SQLITE_ROW else {
                    throw SQLiteError.stepFailed(connection.lastErrorMessage)
                }
                return sqlite3_column_int64(statement, 0)
            }()

            try pruneOverflowRows()
            return rowID
        }
    }

    public func fetchAll(search: String = "") throws -> [CallRecord] {
        let sql = """
            SELECT id, call_id, account_label, number, display_name, direction,
                   timestamp, duration, status_code, status_text, codec
            FROM call_log
            ORDER BY timestamp DESC, id DESC;
            """
        let statement = try connection.prepare(sql)
        defer { sqlite3_finalize(statement) }

        var records: [CallRecord] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_ROW {
                let id = sqlite3_column_int64(statement, 0)
                let callID = SQLiteConnection.columnString(statement, index: 1)
                let accountLabel = SQLiteConnection.columnString(statement, index: 2)
                let number = SQLiteConnection.columnString(statement, index: 3)
                let displayName = SQLiteConnection.columnString(statement, index: 4)
                let directionRaw = Int(sqlite3_column_int(statement, 5))
                let direction = CallDirection(rawValue: directionRaw) ?? .outgoing
                let timestamp = Date(timeIntervalSince1970: sqlite3_column_double(statement, 6))
                let duration = Int(sqlite3_column_int(statement, 7))
                let statusCode = Int(sqlite3_column_int(statement, 8))
                let statusText = SQLiteConnection.columnString(statement, index: 9)
                let codec = SQLiteConnection.columnString(statement, index: 10)

                records.append(
                    CallRecord(
                        id: id,
                        callID: callID,
                        accountLabel: accountLabel,
                        number: number,
                        displayName: displayName,
                        direction: direction,
                        timestamp: timestamp,
                        duration: duration,
                        statusCode: statusCode,
                        statusText: statusText,
                        codec: codec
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
            return records
        }

        return records.filter { record in
            record.number.localizedCaseInsensitiveContains(trimmed)
                || record.displayName.localizedCaseInsensitiveContains(trimmed)
                || record.accountLabel.localizedCaseInsensitiveContains(trimmed)
                || record.statusText.localizedCaseInsensitiveContains(trimmed)
        }
    }

    public func delete(id: Int64) throws {
        let statement = try connection.prepare("DELETE FROM call_log WHERE id = ?;")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, id)
        let status = sqlite3_step(statement)
        guard status == SQLITE_DONE else {
            throw SQLiteError.stepFailed(connection.lastErrorMessage)
        }
    }

    public func deleteAll() throws {
        try connection.execute("DELETE FROM call_log;")
    }

    private func pruneOverflowRows() throws {
        let countStatement = try connection.prepare("SELECT COUNT(*) FROM call_log;")
        defer { sqlite3_finalize(countStatement) }
        guard sqlite3_step(countStatement) == SQLITE_ROW else {
            throw SQLiteError.stepFailed(connection.lastErrorMessage)
        }
        let count = Int(sqlite3_column_int64(countStatement, 0))
        guard count > Self.maxRecords else {
            return
        }

        let pruneSQL = """
            DELETE FROM call_log
            WHERE id NOT IN (
                SELECT id FROM call_log
                ORDER BY timestamp DESC, id DESC
                LIMIT ?
            );
            """
        let pruneStatement = try connection.prepare(pruneSQL)
        defer { sqlite3_finalize(pruneStatement) }
        sqlite3_bind_int(pruneStatement, 1, Int32(Self.maxRecords))
        let status = sqlite3_step(pruneStatement)
        guard status == SQLITE_DONE else {
            throw SQLiteError.stepFailed(connection.lastErrorMessage)
        }
    }
}
