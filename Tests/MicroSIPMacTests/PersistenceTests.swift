import Foundation
import os
import Testing
@testable import MicroSIPCore

private final class InMemoryKeychain: KeychainProtocol {
    private let storage = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    func saveSecret(_ value: String, accountKey: String) throws {
        storage.withLock { $0[accountKey] = value }
    }

    func loadSecret(accountKey: String) throws -> String? {
        storage.withLock { $0[accountKey] }
    }

    func deleteSecret(accountKey: String) throws {
        storage.withLock { _ = $0.removeValue(forKey: accountKey) }
    }

    func allKeys() -> Set<String> {
        storage.withLock { Set($0.keys) }
    }
}

private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("MicroSIPMacTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("Persistence & Security")
struct PersistenceTests {

    // MARK: - AccountStore

    @Test("AccountStore round-trips accounts, isolates secrets from JSON, and cleans up keychain on delete")
    func testAccountStoreRoundTripAndSecretIsolation() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keychain = InMemoryKeychain()
        let store = AccountStore(directoryURL: tempDir, keychain: keychain)

        #expect(try await store.loadAccounts().isEmpty)

        let secretPassword = "S3cr3t-SIP-Password!"
        let secretTlsPassphrase = "Tls-Private-Key-Passphrase!"

        var account = SipAccount(
            label: "Office PBX",
            server: "pbx.corp.internal:5061",
            domain: "corp.internal",
            username: "105",
            authID: "auth105",
            displayName: "Alice",
            outboundProxy: "proxy.corp.internal:5061",
            transport: .tls,
            tls: TlsConfig(
                verifyServer: true,
                verifyClient: true,
                caListPath: "/etc/ssl/ca.pem",
                certPath: "/etc/ssl/client.pem",
                privKeyPath: "/etc/ssl/client.key",
                method: .tls13,
                serverName: "pbx.corp.internal"
            ),
            srtp: .mandatory,
            iceEnabled: true,
            allowRewrite: false,
            registerRefresh: 600,
            keepAlive: 30,
            disableSessionTimer: true
        )

        try await store.saveAccount(
            account,
            password: secretPassword,
            tlsKeyPassword: secretTlsPassphrase
        )

        // Verify JSON round-trip
        let loaded = try await store.loadAccounts()
        #expect(loaded == [account])

        // Verify secrets are strictly absent from accounts.json
        let jsonURL = tempDir.appendingPathComponent("accounts.json")
        let rawJSON = try String(contentsOf: jsonURL, encoding: .utf8)
        #expect(!rawJSON.contains(secretPassword))
        #expect(!rawJSON.contains(secretTlsPassphrase))

        // Verify secrets exist in keychain under expected keys
        #expect(await store.password(for: account.id) == secretPassword)
        #expect(await store.tlsKeyPassword(for: account.id) == secretTlsPassphrase)
        #expect(try keychain.loadSecret(accountKey: "\(account.id.uuidString).password") == secretPassword)
        #expect(try keychain.loadSecret(accountKey: "\(account.id.uuidString).tlsKeyPassword") == secretTlsPassphrase)

        // Updating with nil passwords leaves existing keychain secrets untouched
        account.displayName = "Alice Updated"
        try await store.saveAccount(account, password: nil, tlsKeyPassword: nil)
        #expect(try await store.loadAccounts() == [account])
        #expect(await store.password(for: account.id) == secretPassword)
        #expect(await store.tlsKeyPassword(for: account.id) == secretTlsPassphrase)

        // Updating with empty string clears only that specific secret
        try await store.saveAccount(account, password: "", tlsKeyPassword: nil)
        #expect(await store.password(for: account.id).isEmpty)
        #expect(await store.tlsKeyPassword(for: account.id) == secretTlsPassphrase)

        // Deleting account removes JSON entry and cleans up all keychain secrets
        try await store.deleteAccount(id: account.id)
        #expect(try await store.loadAccounts().isEmpty)
        #expect(await store.password(for: account.id).isEmpty)
        #expect(await store.tlsKeyPassword(for: account.id).isEmpty)
        #expect(keychain.allKeys().isEmpty)
    }

    // MARK: - SettingsStore

    @Test("SettingsStore returns defaults when missing or corrupt and round-trips saved settings")
    func testSettingsStoreDefaultsAndRoundTrip() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SettingsStore(directoryURL: tempDir)

        // Missing file -> AppSettings.default
        let initial = await store.load()
        #expect(initial == AppSettings.default)

        // Round-trip customized settings
        var custom = AppSettings.default
        custom.activeAccountID = UUID()
        custom.localAccountEnabled = false
        custom.localPort = 5080
        custom.rtpPortMin = 10000
        custom.rtpPortMax = 10200
        custom.stunServers = "stun.example.com:3478"
        custom.dnsSrvServers = "10.0.0.1"
        custom.userAgent = "MicroSIPMac-Test/2.0"
        custom.dtmfMethod = .sipInfo
        custom.ringtoneDeviceUID = "BuiltInSpeakerDevice"
        custom.outputDeviceUID = "AirPodsProOutput"
        custom.inputDeviceUID = "AirPodsProInput"
        custom.echoCancellation = false
        custom.vadEnabled = true
        custom.inputGain = 1.25
        custom.outputGain = 0.85
        custom.autoAnswerEnabled = true
        custom.autoAnswerDelay = 3
        custom.dndEnabled = true
        custom.callWaitingEnabled = false
        custom.callPickupCode = "*8"
        custom.alwaysOnTop = true

        try await store.save(custom)
        let loaded = await store.load()
        #expect(loaded == custom)

        // Corrupt JSON -> graceful fallback to AppSettings.default
        let settingsURL = tempDir.appendingPathComponent("settings.json")
        try Data("{corrupt json".utf8).write(to: settingsURL, options: [.atomic])
        let fallback = await store.load()
        #expect(fallback == AppSettings.default)
    }

    // MARK: - CallHistoryStore

    @Test("CallHistoryStore supports upsert by callID, case-insensitive search, and deletion")
    func testCallHistoryUpsertSearchAndDelete() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("history.sqlite")
        let store = try CallHistoryStore(databaseURL: dbURL)

        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_100)

        let id1 = try await store.addOrUpdate(
            CallRecord(
                callID: "call-alpha",
                accountLabel: "Office PBX",
                number: "101",
                displayName: "Alice Johnson",
                direction: .outgoing,
                timestamp: t1,
                duration: 0,
                statusCode: 180,
                statusText: "Ringing",
                codec: ""
            )
        )

        // Upsert same callID updates existing record without duplicating
        let updatedID1 = try await store.addOrUpdate(
            CallRecord(
                callID: "call-alpha",
                accountLabel: "Office PBX",
                number: "101",
                displayName: "Alice Johnson",
                direction: .outgoing,
                timestamp: t1,
                duration: 95,
                statusCode: 200,
                statusText: "OK",
                codec: "opus/48000/2"
            )
        )
        #expect(updatedID1 == id1)

        let id2 = try await store.addOrUpdate(
            CallRecord(
                callID: "call-beta",
                accountLabel: "Lab SIP",
                number: "+15551234567",
                displayName: "Bob Smith",
                direction: .missed,
                timestamp: t2,
                duration: 0,
                statusCode: 486,
                statusText: "Busy Here",
                codec: "PCMA/8000/1"
            )
        )

        // Ordered newest first
        let all = try await store.fetchAll()
        #expect(all.count == 2)
        #expect(all[0].id == id2)
        #expect(all[1].id == id1)
        #expect(all[1].duration == 95)
        #expect(all[1].statusCode == 200)
        #expect(all[1].codec == "opus/48000/2")

        // Case-insensitive search across number, displayName, accountLabel, statusText
        #expect(try await store.fetchAll(search: "alice").map(\.callID) == ["call-alpha"])
        #expect(try await store.fetchAll(search: "5551234").map(\.callID) == ["call-beta"])
        #expect(try await store.fetchAll(search: "LAB SIP").map(\.callID) == ["call-beta"])
        #expect(try await store.fetchAll(search: "busy here").map(\.callID) == ["call-beta"])

        // Single delete
        try await store.delete(id: id1)
        #expect(try await store.fetchAll().map(\.id) == [id2])

        // Delete all
        try await store.deleteAll()
        #expect(try await store.fetchAll().isEmpty)
    }

    @Test("CallHistoryStore prunes oldest rows to keep at most 1,000 newest records")
    func testCallHistoryPrunesToMax1000Rows() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("history.sqlite")
        let store = try CallHistoryStore(databaseURL: dbURL)

        let baseTimestamp: TimeInterval = 1_700_000_000
        for index in 0..<1_050 {
            try await store.addOrUpdate(
                CallRecord(
                    callID: "call-\(index)",
                    accountLabel: "PBX",
                    number: "\(1000 + index)",
                    displayName: "Caller \(index)",
                    direction: .outgoing,
                    timestamp: Date(timeIntervalSince1970: baseTimestamp + Double(index)),
                    duration: index % 60,
                    statusCode: 200,
                    statusText: "OK",
                    codec: "PCMU/8000/1"
                )
            )
        }

        let records = try await store.fetchAll()
        #expect(records.count == 1_000)
        #expect(records.first?.callID == "call-1049")
        #expect(records.last?.callID == "call-50")

        let retainedIDs = Set(records.map(\.callID))
        #expect(!retainedIDs.contains("call-0"))
        #expect(!retainedIDs.contains("call-49"))
        #expect(retainedIDs.contains("call-50"))
        #expect(retainedIDs.contains("call-1049"))
    }

    // MARK: - ContactsStore

    @Test("ContactsStore supports CRUD, starred-first ordering, search, and number resolution")
    func testContactsStoreCrudOrderingSearchAndResolve() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("history.sqlite")
        // Verify CallHistoryStore and ContactsStore coexist cleanly on the same SQLite database file
        let historyStore = try CallHistoryStore(databaseURL: dbURL)
        let contactsStore = try ContactsStore(databaseURL: dbURL)

        let charlieID = try await contactsStore.upsert(
            ContactItem(name: "Charlie", number: "105", notes: "Support desk", starred: false)
        )
        let aliceID = try await contactsStore.upsert(
            ContactItem(name: "alice", number: "+1 (555) 123-4567", notes: "Engineering lead", starred: false)
        )
        let zoeID = try await contactsStore.upsert(
            ContactItem(name: "Zoe", number: "(555) 019-9888", notes: "VIP", starred: true)
        )
        let bobID = try await contactsStore.upsert(
            ContactItem(name: "Bob", number: "202", notes: "On-call", starred: true)
        )

        // Ordering: starred DESC, name COLLATE NOCASE ASC
        let ordered = try await contactsStore.fetchAll()
        #expect(ordered.map(\.id) == [bobID, zoeID, aliceID, charlieID])

        // Update existing contact by non-zero id
        let updatedCharlieID = try await contactsStore.upsert(
            ContactItem(id: charlieID, name: "Charlie Updated", number: "105", notes: "Escalation", starred: true)
        )
        #expect(updatedCharlieID == charlieID)

        let afterUpdate = try await contactsStore.fetchAll()
        #expect(afterUpdate.map(\.name) == ["Bob", "Charlie Updated", "Zoe", "alice"])

        // Search across name, number, notes
        #expect(try await contactsStore.fetchAll(search: "ALICE").map(\.id) == [aliceID])
        #expect(try await contactsStore.fetchAll(search: "019-9888").map(\.id) == [zoeID])
        #expect(try await contactsStore.fetchAll(search: "escalation").map(\.id) == [charlieID])

        // Number resolution: exact, formatted, normalized, SIP URI, and unknown
        #expect(try await contactsStore.resolveName(forNumber: "105") == "Charlie Updated")
        #expect(try await contactsStore.resolveName(forNumber: "sip:105@pbx.local") == "Charlie Updated")
        #expect(try await contactsStore.resolveName(forNumber: "+1 (555) 123-4567") == "alice")
        #expect(try await contactsStore.resolveName(forNumber: "+15551234567") == "alice")
        #expect(try await contactsStore.resolveName(forNumber: "1-555-123-4567") == "alice")
        #expect(try await contactsStore.resolveName(forNumber: "sip:+15551234567@pbx.local;transport=tls") == "alice")
        #expect(try await contactsStore.resolveName(forNumber: "5550199888") == "Zoe")
        #expect(try await contactsStore.resolveName(forNumber: "999999") == nil)
        #expect(try await contactsStore.resolveName(forNumber: "   ") == nil)

        // Delete contact
        try await contactsStore.delete(id: bobID)
        #expect(try await contactsStore.fetchAll().map(\.id) == [charlieID, zoeID, aliceID])

        // Confirm shared DB file still serves CallHistoryStore cleanly
        try await historyStore.addOrUpdate(
            CallRecord(callID: "shared-db-call", number: "105", direction: .incoming)
        )
        #expect(try await historyStore.fetchAll().count == 1)
    }
}
