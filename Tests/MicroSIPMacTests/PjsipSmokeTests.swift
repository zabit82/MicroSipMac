import Foundation
import Testing
@testable import MicroSIPCore

@Suite("PJSIP Engine Smoke Tests", .serialized)
struct PjsipSmokeTests {
    @Test("Engine lifecycle, codec enumeration, and audio device listing")
    func testEngineLifecycleAndCodecEnumeration() async throws {
        let engine = PjsipEngine()
        var settings = AppSettings.default
        settings.localAccountEnabled = false
        settings.localPort = 0

        try await engine.start(settings: settings)
        let codecs = await engine.listCodecs()
        let codecIDs = Set(codecs.map(\.id))
        #expect(codecIDs.contains("PCMA/8000/1"))
        #expect(codecIDs.contains("PCMU/8000/1"))
        #expect(codecIDs.contains("opus/48000/2"))

        let audioDevices = await engine.refreshAudioDevices()
        #expect(audioDevices.count >= 0)
        await engine.stop()
    }

    @Test("Missing TLS client cert returns structured error without crashing")
    func testTlsMissingCertFileReturnsErrorWithoutCrash() async throws {
        let engine = PjsipEngine()
        var settings = AppSettings.default
        settings.localAccountEnabled = false
        settings.localPort = 0

        try await engine.start(settings: settings)
        do {
            var account = SipAccount(
                label: "Bad TLS Account",
                server: "127.0.0.1:5061",
                domain: "pbx.local",
                username: "101",
                transport: .tls
            )
            account.tls.certPath = "/nonexistent/client.pem"

            do {
                try await engine.applyAccount(
                    account,
                    password: "secret",
                    tlsKeyPassword: "",
                    localAccountEnabled: false,
                    localPort: 0
                )
                Issue.record("Expected invalidTlsFile error when client certificate path is missing")
            } catch let error as SipEngineError {
                if case .invalidTlsFile(let message) = error {
                    #expect(message.contains("/nonexistent/client.pem"))
                } else {
                    Issue.record("Expected SipEngineError.invalidTlsFile, got: \(error)")
                }
            }
        } catch {
            await engine.stop()
            throw error
        }
        await engine.stop()
    }

    @Test("TLS transport configures with system or Homebrew CA bundle")
    func testTlsTransportConfiguresWithSystemOrHomebrewCA() async throws {
        let engine = PjsipEngine()
        var settings = AppSettings.default
        settings.localAccountEnabled = false
        settings.localPort = 0

        try await engine.start(settings: settings)
        do {
            var account = SipAccount(
                label: "TLS Verified Account",
                server: "127.0.0.1:5061",
                domain: "pbx.local",
                username: "102",
                transport: .tls
            )
            account.tls.verifyServer = true
            account.tls.caListPath = ""
            account.tls.method = .auto

            try await engine.applyAccount(
                account,
                password: "secret",
                tlsKeyPassword: "",
                localAccountEnabled: false,
                localPort: 0
            )
        } catch {
            await engine.stop()
            throw error
        }
        await engine.stop()
    }

    @Test("Local account loopback SIP call emits incoming, disconnect, and log events")
    func testLocalAccountLoopbackCall() async throws {
        let engine = PjsipEngine()
        var settings = AppSettings.default
        settings.localAccountEnabled = true
        settings.localPort = 0

        try await engine.start(settings: settings)
        do {
            let boundPort = await engine.boundUdpPort
            #expect(boundPort > 0)

            let eventStream = engine.events
            let collector = Task { () -> (sawIncoming: Bool, incomingCallID: Int32?, sawDisconnected: Bool, sawLogs: Bool) in
                var sawIncoming = false
                var incomingCallID: Int32?
                var sawDisconnected = false
                var sawLogs = false

                for await event in eventStream {
                    switch event {
                    case .logMessage:
                        sawLogs = true
                    case .incomingCall(let callID, _, _, _):
                        sawIncoming = true
                        incomingCallID = callID
                        try? await engine.hangupCall(callID: callID, statusCode: 486)
                    case .callStateChanged(_, let state, _, _, _, _):
                        if state == .disconnected {
                            sawDisconnected = true
                            if sawIncoming && sawLogs {
                                return (sawIncoming, incomingCallID, sawDisconnected, sawLogs)
                            }
                        }
                    default:
                        break
                    }
                }
                return (sawIncoming, incomingCallID, sawDisconnected, sawLogs)
            }

            let targetURI = "sip:test@127.0.0.1:\(boundPort)"
            let outboundCallID = try await engine.makeCall(uri: targetURI, useLocalAccount: true)
            #expect(outboundCallID >= 0)

            let timeoutTask = Task {
                try? await Task.sleep(for: .seconds(5))
                collector.cancel()
            }

            let result = await collector.value
            timeoutTask.cancel()

            #expect(result.sawIncoming == true)
            #expect(result.incomingCallID != nil)
            #expect(result.sawDisconnected == true)
            #expect(result.sawLogs == true)
        } catch {
            await engine.hangupAll()
            await engine.stop()
            throw error
        }

        await engine.hangupAll()
        await engine.stop()
    }
}
