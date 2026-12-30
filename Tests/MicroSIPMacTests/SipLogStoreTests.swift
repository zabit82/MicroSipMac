import Foundation
import Testing
@testable import MicroSIPCore

@Suite("SipLogStore & SipLogParser")
struct SipLogStoreTests {
    private let sampleTxInvite = """
    16:45:12.123           pjsua_core.c  .TX 842 bytes Request msg INVITE/cseq=12345 (tdta0x123456) to UDP 10.0.0.5:5060:
    INVITE sip:101@pbx.local SIP/2.0
    Via: SIP/2.0/UDP 10.0.0.2:5060;rport;branch=z9hG4bKPjabc123
    From: <sip:100@pbx.local>;tag=xyz
    To: <sip:101@pbx.local>
    Call-ID: call-invite-001@10.0.0.2
    CSeq: 12345 INVITE
    Content-Length: 0

    --end msg--
    """

    private let sampleRx401Register = """
    16:45:12.150           pjsua_core.c  .RX 512 bytes Response msg 401/REGISTER/cseq=100 (rdata0x123456) from TLS 10.0.0.5:5061:
    SIP/2.0 401 Unauthorized
    Via: SIP/2.0/TLS 10.0.0.2:54321;branch=z9hG4bKPjabc
    Call-ID: reg-998877@pbx.local
    CSeq: 100 REGISTER
    WWW-Authenticate: Digest realm="pbx.local", nonce="abc"
    Content-Length: 0

    --end msg--
    """

    private let sampleTxRegister = """
    16:45:12.100           pjsua_core.c  .TX 410 bytes Request msg REGISTER/cseq=100 (tdta0x123456) to TLS 10.0.0.5:5061:
    --begin msg--
    REGISTER sip:pbx.local SIP/2.0
    i: reg-998877@pbx.local
    CSeq: 100 REGISTER
    --end msg--
    """

    private let sampleSystemDebug = "16:45:10.001  pjsua_acc.c  .Account sip:100@pbx.local added with id 0"
    private let sampleSystemError = "16:45:10.005  pjsua_core.c  !Error creating transport: Address already in use"

    @Test("Parses TX INVITE packet with Call-ID and summary")
    func testParseTxInvite() {
        let entry = SipLogParser.parse(level: 4, rawText: sampleTxInvite)
        #expect(entry.direction == .tx)
        #expect(entry.isSipPacket == true)
        #expect(entry.methodOrStatus == "INVITE")
        #expect(entry.statusCode == nil)
        #expect(entry.callID == "call-invite-001@10.0.0.2")
        #expect(entry.summary == "TX INVITE sip:101@pbx.local")
    }

    @Test("Parses RX 401 Unauthorized response with status code and Call-ID")
    func testParseRx401Response() {
        let entry = SipLogParser.parse(level: 4, rawText: sampleRx401Register)
        #expect(entry.direction == .rx)
        #expect(entry.isSipPacket == true)
        #expect(entry.statusCode == 401)
        #expect(entry.methodOrStatus == "401 Unauthorized")
        #expect(entry.callID == "reg-998877@pbx.local")
        #expect(entry.summary == "RX 401 Unauthorized (REGISTER)")
    }

    @Test("Parses compact Call-ID header `i:` and non-SIP system logs")
    func testParseCompactHeaderAndSystemLog() {
        let regEntry = SipLogParser.parse(level: 4, rawText: sampleTxRegister)
        #expect(regEntry.direction == .tx)
        #expect(regEntry.isSipPacket == true)
        #expect(regEntry.methodOrStatus == "REGISTER")
        #expect(regEntry.callID == "reg-998877@pbx.local")

        let sysEntry = SipLogParser.parse(level: 4, rawText: sampleSystemDebug)
        #expect(sysEntry.direction == .system)
        #expect(sysEntry.isSipPacket == false)
        #expect(sysEntry.methodOrStatus == nil)
        #expect(sysEntry.statusCode == nil)
        #expect(sysEntry.callID == nil)
        #expect(sysEntry.summary == sampleSystemDebug)
    }

    @Test("Filters entries by signaling, INVITE/calls, REGISTER, errors, and search text")
    @MainActor
    func testFiltersAndSearch() {
        let store = SipLogStore()
        store.append(level: 4, rawText: sampleSystemDebug)
        store.append(level: 1, rawText: sampleSystemError)
        store.append(level: 4, rawText: sampleTxRegister)
        store.append(level: 4, rawText: sampleRx401Register)
        store.append(level: 4, rawText: sampleTxInvite)

        store.filter = .all
        #expect(store.filteredEntries.count == 5)

        store.filter = .signalingOnly
        #expect(store.filteredEntries.count == 3)
        #expect(store.filteredEntries.allSatisfy { $0.isSipPacket })

        store.filter = .inviteCalls
        #expect(store.filteredEntries.count == 1)
        #expect(store.filteredEntries.first?.methodOrStatus == "INVITE")

        store.filter = .register
        #expect(store.filteredEntries.count == 2)
        #expect(store.filteredEntries.allSatisfy { $0.callID == "reg-998877@pbx.local" })

        store.filter = .errors
        #expect(store.filteredEntries.count == 2)
        #expect(store.filteredEntries.contains(where: { $0.statusCode == 401 }))
        #expect(store.filteredEntries.contains(where: { $0.level == 1 }))

        store.filter = .all
        store.searchText = "call-invite-001"
        #expect(store.filteredEntries.count == 1)
        #expect(store.filteredEntries.first?.methodOrStatus == "INVITE")
    }

    @Test("Enforces 5,000-entry ring buffer cap preserving newest entries")
    @MainActor
    func testRingBufferCap() {
        let store = SipLogStore()
        #expect(store.maxEntries == 5000)

        for i in 1...5125 {
            store.append(level: 4, rawText: "log-line-\(i)")
        }

        #expect(store.entries.count == 5000)
        #expect(store.entries.first?.rawText == "log-line-126")
        #expect(store.entries.last?.rawText == "log-line-5125")
    }

    @Test("Buffers entries while paused and flushes on resume")
    @MainActor
    func testPauseAndResumeBuffering() {
        let store = SipLogStore(maxEntries: 5)
        store.append(level: 4, rawText: "before-pause")
        #expect(store.entries.count == 1)

        store.setPaused(true)
        store.append(level: 4, rawText: "during-pause-1")
        store.append(level: 4, rawText: "during-pause-2")
        #expect(store.entries.count == 1)
        #expect(store.pendingCount == 2)

        store.setPaused(false)
        #expect(store.entries.count == 3)
        #expect(store.pendingCount == 0)
        #expect(store.entries.map(\.rawText) == ["before-pause", "during-pause-1", "during-pause-2"])

        store.clear()
        #expect(store.entries.isEmpty)
        #expect(store.pendingCount == 0)
    }

    @Test("Exports formatted log text with timestamps, directions, levels, and raw payloads")
    @MainActor
    func testExportLogText() {
        let store = SipLogStore()
        let fixedDate = Date(timeIntervalSince1970: 1_735_490_712.123)
        store.append(level: 4, rawText: sampleTxInvite, timestamp: fixedDate)
        store.append(level: 1, rawText: sampleSystemError, timestamp: fixedDate)

        let exported = store.exportLogText()
        #expect(exported.contains("[TX] [L4]"))
        #expect(exported.contains("INVITE sip:101@pbx.local SIP/2.0"))
        #expect(exported.contains("Call-ID: call-invite-001@10.0.0.2"))
        #expect(exported.contains("[SYSTEM] [L1] \(sampleSystemError)"))
    }
}
