package digital.dropoff.mobile.diagnostics

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertNotNull
import org.junit.Test

class ObservatorySelectionPolicyTest {
    private fun result(
        tag: String,
        success: Int = 1,
        total: Int = 1,
        median: Long? = 80,
        jitter: Long? = 4,
        loss: Int = ((total - success) * 100 / total),
    ) = NodeProbeResult(
        groupId = "profile",
        nodeTag = tag,
        method = PingMethod.HTTP_HEAD,
        successSamples = success,
        totalSamples = total,
        minLatencyMs = median,
        medianLatencyMs = median,
        averageLatencyMs = median,
        jitterMs = jitter,
        packetLossPercent = loss,
        checkedAtEpochMs = 1L,
    )

    @Test
    fun manualModeNeverReplacesTheUserSelection() {
        assertNull(ObservatorySelectionPolicy.choose(listOf(result("fast")), ObservatoryMode.MANUAL))
    }

    @Test
    fun autoModeChoosesTheLowestSingleRoundLatency() {
        val selected = ObservatorySelectionPolicy.choose(
            listOf(result("slow", median = 140), result("fast", median = 32)),
            ObservatoryMode.AUTO,
        )
        assertEquals("fast", selected?.nodeTag)
    }

    @Test
    fun lessPingUsesMedianLatencyWithPacketLossAsTieBreaker() {
        val selected = ObservatorySelectionPolicy.choose(
            listOf(
                result("fast-but-lossy", success = 2, total = 3, median = 20),
                result("slower-stable", success = 3, total = 3, median = 42),
            ),
            ObservatoryMode.LESS_PING,
        )
        // Less Ping minimizes median latency first; packet loss is a tie-breaker.
        assertEquals("fast-but-lossy", selected?.nodeTag)
    }

    @Test
    fun stabilityPrioritizesPacketLossThenJitterThenLatency() {
        val selected = ObservatorySelectionPolicy.choose(
            listOf(
                result("fast-but-lossy", success = 3, total = 5, median = 20, jitter = 1, loss = 40),
                result("stable", success = 5, total = 5, median = 75, jitter = 5, loss = 0),
                result("same-loss-high-jitter", success = 5, total = 5, median = 60, jitter = 18, loss = 0),
            ),
            ObservatoryMode.STABILITY,
        )
        assertEquals("stable", selected?.nodeTag)
    }

    @Test
    fun stabilityRejectsRoutesBelowSixtyPercentSuccess() {
        val selected = ObservatorySelectionPolicy.choose(
            listOf(
                result("unstable", success = 2, total = 5, median = 5, loss = 60),
                result("eligible", success = 3, total = 5, median = 90, loss = 40),
            ),
            ObservatoryMode.STABILITY,
        )
        assertNotNull(selected)
        assertEquals("eligible", selected?.nodeTag)
    }

    @Test
    fun storedValuesFallBackSafely() {
        assertEquals(PingMethod.HTTP_HEAD, PingMethod.fromStored("unknown"))
        assertEquals(ObservatoryMode.AUTO, ObservatoryMode.fromStored(null))
    }
}
