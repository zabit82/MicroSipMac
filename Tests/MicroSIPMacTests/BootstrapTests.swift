import Testing
@testable import MicroSIPCore

@Suite("Bootstrap & Default Contracts")
struct BootstrapTests {
    @Test("Default settings match specification")
    func testDefaultSettings() {
        let settings = AppSettings.default
        #expect(settings.localAccountEnabled == true)
        #expect(settings.localPort == 5060)
        #expect(settings.effectiveBindPort == 5060)
        #expect(settings.callPickupCode == "**")
        #expect(settings.dtmfMethod == .auto)
        #expect(settings.codecPriorities.contains(where: { $0.id == "PCMA/8000/1" && $0.enabled }))
        #expect(settings.codecPriorities.contains(where: { $0.id == "PCMU/8000/1" && $0.enabled }))
        #expect(settings.codecPriorities.contains(where: { $0.id == "opus/48000/2" && $0.enabled }))
    }

    @Test("TLS config defaults are safe for lab PBXs")
    func testTlsDefaults() {
        let tls = TlsConfig()
        #expect(tls.verifyServer == false)
        #expect(tls.verifyClient == false)
        #expect(tls.method == .auto)
        #expect(tls.caListPath.isEmpty)
        #expect(tls.certPath.isEmpty)
        #expect(tls.privKeyPath.isEmpty)
    }

    @Test("Local port falls back to ephemeral when local account disabled")
    func testEffectiveBindPort() {
        var settings = AppSettings.default
        settings.localAccountEnabled = false
        #expect(settings.effectiveBindPort == 0)
    }
}
