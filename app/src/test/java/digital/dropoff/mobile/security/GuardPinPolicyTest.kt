package digital.dropoff.mobile.security

import org.junit.Assert.*
import org.junit.Test

class GuardPinPolicyTest {
    @Test fun verifierAcceptsOnlyMatchingPin() {
        val verifier = GuardPinPolicy.create("482916")
        assertTrue(GuardPinPolicy.verify("482916", verifier))
        assertFalse(GuardPinPolicy.verify("482917", verifier))
    }

    @Test fun rejectsWeakPin() {
        assertThrows(IllegalArgumentException::class.java) { GuardPinPolicy.create("111111") }
        assertThrows(IllegalArgumentException::class.java) { GuardPinPolicy.create("12345") }
    }
}
