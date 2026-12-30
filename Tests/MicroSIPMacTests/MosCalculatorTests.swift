import Testing
@testable import MicroSIPCore

@Suite("MosCalculator")
struct MosCalculatorTests {
    @Test("Clean link with low jitter and RTT yields high MOS (> 4.2 and <= 4.5)")
    func testCleanLinkMOS() {
        let mos = MosCalculator.computeMOS(
            deltaPackets: 500,
            deltaLoss: 0,
            jitterMs: 5.0,
            rttMs: 20.0
        )
        #expect(mos.isFinite)
        #expect(mos > 4.2)
        #expect(mos <= 4.5)
    }

    @Test("Heavy packet loss, high jitter, and high RTT yield degraded MOS >= 1.0")
    func testHeavyLossAndLatencyMOS() {
        let mos = MosCalculator.computeMOS(
            deltaPackets: 70,
            deltaLoss: 30,
            jitterMs: 80.0,
            rttMs: 300.0
        )
        #expect(mos.isFinite)
        #expect(mos >= 1.0)
        #expect(mos < 2.5)
    }

    @Test("Zero-packet sampling window never produces NaN or Infinity and stays in [1.0, 4.5]")
    func testZeroPacketsGuard() {
        let mos = MosCalculator.computeMOS(
            deltaPackets: 0,
            deltaLoss: 0,
            jitterMs: 0.0,
            rttMs: 0.0
        )
        #expect(mos.isFinite)
        #expect(!mos.isNaN)
        #expect(mos >= 4.2)
        #expect(mos <= 4.5)
    }

    @Test("100% loss with zero received packets clamps cleanly to [1.0, 4.5]")
    func testTotalLossClampsToMinimum() {
        let mos = MosCalculator.computeMOS(
            deltaPackets: 0,
            deltaLoss: 100,
            jitterMs: 120.0,
            rttMs: 600.0
        )
        #expect(mos.isFinite)
        #expect(mos == 1.0)
    }

    @Test("Negative, NaN, and infinite jitter or RTT inputs never produce NaN or out-of-range MOS")
    func testSanitizesInvalidMetricInputs() {
        let negativeInputs = MosCalculator.computeMOS(
            deltaPackets: 200,
            deltaLoss: 0,
            jitterMs: -15.0,
            rttMs: -50.0
        )
        #expect(negativeInputs.isFinite)
        #expect(negativeInputs >= 1.0 && negativeInputs <= 4.5)

        let nanInputs = MosCalculator.computeMOS(
            deltaPackets: 200,
            deltaLoss: 2,
            jitterMs: .nan,
            rttMs: .nan
        )
        #expect(nanInputs.isFinite)
        #expect(nanInputs >= 1.0 && nanInputs <= 4.5)

        let infiniteLatency = MosCalculator.computeMOS(
            deltaPackets: 200,
            deltaLoss: 0,
            jitterMs: .infinity,
            rttMs: .infinity
        )
        #expect(infiniteLatency.isFinite)
        #expect(infiniteLatency == 1.0)

        let negInfiniteLatency = MosCalculator.computeMOS(
            deltaPackets: 200,
            deltaLoss: 0,
            jitterMs: -.infinity,
            rttMs: -.infinity
        )
        #expect(negInfiniteLatency.isFinite)
        #expect(negInfiniteLatency >= 1.0 && negInfiniteLatency <= 4.5)
    }

    @Test("MOS monotonically degrades as packet loss increases")
    func testMonotonicDegradationWithLoss() {
        let loss0 = MosCalculator.computeMOS(deltaPackets: 100, deltaLoss: 0, jitterMs: 5, rttMs: 30)
        let loss5 = MosCalculator.computeMOS(deltaPackets: 95, deltaLoss: 5, jitterMs: 5, rttMs: 30)
        let loss20 = MosCalculator.computeMOS(deltaPackets: 80, deltaLoss: 20, jitterMs: 5, rttMs: 30)
        let loss50 = MosCalculator.computeMOS(deltaPackets: 50, deltaLoss: 50, jitterMs: 5, rttMs: 30)

        #expect(loss0 > loss5)
        #expect(loss5 > loss20)
        #expect(loss20 >= loss50)
        #expect(loss50 >= 1.0)
    }
}
