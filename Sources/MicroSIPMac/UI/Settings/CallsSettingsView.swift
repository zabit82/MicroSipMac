import MicroSIPCore
import SwiftUI

@MainActor
struct CallsSettingsView: View {
    @Environment(PhoneState.self) private var phoneState

    @State private var callPickupCode = "**"

    var body: some View {
        Form {
            Section("Incoming Calls") {
                Toggle("Auto-Answer Incoming Calls", isOn: Binding(
                    get: { phoneState.settings.autoAnswerEnabled },
                    set: { newValue in
                        Task { await phoneState.updateSettings { $0.autoAnswerEnabled = newValue } }
                    }
                ))

                LabeledContent("Auto-Answer Delay") {
                    Stepper(
                        value: Binding(
                            get: { phoneState.settings.autoAnswerDelay },
                            set: { newValue in
                                let clamped = min(30, max(0, newValue))
                                Task { await phoneState.updateSettings { $0.autoAnswerDelay = clamped } }
                            }
                        ),
                        in: 0...30
                    ) {
                        Text(
                            phoneState.settings.autoAnswerDelay == 0
                                ? "Immediate (0 sec)"
                                : "\(phoneState.settings.autoAnswerDelay) sec"
                        )
                        .monospacedDigit()
                    }
                }
                .disabled(!phoneState.settings.autoAnswerEnabled)

                Toggle("Do Not Disturb (DND)", isOn: Binding(
                    get: { phoneState.settings.dndEnabled },
                    set: { newValue in
                        Task { await phoneState.updateSettings { $0.dndEnabled = newValue } }
                    }
                ))
                Text("Automatically rejects incoming calls with 486 Busy Here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Call Waiting", isOn: Binding(
                    get: { phoneState.settings.callWaitingEnabled },
                    set: { newValue in
                        Task { await phoneState.updateSettings { $0.callWaitingEnabled = newValue } }
                    }
                ))
                Text("Allow incoming calls while another call is already in progress.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("PBX Features") {
                HStack(spacing: 8) {
                    TextField("Call Pickup Code", text: $callPickupCode, prompt: Text("**"))
                        .onSubmit {
                            commitPickupCode()
                        }

                    if callPickupCode != phoneState.settings.callPickupCode {
                        Button("Save") {
                            commitPickupCode()
                        }
                        .controlSize(.small)
                    }
                }
                Text("Prefix dialed before a target extension for directed call pickup (default: **).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Window") {
                Toggle("Always on Top", isOn: Binding(
                    get: { phoneState.settings.alwaysOnTop },
                    set: { newValue in
                        Task { await phoneState.updateSettings { $0.alwaysOnTop = newValue } }
                    }
                ))
                Text("Keep the main MicroSIP window floating above other application windows.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            callPickupCode = phoneState.settings.callPickupCode
        }
        .onChange(of: phoneState.settings.callPickupCode) { _, newValue in
            if callPickupCode != newValue {
                callPickupCode = newValue
            }
        }
        .onDisappear {
            if callPickupCode != phoneState.settings.callPickupCode {
                commitPickupCode()
            }
        }
    }

    private func commitPickupCode() {
        let trimmed = callPickupCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? "**" : trimmed
        callPickupCode = value
        Task {
            await phoneState.updateSettings { $0.callPickupCode = value }
        }
    }
}
