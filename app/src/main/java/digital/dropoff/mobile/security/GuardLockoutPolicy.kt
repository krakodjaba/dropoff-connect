package digital.dropoff.mobile.security

/** Persistable Guard throttling policy. Timestamps use wall-clock epoch milliseconds. */
object GuardLockoutPolicy {
    const val FAILURE_THRESHOLD = 5
    const val BASE_DELAY_MS = 30_000L
    const val MAX_DELAY_MS = 480_000L
    private const val MAX_FAILURES = 9

    data class State(
        val failedAttempts: Int = 0,
        val blockedUntilEpochMs: Long = 0L,
    ) {
        init {
            require(failedAttempts in 0..MAX_FAILURES)
            require(blockedUntilEpochMs >= 0L)
        }
    }

    fun isBlocked(state: State, nowEpochMs: Long): Boolean = nowEpochMs < state.blockedUntilEpochMs

    fun recordFailure(state: State, nowEpochMs: Long): State {
        require(nowEpochMs >= 0L)
        val failures = (state.failedAttempts + 1).coerceAtMost(MAX_FAILURES)
        if (failures < FAILURE_THRESHOLD) return State(failures, state.blockedUntilEpochMs)
        val exponent = (failures - FAILURE_THRESHOLD).coerceAtMost(4)
        val delay = (BASE_DELAY_MS shl exponent).coerceAtMost(MAX_DELAY_MS)
        return State(failures, maxOf(state.blockedUntilEpochMs, nowEpochMs + delay))
    }

    fun reset(): State = State()
}
