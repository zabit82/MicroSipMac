import MicroSIPCore
import SwiftUI

struct ActiveCallCardView: View {
    @Environment(PhoneState.self) private var phoneState
    let call: CallSession

    @State private var showTransferSheet = false
    @State private var showStatsPopover = false

    private var stateBadge: (label: String, color: Color) {
        if call.isOnHold {
            return ("On Hold", .orange)
        }
        switch call.state {
        case .calling:
            return ("Calling", .orange)
        case .early:
            return ("Ringing", .orange)
        case .connecting:
            return ("Connecting", .orange)
        case .confirmed:
            return ("Active", .green)
        case .incoming:
            return ("Incoming", .blue)
        case .disconnected:
            return ("Ended", .secondary)
        }
    }

    private var shortCodecName: String {
        guard !call.codecName.isEmpty else { return "" }
        return call.codecName.split(separator: "/").first.map(String.init) ?? call.codecName
    }

    private var isMediaEstablished: Bool {
        call.state == .confirmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top identity + badges row
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(call.remoteDisplayName.isEmpty ? call.remoteURI : call.remoteDisplayName)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(call.remoteURI)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 4) {
                    // Call State Badge
                    HStack(spacing: 4) {
                        Circle()
                            .fill(stateBadge.color)
                            .frame(width: 6, height: 6)
                        Text(stateBadge.label)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(stateBadge.color)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule()
                            .fill(stateBadge.color.opacity(0.14))
                    )

                    // Live Duration Timer
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let elapsed = callDuration(at: context.date)
                        Text(elapsed)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Metadata pills (SRTP, Codec, Local)
            HStack(spacing: 5) {
                if call.isSrtpActive {
                    HStack(spacing: 3) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text("SRTP")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(.green)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(Color.green.opacity(0.13))
                    )
                }

                if !shortCodecName.isEmpty {
                    Text(shortCodecName)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(Color.primary.opacity(0.07))
                        )
                }

                if call.isLocalAccount {
                    Text("Direct")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(Color.primary.opacity(0.06))
                        )
                }

                if let stats = phoneState.callStats[call.id] {
                    Spacer()
                    Text(String(format: "MOS %.1f", stats.mos))
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(mosColor(stats.mos))
                }
            }

            // Call Controls Row
            HStack(spacing: 6) {
                CallControlButton(
                    icon: call.isMuted ? "mic.slash.fill" : "mic.fill",
                    label: call.isMuted ? "Unmute" : "Mute",
                    isActive: call.isMuted,
                    activeTint: .red
                ) {
                    Task { await phoneState.toggleMute(callID: call.id) }
                }

                CallControlButton(
                    icon: call.isOnHold ? "play.fill" : "pause.fill",
                    label: call.isOnHold ? "Resume" : "Hold",
                    isActive: call.isOnHold,
                    activeTint: .orange,
                    isDisabled: !isMediaEstablished
                ) {
                    Task { await phoneState.toggleHold(callID: call.id) }
                }

                CallControlButton(
                    icon: "arrow.triangle.branch",
                    label: "Transfer",
                    isActive: false,
                    activeTint: .accentColor,
                    isDisabled: !isMediaEstablished
                ) {
                    showTransferSheet = true
                }

                CallControlButton(
                    icon: "waveform.path.ecg",
                    label: "Stats",
                    isActive: showStatsPopover,
                    activeTint: .accentColor
                ) {
                    showStatsPopover.toggle()
                }
                .popover(isPresented: $showStatsPopover, arrowEdge: .bottom) {
                    CallStatsPopoverView(call: call)
                }

                Button {
                    Task { await phoneState.hangup(callID: call.id) }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "phone.down.fill")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Hangup")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.red)
                    )
                }
                .buttonStyle(.plain)
                .help("End call")
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(stateBadge.color.opacity(0.32), lineWidth: 1)
        )
        .sheet(isPresented: $showTransferSheet) {
            TransferSheetView(call: call)
        }
    }

    private func callDuration(at now: Date) -> String {
        let reference = call.connectedAt ?? call.startedAt
        let totalSeconds = max(0, Int(now.timeIntervalSince(reference)))
        let hrs = totalSeconds / 3600
        let mins = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", hrs, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }

    private func mosColor(_ mos: Double) -> Color {
        switch mos {
        case 4.0...: return .green
        case 3.5..<4.0: return .teal
        case 3.0..<3.5: return .orange
        default: return .red
        }
    }
}

private struct CallControlButton: View {
    let icon: String
    let label: String
    let isActive: Bool
    let activeTint: Color
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(label)
                    .font(.system(size: 9, weight: .medium))
            }
            .foregroundStyle(isActive ? Color.white : Color.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? activeTint : Color.primary.opacity(0.065))
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
    }
}
