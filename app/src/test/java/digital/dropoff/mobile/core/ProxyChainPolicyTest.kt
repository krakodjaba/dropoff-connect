package digital.dropoff.mobile.core

import org.junit.Assert.assertThrows
import org.junit.Test

class ProxyChainPolicyTest {
    private val available = setOf("entry", "relay", "exit")

    @Test fun acceptsOrderedChain() {
        ProxyChainPolicy.validate(listOf("entry", "relay", "exit"), available)
    }

    @Test fun rejectsRepeatedNodeAndCycles() {
        assertThrows(IllegalArgumentException::class.java) {
            ProxyChainPolicy.validate(listOf("entry", "relay", "entry"), available)
        }
    }

    @Test fun rejectsMissingNodes() {
        assertThrows(IllegalArgumentException::class.java) {
            ProxyChainPolicy.validate(listOf("entry", "missing"), available)
        }
    }

    @Test fun rejectsMoreThanThreeHops() {
        assertThrows(IllegalArgumentException::class.java) {
            ProxyChainPolicy.validate(listOf("a", "b", "c", "d"), setOf("a", "b", "c", "d"))
        }
    }

    @Test fun rejectsEmptyOrBlankTags() {
        assertThrows(IllegalArgumentException::class.java) { ProxyChainPolicy.validate(emptyList(), available) }
        assertThrows(IllegalArgumentException::class.java) { ProxyChainPolicy.validate(listOf("entry", " "), available) }
    }
}
