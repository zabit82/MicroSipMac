import MicroSIPCore
import SwiftUI

@MainActor
struct NetworkSettingsView: View {
    @Environment(PhoneState.self) private var phoneState

    @State private var localAccountEnabled = true
    @State private var localPortText = "5060"
    @State private var rtpPortMinText = "4000"
    @State private var rtpPortMaxText = "4096"
    @State private var stunServers = ""
    @State private var dnsSrvServers = ""
    @State private var userAgent = "MicroSIPMac/1.0.0"
    @State private var dtmfMethod: DtmfMethod = .auto

    @State private var statusMessage: String?
    @State private var statusIsError = false
    @State private var isApplying = false

    private var hasUnsavedChanges: Bool {
        let s = phoneState.settings
        return localAccountEnabled != s.localAccountEnabled
            || localPortText.trimmingCharacters(in: .whitespacesAndNewlines) != String(s.localPort)
            || rtpPortMinText.trimmingCharacters(in: .whitespacesAndNewlines) != String(s.rtpPortMin)
            || rtpPortMaxText.trimmingCharacters(in: .whitespacesAndNewlines) != String(s.rtpPortMax)
            || stunServers.trimmingCharacters(in: .whitespacesAndNewlines) != s.stunServers
            || dnsSrvServers.trimmingCharacters(in: .whitespacesAndNewlines) != s.dnsSrvServers
            || userAgent.trimmingCharacters(in: .whitespacesAndNewlines) != s.userAgent
            || dtmfMethod != s.dtmfMethod
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("SIP & RTP Ports") {
                    Toggle("Enable Local Account (Direct IP / SIP URI)", isOn: $localAccountEnabled)

                    TextField("Local SIP Port", text: $localPortText, prompt: Text("5060"))
                        .disabled(!localAccountEnabled)

                    Text("When Local Account is disabled, an ephemeral SIP port (0) is used.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    TextField("RTP Port Min", text: $rtpPortMinText, prompt: Text("4000"))
                    TextField("RTP Port Max", text: $rtpPortMaxText, prompt: Text("4096"))
                }

                Section("NAT & DNS Discovery") {
                    TextField(
                        "STUN Servers",
                        text: $stunServers,
                        prompt: Text("stun.l.google.com:19302, stun1.l.google.com:19302")
                    )
                    Text("Comma-separated STUN host[:port] list.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    TextField(
                        "DNS SRV Nameservers",
                        text: $dnsSrvServers,
                        prompt: Text("1.1.1.1, 8.8.8.8")
                    )
                    Text("Optional comma-separated DNS servers for SIP SRV/NAPTR resolution.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("SIP Signaling") {
                    TextField("User-Agent", text: $userAgent, prompt: Text("MicroSIPMac/1.0.0"))

                    Picker("DTMF Method", selection: $dtmfMethod) {
                        ForEach(DtmfMethod.allCases) { method in
                            Text(method.displayName).tag(method)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack(spacing: 10) {
                if let statusMessage {
                    Label(
                        statusMessage,
                        systemImage: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(statusIsError ? .red : .secondary)
                    .lineLimit(2)
                } else {
                    Text("Port, STUN, DNS, and User-Agent changes restart SIP transports when idle.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer()

                if hasUnsavedChanges {
                    Button("Revert") {
                        syncFromSettings()
                        statusMessage = nil
                    }
                    .disabled(isApplying)
                }

                Button("Apply") {
                    Task { await applySettings() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isApplying || !hasUnsavedChanges)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .onAppear {
            syncFromSettings()
        }
        .onChange(of: phoneState.settings) { _, _ in
            if !hasUnsavedChanges {
                syncFromSettings()
            }
        }
    }

    // MARK: - Helpers

    private func syncFromSettings() {
        let s = phoneState.settings
        localAccountEnabled = s.localAccountEnabled
        localPortText = String(s.localPort)
        rtpPortMinText = String(s.rtpPortMin)
        rtpPortMaxText = String(s.rtpPortMax)
        stunServers = s.stunServers
        dnsSrvServers = s.dnsSrvServers
        userAgent = s.userAgent
        dtmfMethod = s.dtmfMethod
    }

    private func applySettings() async {
        let trimmedLocalPort = localPortText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRtpMin = rtpPortMinText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRtpMax = rtpPortMaxText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let parsedLocalPort = UInt16(trimmedLocalPort), parsedLocalPort > 0 else {
            statusMessage = "Local SIP Port must be a number between 1 and 65535."
            statusIsError = true
            return
        }

        guard let parsedRtpMin = UInt16(trimmedRtpMin), parsedRtpMin >= 1024 else {
            statusMessage = "RTP Port Min must be between 1024 and 65534."
            statusIsError = true
            return
        }

        guard let parsedRtpMax = UInt16(trimmedRtpMax), parsedRtpMax > parsedRtpMin else {
            statusMessage = "RTP Port Max must be greater than RTP Port Min (up to 65535)."
            statusIsError = true
            return
        }

        let cleanedStun = stunServers.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedDns = dnsSrvServers.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedUA = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveUA = cleanedUA.isEmpty ? AppSettings.default.userAgent : cleanedUA

        let previous = phoneState.settings
        let transportSettingsChanged =
            previous.localPort != parsedLocalPort
            || previous.rtpPortMin != parsedRtpMin
            || previous.rtpPortMax != parsedRtpMax
            || previous.stunServers != cleanedStun
            || previous.dnsSrvServers != cleanedDns
            || previous.userAgent != effectiveUA

        let hadActiveCalls = !phoneState.activeCalls.isEmpty

        isApplying = true
        defer { isApplying = false }

        await phoneState.updateSettings { settings in
            settings.localAccountEnabled = localAccountEnabled
            settings.localPort = parsedLocalPort
            settings.rtpPortMin = parsedRtpMin
            settings.rtpPortMax = parsedRtpMax
            settings.stunServers = cleanedStun
            settings.dnsSrvServers = cleanedDns
            settings.userAgent = effectiveUA
            settings.dtmfMethod = dtmfMethod
        }

        syncFromSettings()

        if let error = phoneState.lastError {
            statusMessage = error
            statusIsError = true
        } else if transportSettingsChanged && hadActiveCalls {
            statusMessage = "Saved. Engine restart is required after active calls end for port/transport changes to take effect."
            statusIsError = false
        } else if transportSettingsChanged {
            statusMessage = "Settings applied and SIP transports restarted."
            statusIsError = false
        } else {
            statusMessage = "Network & SIP settings saved."
            statusIsError = false
        }
    }
}
