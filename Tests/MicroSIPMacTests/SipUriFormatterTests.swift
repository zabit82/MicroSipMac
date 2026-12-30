import Testing
@testable import MicroSIPCore

@Suite("SipUriFormatter")
struct SipUriFormatterTests {
    private func makeAccount(
        domain: String = "pbx.local",
        server: String = "",
        transport: SipTransport = .udp
    ) -> SipAccount {
        SipAccount(
            label: "Lab PBX",
            server: server,
            domain: domain,
            username: "100",
            transport: transport
        )
    }

    @Test("Sanitizes PSTN numbers while preserving +, *, #, and digits")
    func testSanitizePSTNNumbers() {
        #expect(SipUriFormatter.sanitize("+7 (999) 123-45-67") == "+79991234567")
        #expect(SipUriFormatter.sanitize("8-800.555/35 35") == "88005553535")
        #expect(SipUriFormatter.sanitize("  **105  ") == "**105")
        #expect(SipUriFormatter.sanitize("*67#") == "*67#")
        #expect(SipUriFormatter.sanitize(" - ( ) . / \t\n") == "")
    }

    @Test("Builds dial URI for PSTN and extension numbers with transport suffix rules")
    func testBuildDialURIForPlainNumbers() {
        let udpAccount = makeAccount(domain: "pbx.local", transport: .udp)
        let tcpAccount = makeAccount(domain: "pbx.local", transport: .tcp)
        let tlsAccount = makeAccount(domain: "pbx.local", transport: .tls)
        let serverFallbackAccount = makeAccount(domain: "", server: "10.0.0.5:5060", transport: .tcp)

        #expect(
            SipUriFormatter.buildDialURI(input: "+7 (999) 123-45-67", account: udpAccount, useLocalAccount: false)
                == "sip:+79991234567@pbx.local"
        )
        #expect(
            SipUriFormatter.buildDialURI(input: "102", account: tcpAccount, useLocalAccount: false)
                == "sip:102@pbx.local;transport=tcp"
        )
        #expect(
            SipUriFormatter.buildDialURI(input: "102", account: tlsAccount, useLocalAccount: false)
                == "sip:102@pbx.local;transport=tls"
        )
        #expect(
            SipUriFormatter.buildDialURI(input: "**102", account: udpAccount, useLocalAccount: false)
                == "sip:**102@pbx.local"
        )
        #expect(
            SipUriFormatter.buildDialURI(input: "102", account: serverFallbackAccount, useLocalAccount: false)
                == "sip:102@10.0.0.5:5060;transport=tcp"
        )
    }

    @Test("Preserves explicit SIP and SIPS URIs without double-wrapping")
    func testPreservesExplicitSipURIs() {
        let tcpAccount = makeAccount(domain: "pbx.local", transport: .tcp)
        let tlsAccount = makeAccount(domain: "pbx.local", transport: .tls)
        let udpAccount = makeAccount(domain: "pbx.local", transport: .udp)

        // Explicit transport parameter must not be duplicated or overwritten.
        #expect(
            SipUriFormatter.buildDialURI(
                input: "sip:101@10.0.0.5:5060;transport=tls",
                account: tcpAccount,
                useLocalAccount: false
            ) == "sip:101@10.0.0.5:5060;transport=tls"
        )

        // Explicit SIP URI without transport appends account transport when required.
        #expect(
            SipUriFormatter.buildDialURI(
                input: "sip:101@10.0.0.5:5060",
                account: tlsAccount,
                useLocalAccount: false
            ) == "sip:101@10.0.0.5:5060;transport=tls"
        )

        // Inserts transport before `?` SIP headers if present.
        #expect(
            SipUriFormatter.buildDialURI(
                input: "sip:101@10.0.0.5:5060?subject=support",
                account: tcpAccount,
                useLocalAccount: false
            ) == "sip:101@10.0.0.5:5060;transport=tcp?subject=support"
        )

        // Case-insensitive `SIP:` / `SIPS:` and `<sip:...>` angle brackets are preserved cleanly.
        #expect(
            SipUriFormatter.buildDialURI(
                input: "SIPS:101@pbx.local",
                account: udpAccount,
                useLocalAccount: false
            ) == "SIPS:101@pbx.local"
        )
        #expect(
            SipUriFormatter.buildDialURI(
                input: "<sip:101@10.0.0.5:5060;transport=tcp>",
                account: tlsAccount,
                useLocalAccount: false
            ) == "sip:101@10.0.0.5:5060;transport=tcp"
        )

        // Local account mode does not inject registered account's transport.
        #expect(
            SipUriFormatter.buildDialURI(
                input: "sip:101@10.0.0.5:5060",
                account: tlsAccount,
                useLocalAccount: true
            ) == "sip:101@10.0.0.5:5060"
        )
    }

    @Test("Prepends sip: to bare user@host inputs")
    func testBareUserAtHostInput() {
        let tcpAccount = makeAccount(domain: "pbx.local", transport: .tcp)

        #expect(
            SipUriFormatter.buildDialURI(input: "101@10.0.0.5:5060", account: nil, useLocalAccount: true)
                == "sip:101@10.0.0.5:5060"
        )
        #expect(
            SipUriFormatter.buildDialURI(input: "101@10.0.0.5:5060", account: tcpAccount, useLocalAccount: false)
                == "sip:101@10.0.0.5:5060;transport=tcp"
        )
        #expect(
            SipUriFormatter.buildDialURI(
                input: "101@10.0.0.5:5060;transport=tls",
                account: tcpAccount,
                useLocalAccount: false
            ) == "sip:101@10.0.0.5:5060;transport=tls"
        )
    }

    @Test("Rejects empty, malformed, or unroutable inputs cleanly")
    func testRejectsEmptyAndMalformedInputs() {
        let udpAccount = makeAccount(domain: "pbx.local", transport: .udp)
        let emptyDomainAccount = makeAccount(domain: "", server: "", transport: .udp)

        #expect(SipUriFormatter.buildDialURI(input: "", account: udpAccount, useLocalAccount: false) == nil)
        #expect(SipUriFormatter.buildDialURI(input: "   \t\n ", account: udpAccount, useLocalAccount: false) == nil)
        #expect(SipUriFormatter.buildDialURI(input: " - () . / ", account: udpAccount, useLocalAccount: false) == nil)
        #expect(SipUriFormatter.buildDialURI(input: "sip:", account: udpAccount, useLocalAccount: false) == nil)
        #expect(SipUriFormatter.buildDialURI(input: "sips:", account: udpAccount, useLocalAccount: false) == nil)
        #expect(SipUriFormatter.buildDialURI(input: "sip:101@", account: udpAccount, useLocalAccount: false) == nil)
        #expect(SipUriFormatter.buildDialURI(input: "@10.0.0.5", account: udpAccount, useLocalAccount: false) == nil)
        #expect(SipUriFormatter.buildDialURI(input: "101@", account: udpAccount, useLocalAccount: false) == nil)
        #expect(SipUriFormatter.buildDialURI(input: "sip:101 @10.0.0.5", account: udpAccount, useLocalAccount: false) == nil)

        // Plain extension cannot be routed without an account domain or when using local mode.
        #expect(SipUriFormatter.buildDialURI(input: "102", account: nil, useLocalAccount: false) == nil)
        #expect(SipUriFormatter.buildDialURI(input: "102", account: emptyDomainAccount, useLocalAccount: false) == nil)
        #expect(SipUriFormatter.buildDialURI(input: "102", account: udpAccount, useLocalAccount: true) == nil)
    }

    @Test("Builds call pickup URIs with prefix and sanitized target")
    func testBuildPickupURI() {
        let tcpAccount = makeAccount(domain: "pbx.local", transport: .tcp)

        #expect(
            SipUriFormatter.buildPickupURI(target: "105", prefix: "**", account: tcpAccount)
                == "sip:**105@pbx.local;transport=tcp"
        )
        #expect(
            SipUriFormatter.buildPickupURI(target: "(105)", prefix: "**", account: tcpAccount)
                == "sip:**105@pbx.local;transport=tcp"
        )
        #expect(
            SipUriFormatter.buildPickupURI(target: "sip:105@pbx.local", prefix: "**", account: tcpAccount)
                == "sip:**105@pbx.local;transport=tcp"
        )
        #expect(SipUriFormatter.buildPickupURI(target: "   ", prefix: "**", account: tcpAccount) == nil)
        #expect(SipUriFormatter.buildPickupURI(target: "105", prefix: "**", account: nil) == nil)
    }

    @Test("Extracts display number and display name from SIP addresses")
    func testExtractDisplayNumberAndName() {
        #expect(
            SipUriFormatter.extractDisplayNumber(from: "\"Alice\" <sip:101@pbx.local;transport=tcp>")
                == "101"
        )
        #expect(
            SipUriFormatter.extractDisplayNumber(from: "sip:101@10.0.0.5")
                == "101"
        )
        #expect(
            SipUriFormatter.extractDisplayNumber(from: "sips:+79991234567@pbx.example.com:5061;transport=tls")
                == "+79991234567"
        )
        #expect(
            SipUriFormatter.extractDisplayNumber(from: "101@10.0.0.5")
                == "101"
        )
        #expect(
            SipUriFormatter.extractDisplayNumber(from: "sip:10.0.0.5:5060;transport=udp")
                == "10.0.0.5:5060"
        )
        #expect(SipUriFormatter.extractDisplayNumber(from: "   ") == "")

        #expect(
            SipUriFormatter.extractDisplayName(from: "\"Alice\" <sip:101@pbx.local;transport=tcp>")
                == "Alice"
        )
        #expect(
            SipUriFormatter.extractDisplayName(from: "Alice Smith <sip:101@pbx.local>")
                == "Alice Smith"
        )
        #expect(SipUriFormatter.extractDisplayName(from: "<sip:101@pbx.local>") == nil)
        #expect(SipUriFormatter.extractDisplayName(from: "\"\" <sip:101@pbx.local>") == nil)
        #expect(SipUriFormatter.extractDisplayName(from: "sip:101@pbx.local") == nil)
    }
}
