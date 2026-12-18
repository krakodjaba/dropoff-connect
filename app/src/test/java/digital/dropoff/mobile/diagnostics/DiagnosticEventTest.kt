package digital.dropoff.mobile.diagnostics

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DiagnosticEventTest {
    @Test fun exportedEventLineOmitsSensitiveDetail() {
        val event = DiagnosticEvent(
            timestamp = 1_800_000_000_000,
            level = "INFO",
            title = "Node selected",
            detail = "private-node-tag.example.net vless://secret@example.net:443",
        )
        val line = event.toReportLine()
        assertTrue(line.contains("Node selected"))
        assertFalse(line.contains("private-node-tag.example.net"))
        assertFalse(line.contains("vless://"))
    }
}
