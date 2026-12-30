import MicroSIPCore
import SwiftUI

struct CallStatsPopoverView: View {
    @Environment(PhoneState.self) private var phoneState
    let call: CallSession

    private var stats: CallStats? {
        phoneState.callStats[call.id]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Media & RTP Stats", systemImage: "waveform.path.ecg")
                    .font(.system(size: 12.5, weight: .semibold))

                Spacer()

                if let stats {
                    mosBadge(stats.mos)
                }
            }

            Divider()

            if let stats {
                VStack(spacing: 6) {
                    statRow(
                        label: "Codec",
                        value: "\(stats.codecName.isEmpty ? "Unknown" : stats.codecName) · \(formattedClockRate(stats.clockRate))",
                        monospaced: true
                    )

                    statRow(
                        label: "Encryption",
                        value: stats.isSrtp ? "SRTP Encrypted" : "Unencrypted RTP",
                        valueColor: stats.isSrtp ? .green : .secondary
                    )

                    statRow(
                        label: "Remote RTP",
                        value: stats.remoteRtpAddress.isEmpty ? "—" : stats.remoteRtpAddress,
                        monospaced: true
                    )

                    Divider()

                    statRow(
                        label: "Packets (RX / TX)",
                        value: "\(stats.rxPackets) / \(stats.txPackets)",
                        monospaced: true
                    )

                    statRow(
                        label: "Packet Loss",
                        value: String(format: "%u (%.1f%%)", stats.rxLoss, stats.rxLossPercent),
                        valueColor: stats.rxLossPercent >= 3.0 ? .red : (stats.rxLossPercent >= 1.0 ? .orange : .primary),
                        monospaced: true
                    )

                    statRow(
                        label: "Jitter",
                        value: String(format: "%.1f ms", stats.jitterMs),
                        valueColor: stats.jitterMs >= 40 ? .orange : .primary,
                        monospaced: true
                    )

                    statRow(
                        label: "Round-Trip (RTT)",
                        value: String(format: "%.1f ms", stats.rttMs),
                        valueColor: stats.rttMs >= 250 ? .orange : .primary,
                        monospaced: true
                    )

                    Divider()

                    // Visual MOS bar
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Quality (MOS)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.2f / 4.50 · %@", stats.mos, mosQualityLabel(stats.mos)))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(mosColor(stats.mos))
                        }

                        GeometryReader { proxy in
                            let fraction = max(0, min(1, (stats.mos - 1.0) / 3.5))
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(0.08))
                                Capsule()
                                    .fill(mosColor(stats.mos))
                                    .frame(width: max(6, proxy.size.width * fraction))
                            }
                        }
                        .frame(height: 5)
                    }
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                    Text("Waiting for RTP media stream…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
        }
        .padding(12)
        .frame(width: 285)
    }

    private func statRow(
        label: String,
        value: String,
        valueColor: Color = .primary,
        monospaced: Bool = false
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Text(value)
                .font(monospaced ? .system(size: 11, weight: .medium, design: .monospaced) : .system(size: 11, weight: .medium))
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func mosBadge(_ mos: Double) -> some View {
        let color = mosColor(mos)
        return Text(String(format: "MOS %.1f", mos))
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(color.opacity(0.14))
            )
    }

    private func formattedClockRate(_ clockRate: Int) -> String {
        guard clockRate > 0 else { return "—" }
        if clockRate % 1000 == 0 {
            return "\(clockRate / 1000) kHz"
        }
        return "\(clockRate) Hz"
    }

    private func mosColor(_ mos: Double) -> Color {
        switch mos {
        case 4.0...: return .green
        case 3.5..<4.0: return .teal
        case 3.0..<3.5: return .orange
        default: return .red
        }
    }

    private func mosQualityLabel(_ mos: Double) -> String {
        switch mos {
        case 4.0...: return "Excellent"
        case 3.5..<4.0: return "Good"
        case 3.0..<3.5: return "Fair"
        default: return "Poor"
        }
    }
}
