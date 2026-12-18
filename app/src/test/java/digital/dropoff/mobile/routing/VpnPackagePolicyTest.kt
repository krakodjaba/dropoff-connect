package digital.dropoff.mobile.routing

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class VpnPackagePolicyTest {
    private val owner = "digital.dropoff.mobile"

    @Test fun allModeDeniesOnlyTheVpnOwner() {
        val policy = VpnPackagePolicyFactory.create(AppRoutingMode.ALL, emptySet(), owner)
        assertTrue(policy.allowed.isEmpty())
        assertEquals(setOf(owner), policy.disallowed)
    }

    @Test fun allowlistModeNeverCombinesAndroidAllowAndDenyLists() {
        val selected = setOf("com.example.browser", "com.example.mail", owner)
        val policy = VpnPackagePolicyFactory.create(AppRoutingMode.ONLY_SELECTED, selected, owner)
        assertEquals(setOf("com.example.browser", "com.example.mail"), policy.allowed)
        assertTrue(policy.disallowed.isEmpty())
    }

    @Test fun excludeModeDeniesSelectedPackagesAndVpnOwner() {
        val policy = VpnPackagePolicyFactory.create(
            AppRoutingMode.EXCLUDE_SELECTED,
            setOf("com.example.browser"),
            owner,
        )
        assertTrue(policy.allowed.isEmpty())
        assertEquals(setOf("com.example.browser", owner), policy.disallowed)
    }
}
