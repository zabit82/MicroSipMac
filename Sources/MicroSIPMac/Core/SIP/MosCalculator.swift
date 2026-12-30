import Foundation

/// ITU-T G.107 E-model MOS estimator modeled on MicroSIP's `msip_call_statistics`.
public enum MosCalculator: Sendable {
    /// Local packetization / processing delay (ms), matching MicroSIP `LOCAL_DELAY`.
    public static let localDelayMs: Double = 30.0

    /// Default macOS CoreAudio playback buffer latency (ms).
    public static let defaultPlayLatencyMs: Double = 20.0

    /// Default macOS CoreAudio capture buffer latency (ms).
    public static let defaultRecLatencyMs: Double = 20.0

    /// Minimum valid MOS score.
    public static let minimumMOS: Double = 1.0

    /// Maximum valid MOS score.
    public static let maximumMOS: Double = 4.5

    /// Computes a Mean Opinion Score (MOS) clamped strictly to `[1.0, 4.5]`.
    ///
    /// Guards against zero-packet windows (`deltaPackets == 0 && deltaLoss == 0`) as well
    /// as negative, `NaN`, or infinite jitter/RTT measurements so the result is always finite
    /// and within `[1.0, 4.5]`.
    public static func computeMOS(
        deltaPackets: UInt32,
        deltaLoss: UInt32,
        jitterMs: Double,
        rttMs: Double
    ) -> Double {
        let safeJitter = sanitizeMetric(jitterMs)
        let safeRtt = sanitizeMetric(rttMs)

        let lossRatio: Double
        if deltaPackets == 0 && deltaLoss == 0 {
            // No media observed in this sampling window (e.g. call start or hold/unhold):
            // evaluate as a clean link rather than penalizing as 100% packet loss.
            lossRatio = 0.0
        } else {
            let total = Double(deltaPackets) + Double(deltaLoss)
            lossRatio = total > 0.0 ? min(max(Double(deltaLoss) / total, 0.0), 1.0) : 0.0
        }

        // MicroSIP E-model parameters (global.cpp:607-648)
        let a = 0.0
        let b = 19.8
        let c = 29.7

        let avgLatency = (safeRtt / 2.0) + localDelayMs + defaultPlayLatencyMs + defaultRecLatencyMs + safeJitter
        let d = avgLatency
        let excessDelay = d - 177.3
        let id = 0.024 * d + 0.11 * excessDelay * (excessDelay < 0.0 ? 0.0 : 1.0)
        let ie = a + b * log(1.0 + c * lossRatio)
        let rFactor = 94.2 - id - ie

        let rawMOS: Double
        if !rFactor.isFinite || rFactor < 0.0 {
            rawMOS = minimumMOS
        } else if rFactor > 100.0 {
            rawMOS = maximumMOS
        } else {
            rawMOS = 1.0 + 0.035 * rFactor + (7.10 / 1_000_000.0) * rFactor * (rFactor - 60.0) * (100.0 - rFactor)
        }

        guard rawMOS.isFinite else { return minimumMOS }
        return min(max(rawMOS, minimumMOS), maximumMOS)
    }

    private static func sanitizeMetric(_ value: Double) -> Double {
        if value.isNaN || value < 0.0 {
            return 0.0
        }
        if value.isInfinite {
            // Positive infinity represents unbounded latency, which drives MOS to minimumMOS.
            return 10_000.0
        }
        return value
    }
}
