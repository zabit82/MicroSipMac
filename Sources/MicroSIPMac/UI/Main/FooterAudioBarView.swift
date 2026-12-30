import MicroSIPCore
import SwiftUI

struct FooterAudioBarView: View {
    @Environment(PhoneState.self) private var phoneState
    @Environment(\.openWindow) private var openWindow

    private var outputDevices: [AudioDeviceInfo] {
        phoneState.audioDevices.filter(\.hasOutput)
    }

    private var inputDevices: [AudioDeviceInfo] {
        phoneState.audioDevices.filter(\.hasInput)
    }

    private var selectedOutputLabel: String {
        guard let uid = phoneState.settings.outputDeviceUID,
              let device = outputDevices.first(where: { $0.id == uid }) else {
            return "System Default"
        }
        return device.name
    }

    private var selectedInputLabel: String {
        guard let uid = phoneState.settings.inputDeviceUID,
              let device = inputDevices.first(where: { $0.id == uid }) else {
            return "System Default"
        }
        return device.name
    }

    private var activeCodecLabel: String? {
        guard let codec = phoneState.selectedCall?.codecName, !codec.isEmpty else {
            return nil
        }
        return codec.split(separator: "/").first.map(String.init) ?? codec
    }

    var body: some View {
        VStack(spacing: 6) {
            Divider()

            // Output & Input Quick Pickers
            HStack(spacing: 6) {
                audioPickerMenu(
                    symbol: "speaker.wave.2.fill",
                    selectedLabel: selectedOutputLabel,
                    selectedUID: phoneState.settings.outputDeviceUID,
                    devices: outputDevices,
                    role: .output,
                    helpText: "Call Output Device"
                )

                audioPickerMenu(
                    symbol: "mic.fill",
                    selectedLabel: selectedInputLabel,
                    selectedUID: phoneState.settings.inputDeviceUID,
                    devices: inputDevices,
                    role: .input,
                    helpText: "Microphone Input Device"
                )
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)

            // Mic VU Meter Bar
            MicVuBar(
                level: phoneState.isAnyCallActive ? phoneState.txVuLevel : 0,
                isActive: phoneState.isAnyCallActive
            )
            .padding(.horizontal, 10)

            // Status Line + Quick Toggles
            HStack(spacing: 5) {
                Circle()
                    .fill(registrationDotColor)
                    .frame(width: 6, height: 6)

                HStack(spacing: 4) {
                    Text(phoneState.registrationState.label)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let codec = activeCodecLabel {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(codec)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)

                Spacer(minLength: 4)

                QuickTogglePill(
                    title: "DND",
                    isOn: phoneState.settings.dndEnabled,
                    activeColor: .purple,
                    helpText: "Do Not Disturb (auto-reject incoming calls)"
                ) {
                    Task { await phoneState.toggleDND() }
                }

                QuickTogglePill(
                    title: "AA",
                    isOn: phoneState.settings.autoAnswerEnabled,
                    activeColor: .blue,
                    helpText: "Auto-Answer incoming calls"
                ) {
                    Task { await phoneState.toggleAutoAnswer() }
                }

                Button {
                    openWindow(id: "sip-log")
                } label: {
                    HStack(spacing: 2) {
                        Text("Log")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(0.06))
                    )
                }
                .buttonStyle(.plain)
                .help("Open detached Live SIP Log window")
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
        .background(.bar)
    }

    private func audioPickerMenu(
        symbol: String,
        selectedLabel: String,
        selectedUID: String?,
        devices: [AudioDeviceInfo],
        role: AudioRole,
        helpText: String
    ) -> some View {
        Menu {
            Button {
                Task { await phoneState.selectAudioDevice(role: role, uid: nil) }
            } label: {
                HStack {
                    Text("System Default")
                    if selectedUID == nil {
                        Image(systemName: "checkmark")
                    }
                }
            }

            if !devices.isEmpty {
                Divider()
                ForEach(devices) { device in
                    Button {
                        Task { await phoneState.selectAudioDevice(role: role, uid: device.id) }
                    } label: {
                        HStack {
                            Text(device.name)
                            if selectedUID == device.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)

                Text(selectedLabel)
                    .font(.system(size: 10.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.primary)

                Spacer(minLength: 2)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
        }
        .menuStyle(.borderlessButton)
        .help(helpText)
    }

    private var registrationDotColor: Color {
        switch phoneState.registrationState {
        case .registered: return .green
        case .registering: return .orange
        case .failed: return .red
        case .offline, .localOnly: return .gray
        }
    }
}

private struct MicVuBar: View {
    let level: Float
    let isActive: Bool

    private var clampedLevel: CGFloat {
        CGFloat(min(max(level, 0), 1))
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isActive ? "waveform" : "waveform.slash")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(isActive ? Color.secondary : Color.secondary.opacity(0.45))
                .frame(width: 12)

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(isActive ? 0.09 : 0.05))

                    if isActive && clampedLevel > 0.005 {
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [.green, .yellow, .red],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(4, proxy.size.width * clampedLevel))
                            .animation(.linear(duration: 0.1), value: clampedLevel)
                    }
                }
            }
            .frame(height: 4.5)
        }
        .accessibilityLabel(isActive ? "Microphone level \(Int(clampedLevel * 100)) percent" : "Microphone idle")
    }
}

private struct QuickTogglePill: View {
    let title: String
    let isOn: Bool
    let activeColor: Color
    let helpText: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(isOn ? Color.white : Color.secondary)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(
                    Capsule()
                        .fill(isOn ? activeColor : Color.primary.opacity(0.06))
                )
        }
        .buttonStyle(.plain)
        .help(helpText)
    }
}
