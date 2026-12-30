import AppKit
import MicroSIPCore
import SwiftUI

struct DialerView: View {
    @Environment(PhoneState.self) private var phoneState
    @State private var lastSentDtmf: String = ""
    @FocusState private var isDialFieldFocused: Bool

    private struct KeypadKey: Identifiable {
        let digit: String
        let letters: String
        var id: String { digit }
    }

    private static let keypadRows: [[KeypadKey]] = [
        [
            KeypadKey(digit: "1", letters: ""),
            KeypadKey(digit: "2", letters: "ABC"),
            KeypadKey(digit: "3", letters: "DEF")
        ],
        [
            KeypadKey(digit: "4", letters: "GHI"),
            KeypadKey(digit: "5", letters: "JKL"),
            KeypadKey(digit: "6", letters: "MNO")
        ],
        [
            KeypadKey(digit: "7", letters: "PQRS"),
            KeypadKey(digit: "8", letters: "TUV"),
            KeypadKey(digit: "9", letters: "WXYZ")
        ],
        [
            KeypadKey(digit: "*", letters: ""),
            KeypadKey(digit: "0", letters: "+"),
            KeypadKey(digit: "#", letters: "")
        ]
    ]

    private var isDtmfMode: Bool {
        phoneState.selectedCall?.state == .confirmed
    }

    private var canDial: Bool {
        !phoneState.dialInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canRedial: Bool {
        !phoneState.callHistory.isEmpty
    }

    var body: some View {
        @Bindable var state = phoneState

        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 12) {
                if !phoneState.activeCalls.isEmpty {
                    activeCallsSection
                }

                // Number / SIP URI input bar
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        TextField("Number or sip:user@host:port", text: $state.dialInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 14, weight: .medium, design: .monospaced))
                            .focused($isDialFieldFocused)
                            .onSubmit {
                                triggerDial()
                            }

                        if !phoneState.dialInput.isEmpty {
                            Button {
                                phoneState.dialInput = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Clear")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isDialFieldFocused ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.12),
                                lineWidth: isDialFieldFocused ? 1.5 : 0.75
                            )
                    )

                    if isDtmfMode {
                        HStack(spacing: 4) {
                            Image(systemName: "dial.medium.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                            Text(lastSentDtmf.isEmpty ? "Keypad sends DTMF tones to active call" : "DTMF sent: \(lastSentDtmf)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                            Spacer()
                            if !lastSentDtmf.isEmpty {
                                Button("Clear") {
                                    lastSentDtmf = ""
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 2)
                    }
                }

                // 3x4 Tactile DTMF Keypad
                VStack(spacing: 7) {
                    ForEach(Array(Self.keypadRows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 7) {
                            ForEach(row) { key in
                                KeypadButton(
                                    digit: key.digit,
                                    letters: key.letters,
                                    isDtmfMode: isDtmfMode
                                ) {
                                    handleKeypadPress(key.digit)
                                }
                                .contextMenu {
                                    if key.digit == "0" {
                                        Button("Insert \"+\"") {
                                            phoneState.dialInput.append("+")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // Primary Action Row: Call / Redial / Pickup
                HStack(spacing: 8) {
                    Button {
                        Task { await phoneState.redialLast() }
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13, weight: .semibold))
                            Text("Redial")
                                .font(.system(size: 9.5, weight: .medium))
                        }
                        .frame(width: 60, height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canRedial)
                    .opacity(canRedial ? 1 : 0.45)
                    .help("Redial last called number")

                    Button {
                        triggerDial()
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "phone.fill")
                                .font(.system(size: 14, weight: .semibold))
                            Text("Call")
                                .font(.system(size: 13.5, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(canDial ? Color.green : Color.green.opacity(0.45))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canDial)
                    .help("Dial entered number or SIP URI (Return)")

                    Button {
                        triggerPickup()
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "phone.down.waves.left.and.right")
                                .font(.system(size: 13, weight: .semibold))
                            Text(pickupButtonLabel)
                                .font(.system(size: 9.5, weight: .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .frame(width: 60, height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(phoneState.activeAccount == nil)
                    .opacity(phoneState.activeAccount == nil ? 0.45 : 1)
                    .help("Call Pickup (\(phoneState.settings.callPickupCode) prefix)")
                }
            }
            .padding(12)
        }
        .onChange(of: phoneState.selectedCallID) { _, _ in
            lastSentDtmf = ""
        }
    }

    // MARK: - Active Calls Section

    @ViewBuilder
    private var activeCallsSection: some View {
        VStack(spacing: 8) {
            if phoneState.activeCalls.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(phoneState.activeCalls.enumerated()), id: \.element.id) { index, call in
                            let isSelected = phoneState.selectedCall?.id == call.id
                            Button {
                                phoneState.selectedCallID = call.id
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(call.isOnHold ? Color.orange : Color.green)
                                        .frame(width: 6, height: 6)

                                    Text("L\(index + 1): \(call.remoteDisplayName)")
                                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .frame(maxWidth: 110, alignment: .leading)

                                    if call.isOnHold {
                                        Text("HOLD")
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundStyle(.orange)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4.5)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? Color.accentColor.opacity(0.16) : Color(nsColor: .controlBackgroundColor))
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            isSelected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                                            lineWidth: 0.75
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if let selectedCall = phoneState.selectedCall {
                ActiveCallCardView(call: selectedCall)
            }
        }
    }

    // MARK: - Actions

    private var pickupButtonLabel: String {
        let code = phoneState.settings.callPickupCode.trimmingCharacters(in: .whitespacesAndNewlines)
        return code.isEmpty ? "Pickup" : "Pickup \(code)"
    }

    private func handleKeypadPress(_ digit: String) {
        if isDtmfMode {
            lastSentDtmf.append(digit)
            Task { await phoneState.sendDtmf(digit: digit) }
        } else {
            let isOptionPressed = NSEvent.modifierFlags.contains(.option)
            if digit == "0" && isOptionPressed {
                phoneState.dialInput.append("+")
            } else {
                phoneState.dialInput.append(digit)
            }
        }
    }

    private func triggerDial() {
        let trimmed = phoneState.dialInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task { await phoneState.dial(trimmed) }
    }

    private func triggerPickup() {
        let target = phoneState.dialInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.isEmpty {
            let code = phoneState.settings.callPickupCode.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !code.isEmpty else { return }
            Task { await phoneState.dial(code, useLocalAccount: false) }
        } else {
            Task { await phoneState.callPickup(target: target) }
        }
    }
}

private struct KeypadButton: View {
    let digit: String
    let letters: String
    let isDtmfMode: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(digit)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)

                Text(letters.isEmpty ? " " : letters)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .tracking(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isHovering
                            ? Color(nsColor: .selectedControlColor).opacity(0.18)
                            : Color(nsColor: .controlBackgroundColor)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isDtmfMode ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.08),
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(digit == "0" && !isDtmfMode ? "Click for 0, Option-click or right-click for +" : "")
    }
}
