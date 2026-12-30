import AppKit
import AVFoundation
import MicroSIPCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

@Observable
@MainActor
private final class MicTestController {
    var isRunning = false
    var level: Float = 0
    var errorMessage: String?

    func toggle(using manager: any AudioDeviceManaging, deviceUID: String?) async {
        if isRunning {
            stop(using: manager)
            return
        }

        errorMessage = nil
        let granted = await ensureMicrophonePermission()
        guard granted else {
            errorMessage = "Microphone access denied. Enable MicroSIP in System Settings → Privacy & Security → Microphone."
            return
        }

        do {
            isRunning = true
            level = 0
            try manager.startMicTest(deviceUID: deviceUID) { [weak self] newLevel in
                Task { @MainActor [weak self] in
                    guard let self, self.isRunning else { return }
                    self.level = newLevel
                }
            }
        } catch {
            isRunning = false
            level = 0
            errorMessage = error.localizedDescription
        }
    }

    func stop(using manager: any AudioDeviceManaging) {
        manager.stopMicTest()
        isRunning = false
        level = 0
    }

    private func ensureMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }
}

@MainActor
struct AudioSettingsView: View {
    @Environment(PhoneState.self) private var phoneState

    @State private var micTester = MicTestController()
    @State private var isTestingRingtone = false
    @State private var ringtoneResetTask: Task<Void, Never>?
    @State private var inputGain: Double = 1.0
    @State private var outputGain: Double = 1.0

    private static let systemDefaultTag = "__SYSTEM_DEFAULT__"

    private var outputDevices: [AudioDeviceInfo] {
        phoneState.audioDevices.filter(\.hasOutput)
    }

    private var inputDevices: [AudioDeviceInfo] {
        phoneState.audioDevices.filter(\.hasInput)
    }

    var body: some View {
        Form {
            if let notice = phoneState.audioNotice, !notice.isEmpty {
                Section {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }
            }

            audioDevicesSection
            ringtoneSection
            micTestSection
            processingSection
        }
        .formStyle(.grouped)
        .onAppear {
            inputGain = Double(phoneState.settings.inputGain)
            outputGain = Double(phoneState.settings.outputGain)
        }
        .onChange(of: phoneState.settings.inputGain) { _, newValue in
            inputGain = Double(newValue)
        }
        .onChange(of: phoneState.settings.outputGain) { _, newValue in
            outputGain = Double(newValue)
        }
        .onChange(of: phoneState.settings.inputDeviceUID) { _, newUID in
            if micTester.isRunning {
                micTester.stop(using: phoneState.audioDeviceManager)
                Task {
                    await micTester.toggle(using: phoneState.audioDeviceManager, deviceUID: newUID)
                }
            }
        }
        .onDisappear {
            ringtoneResetTask?.cancel()
            ringtoneResetTask = nil
            isTestingRingtone = false
            micTester.stop(using: phoneState.audioDeviceManager)
            phoneState.ringtonePlayer.stopRinging()
        }
    }

    // MARK: - Sections

    private var audioDevicesSection: some View {
        Section("Audio Devices") {
            devicePicker(
                title: "Ringtone Device",
                selectedUID: phoneState.settings.ringtoneDeviceUID,
                devices: outputDevices,
                isInput: false
            ) { uid in
                Task { await phoneState.selectAudioDevice(role: .ringtone, uid: uid) }
            }

            devicePicker(
                title: "Speaker / Output Device",
                selectedUID: phoneState.settings.outputDeviceUID,
                devices: outputDevices,
                isInput: false
            ) { uid in
                Task { await phoneState.selectAudioDevice(role: .output, uid: uid) }
            }

            devicePicker(
                title: "Microphone / Input Device",
                selectedUID: phoneState.settings.inputDeviceUID,
                devices: inputDevices,
                isInput: true
            ) { uid in
                Task { await phoneState.selectAudioDevice(role: .input, uid: uid) }
            }
        }
    }

    private func devicePicker(
        title: String,
        selectedUID: String?,
        devices: [AudioDeviceInfo],
        isInput: Bool,
        onSelect: @escaping (String?) -> Void
    ) -> some View {
        let currentTag = selectedUID ?? Self.systemDefaultTag
        let hasMissingSelection = selectedUID != nil && !devices.contains(where: { $0.id == selectedUID })

        return Picker(title, selection: Binding(
            get: { currentTag },
            set: { newTag in
                onSelect(newTag == Self.systemDefaultTag ? nil : newTag)
            }
        )) {
            Text("System Default").tag(Self.systemDefaultTag)
            if hasMissingSelection, let missingUID = selectedUID {
                Text("Unavailable Device (Fallback to Default)").tag(missingUID)
            }
            ForEach(devices) { device in
                let isSystemDefault = isInput ? device.isDefaultInput : device.isDefaultOutput
                Text(isSystemDefault ? "\(device.name) (Default)" : device.name)
                    .tag(device.id)
            }
        }
    }

    private var ringtoneSection: some View {
        Section("Ringtone") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Custom Ringtone File")
                    Spacer()
                    Button("Browse…") {
                        chooseRingtoneFile()
                    }
                    .controlSize(.small)

                    if !phoneState.settings.customRingtonePath.isEmpty {
                        Button("Clear") {
                            Task {
                                await phoneState.updateSettings { $0.customRingtonePath = "" }
                            }
                        }
                        .controlSize(.small)
                    }
                }

                Text(
                    phoneState.settings.customRingtonePath.isEmpty
                        ? "Built-in Dual-Tone Ring (440 + 480 Hz)"
                        : phoneState.settings.customRingtonePath
                )
                .font(.caption.monospaced())
                .foregroundStyle(phoneState.settings.customRingtonePath.isEmpty ? .secondary : .primary)
                .lineLimit(2)
                .truncationMode(.middle)
            }

            HStack {
                Button {
                    toggleRingtoneTest()
                } label: {
                    Label(
                        isTestingRingtone ? "Stop Ringtone" : "Test Ringtone",
                        systemImage: isTestingRingtone ? "stop.fill" : "bell.and.waves.left.and.right"
                    )
                }

                Spacer()

                if isTestingRingtone {
                    Text("Playing on selected ringtone device…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var micTestSection: some View {
        Section("Microphone Test") {
            HStack(spacing: 12) {
                Button {
                    let selectedUID = resolvedInputDeviceUID
                    Task {
                        await micTester.toggle(
                            using: phoneState.audioDeviceManager,
                            deviceUID: selectedUID
                        )
                    }
                } label: {
                    Label(
                        micTester.isRunning ? "Stop Test" : "Test Mic",
                        systemImage: micTester.isRunning ? "mic.slash.fill" : "mic.fill"
                    )
                }
                .tint(micTester.isRunning ? .red : .accentColor)

                MicLevelMeterBar(level: micTester.level, isActive: micTester.isRunning)
                    .frame(height: 12)
            }

            if let errorMessage = micTester.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if micTester.isRunning {
                Text("Speak into the selected microphone to verify input level. The mic is released automatically when you leave this tab.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var processingSection: some View {
        Section("Audio Processing") {
            Toggle("Echo Cancellation", isOn: Binding(
                get: { phoneState.settings.echoCancellation },
                set: { newValue in
                    Task { await phoneState.updateSettings { $0.echoCancellation = newValue } }
                }
            ))

            Toggle("Voice Activity Detection (VAD)", isOn: Binding(
                get: { phoneState.settings.vadEnabled },
                set: { newValue in
                    Task { await phoneState.updateSettings { $0.vadEnabled = newValue } }
                }
            ))

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Input Gain")
                    Spacer()
                    Text("\(Int((inputGain * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $inputGain, in: 0.0...2.0, step: 0.05, onEditingChanged: { editing in
                    if !editing {
                        let gain = Float(inputGain)
                        Task { await phoneState.updateSettings { $0.inputGain = gain } }
                    }
                })
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Output Gain")
                    Spacer()
                    Text("\(Int((outputGain * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $outputGain, in: 0.0...2.0, step: 0.05, onEditingChanged: { editing in
                    if !editing {
                        let gain = Float(outputGain)
                        Task { await phoneState.updateSettings { $0.outputGain = gain } }
                    }
                })
            }
        }
    }

    // MARK: - Helpers

    private var resolvedInputDeviceUID: String? {
        let resolution = phoneState.audioDeviceManager.resolveSelection(
            savedInputUID: phoneState.settings.inputDeviceUID,
            savedOutputUID: phoneState.settings.outputDeviceUID,
            savedRingtoneUID: phoneState.settings.ringtoneDeviceUID,
            available: phoneState.audioDevices
        )
        return resolution.captureDevice?.id
    }

    private func toggleRingtoneTest() {
        ringtoneResetTask?.cancel()
        ringtoneResetTask = nil

        if isTestingRingtone {
            phoneState.ringtonePlayer.stopRinging()
            isTestingRingtone = false
            return
        }

        let resolution = phoneState.audioDeviceManager.resolveSelection(
            savedInputUID: phoneState.settings.inputDeviceUID,
            savedOutputUID: phoneState.settings.outputDeviceUID,
            savedRingtoneUID: phoneState.settings.ringtoneDeviceUID,
            available: phoneState.audioDevices
        )

        isTestingRingtone = true
        phoneState.ringtonePlayer.playTestRingtone(
            deviceUID: resolution.ringtoneDevice?.id,
            customFilePath: phoneState.settings.customRingtonePath
        )

        ringtoneResetTask = Task {
            try? await Task.sleep(for: .seconds(2.1))
            guard !Task.isCancelled else { return }
            isTestingRingtone = false
        }
    }

    private func chooseRingtoneFile() {
        let panel = NSOpenPanel()
        panel.title = "Select Custom Ringtone"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            .wav,
            .aiff,
            .mp3,
            .mpeg4Audio
        ]

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.path
        Task {
            await phoneState.updateSettings { $0.customRingtonePath = path }
        }
    }
}

@MainActor
private struct MicLevelMeterBar: View {
    let level: Float
    let isActive: Bool

    var body: some View {
        GeometryReader { proxy in
            let clamped = CGFloat(min(1.0, max(0.0, level)))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.18))

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.green, .yellow, .red],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: isActive ? max(0, proxy.size.width * clamped) : 0)
                    .animation(.easeOut(duration: 0.08), value: level)
            }
        }
    }
}
