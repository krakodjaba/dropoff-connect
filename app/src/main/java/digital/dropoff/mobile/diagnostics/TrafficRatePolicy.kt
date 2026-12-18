package digital.dropoff.mobile.diagnostics

/** Computes non-negative byte/s deltas from monotonic counter samples. */
object TrafficRatePolicy {
    data class Rate(val uploadBytesPerSecond: Long, val downloadBytesPerSecond: Long)

    fun calculate(
        previousUpload: Long?, previousDownload: Long?,
        currentUpload: Long, currentDownload: Long,
        elapsedMs: Long,
    ): Rate {
        if (previousUpload == null || previousDownload == null || elapsedMs <= 0L) return Rate(0L, 0L)
        fun rate(previous: Long, current: Long): Long {
            if (current < previous) return 0L // Xray restarted or counters were reset.
            val delta = current - previous
            return ((delta.toDouble() * 1000.0) / elapsedMs.toDouble()).toLong().coerceAtLeast(0L)
        }
        return Rate(rate(previousUpload, currentUpload), rate(previousDownload, currentDownload))
    }
}
