package digital.dropoff.mobile.security

import org.junit.Assert.*
import org.junit.Test

class GuardLockoutPolicyTest {
    @Test fun firstFourFailuresDoNotBlock() {
        var state = GuardLockoutPolicy.reset()
        repeat(4) { state = GuardLockoutPolicy.recordFailure(state, 1_000L) }
        assertEquals(4, state.failedAttempts)
        assertFalse(GuardLockoutPolicy.isBlocked(state, 1_000L))
    }

    @Test fun fifthFailureStartsThirtySecondBlock() {
        var state = GuardLockoutPolicy.reset()
        repeat(5) { state = GuardLockoutPolicy.recordFailure(state, 1_000L) }
        assertEquals(5, state.failedAttempts)
        assertEquals(31_000L, state.blockedUntilEpochMs)
        assertTrue(GuardLockoutPolicy.isBlocked(state, 30_999L))
        assertFalse(GuardLockoutPolicy.isBlocked(state, 31_000L))
    }

    @Test fun delayEscalatesAndCapsAtEightMinutes() {
        var state = GuardLockoutPolicy.reset()
        repeat(9) { state = GuardLockoutPolicy.recordFailure(state, 10_000L) }
        assertEquals(9, state.failedAttempts)
        assertEquals(490_000L, state.blockedUntilEpochMs)
    }

    @Test fun resetClearsFailureAndBlockState() {
        val reset = GuardLockoutPolicy.reset()
        assertEquals(0, reset.failedAttempts)
        assertEquals(0L, reset.blockedUntilEpochMs)
    }
}
