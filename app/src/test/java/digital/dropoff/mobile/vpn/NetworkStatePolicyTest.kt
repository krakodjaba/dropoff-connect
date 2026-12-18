package digital.dropoff.mobile.vpn

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NetworkStatePolicyTest {
    @Test fun validatedWifiIsReportedWithoutExposingIdentifiers() {
        val snapshot = NetworkSnapshot(NetworkSnapshot.Transport.WIFI, true, true)
        assertEquals("Wi-Fi · Internet validated", snapshot.summary())
        assertTrue(snapshot.canBeUnderlying)
    }

    @Test fun unvalidatedCellularNetworkIsNotReportedAsInternetReady() {
        val snapshot = NetworkSnapshot(NetworkSnapshot.Transport.CELLULAR, true, false)
        assertEquals("mobile data · Internet not validated", snapshot.summary())
        assertTrue(snapshot.canBeUnderlying)
    }

    @Test fun captiveOrLocalOnlyNetworkIsDistinguished() {
        val snapshot = NetworkSnapshot(NetworkSnapshot.Transport.WIFI, false, false)
        assertEquals("Wi-Fi · no Internet capability", snapshot.summary())
    }

    @Test fun lostUnderlayHasNoUnderlyingNetworkCandidate() {
        assertEquals("underlay unavailable", NetworkSnapshot.LOST.summary())
        assertFalse(NetworkSnapshot.LOST.canBeUnderlying)
    }
}
