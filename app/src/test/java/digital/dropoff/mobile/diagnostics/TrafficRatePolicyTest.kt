package digital.dropoff.mobile.diagnostics

import org.junit.Assert.assertEquals
import org.junit.Test

class TrafficRatePolicyTest {
    @Test fun calculatesByteRatesFromMonotonicCounters() {
        val rate = TrafficRatePolicy.calculate(1_000L, 2_000L, 3_000L, 6_000L, 2_000L)
        assertEquals(1_000L, rate.uploadBytesPerSecond)
        assertEquals(2_000L, rate.downloadBytesPerSecond)
    }

    @Test fun firstSampleAndCounterResetProduceZeroRate() {
        assertEquals(TrafficRatePolicy.Rate(0L, 0L), TrafficRatePolicy.calculate(null, null, 50L, 100L, 0L))
        assertEquals(TrafficRatePolicy.Rate(0L, 0L), TrafficRatePolicy.calculate(500L, 700L, 100L, 200L, 1_000L))
    }
}
