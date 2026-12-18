package digital.dropoff.mobile.vpn

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class RuntimeStopCoordinatorTest {
    @Test
    fun closesTunOnlyAfterBothEnginesStop() {
        val calls = mutableListOf<String>()

        val failures = RuntimeStopCoordinator.stop(
            stopXray = { calls += "xray" },
            stopArti = { calls += "arti" },
            closeTun = { calls += "tun" },
        )

        assertTrue(failures.isEmpty())
        assertEquals(listOf("xray", "arti", "tun"), calls)
    }

    @Test
    fun keepsTunWhenXrayStopFailsButStillAttemptsArti() {
        val calls = mutableListOf<String>()

        val failures = RuntimeStopCoordinator.stop(
            stopXray = { calls += "xray"; error("stopXray failed") },
            stopArti = { calls += "arti" },
            closeTun = { calls += "tun" },
        )

        assertEquals(listOf("xray", "arti"), calls)
        assertEquals(1, failures.size)
        assertEquals("Xray", failures.single().component)
    }

    @Test
    fun keepsTunWhenArtiStopFails() {
        val calls = mutableListOf<String>()

        val failures = RuntimeStopCoordinator.stop(
            stopXray = { calls += "xray" },
            stopArti = { calls += "arti"; error("Arti still alive") },
            closeTun = { calls += "tun" },
        )

        assertEquals(listOf("xray", "arti"), calls)
        assertEquals("Arti", failures.single().component)
    }

    @Test
    fun reportsTunCloseFailure() {
        val failures = RuntimeStopCoordinator.stop(
            stopXray = {},
            stopArti = {},
            closeTun = { error("close failed") },
        )

        assertEquals("TUN", failures.single().component)
    }
}
