import MicroSIPCore
import SwiftUI

struct TransferSheetView: View {
    @Environment(PhoneState.self) private var phoneState
    @Environment(\.dismiss) private var dismiss

    let call: CallSession

    private enum TransferMode: String, CaseIterable, Identifiable {
        case blind = "Blind Transfer"
        case attended = "Attended Transfer"

        var id: String { rawValue }
    }

    @State private var mode: TransferMode = .blind
    @State private var targetDestination: String = ""

    private var otherCalls: [CallSession] {
        phoneState.activeCalls.filter { $0.id != call.id }
    }

    private var canBlindTransfer: Bool {
        !targetDestination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            VStack(alignment: .leading, spacing: 3) {
                Text("Transfer Call")
                    .font(.headline)
                Text("Transferring \(call.remoteDisplayName.isEmpty ? call.remoteURI : call.remoteDisplayName)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Picker("Transfer Mode", selection: $mode) {
                ForEach(TransferMode.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch mode {
            case .blind:
                blindTransferSection
            case .attended:
                attendedTransferSection
            }

            Divider()

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                if mode == .blind {
                    Button("Transfer") {
                        performBlindTransfer()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canBlindTransfer)
                }
            }
        }
        .padding(16)
        .frame(width: 360)
        .onAppear {
            if !otherCalls.isEmpty {
                mode = .attended
            }
        }
    }

    // MARK: - Blind Transfer

    private var blindTransferSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Destination Number or SIP URI")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("e.g. 102 or sip:102@pbx.local", text: $targetDestination)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .onSubmit {
                    performBlindTransfer()
                }

            Text("Immediately sends SIP REFER to redirect this call without speaking to the destination first.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Attended Transfer

    private var attendedTransferSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if otherCalls.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "phone.arrow.right")
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary)
                    Text("No Other Active Calls")
                        .font(.subheadline.weight(.semibold))
                    Text("Place or answer another call first, then bridge the two lines here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )
            } else {
                Text("Select an active or held call to bridge with:")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(spacing: 6) {
                    ForEach(otherCalls) { targetCall in
                        Button {
                            Task {
                                await phoneState.attendedTransfer(
                                    callID: call.id,
                                    toCallID: targetCall.id
                                )
                            }
                            dismiss()
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(targetCall.isOnHold ? Color.orange : Color.green)
                                    .frame(width: 7, height: 7)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(targetCall.remoteDisplayName.isEmpty ? targetCall.remoteURI : targetCall.remoteDisplayName)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .lineLimit(1)
                                    Text(targetCall.remoteURI)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Text(targetCall.isOnHold ? "On Hold" : "Active")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(targetCall.isOnHold ? .orange : .green)

                                Image(systemName: "arrow.triangle.merge")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func performBlindTransfer() {
        let trimmed = targetDestination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task {
            await phoneState.blindTransfer(callID: call.id, to: trimmed)
        }
        dismiss()
    }
}
