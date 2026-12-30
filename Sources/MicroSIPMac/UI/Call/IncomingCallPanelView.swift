import MicroSIPCore
import SwiftUI

struct IncomingCallPanelView: View {
    @Environment(PhoneState.self) private var phoneState

    var body: some View {
        Group {
            if let call = phoneState.incomingCall {
                incomingCard(for: call)
            } else {
                EmptyView()
            }
        }
    }

    private func incomingCard(for call: CallSession) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            // Caller Identity Header
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.green.opacity(0.18))
                        .frame(width: 40, height: 40)
                    Image(systemName: "phone.arrow.down.left.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.green)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Incoming Call")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)

                        Spacer()

                        Text(incomingPathLabel(for: call))
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(call.isLocalAccount ? Color.orange : Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule()
                                    .fill((call.isLocalAccount ? Color.orange : Color.accentColor).opacity(0.14))
                            )
                    }

                    Text(call.remoteDisplayName.isEmpty ? call.remoteURI : call.remoteDisplayName)
                        .font(.system(size: 15, weight: .bold))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(call.remoteURI)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            // Auto-Answer Countdown Bar
            if let remaining = phoneState.autoAnswerCountdown {
                let total = max(1, phoneState.settings.autoAnswerDelay)
                let progress = min(1.0, max(0.0, Double(remaining) / Double(total)))

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: "timer")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.blue)
                        Text("Auto-answering in \(remaining)s…")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.1))
                            Capsule()
                                .fill(Color.blue)
                                .frame(width: max(6, proxy.size.width * progress))
                                .animation(.linear(duration: 0.9), value: remaining)
                        }
                    }
                    .frame(height: 4)
                }
            }

            // Answer / Reject Action Buttons
            HStack(spacing: 10) {
                Button {
                    Task { await phoneState.rejectIncoming(callID: call.id) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "phone.down.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("Reject")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.red)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    Task { await phoneState.answerIncoming(callID: call.id) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "phone.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("Answer")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.green)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(width: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
    }

    private func incomingPathLabel(for call: CallSession) -> String {
        if call.isLocalAccount {
            return "Direct / Local"
        }
        return phoneState.activeAccount?.title ?? "Active Account"
    }
}
