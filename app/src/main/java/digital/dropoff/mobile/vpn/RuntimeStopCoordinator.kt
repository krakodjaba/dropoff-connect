package digital.dropoff.mobile.vpn

/**
 * Stops runtime components without releasing Android's TUN route after an earlier
 * component refused to stop. Keeping TUN established is the fail-closed fallback.
 */
data class RuntimeStopFailure(
    val component: String,
    val cause: Throwable,
) {
    fun summary(): String = "$component: ${cause.message ?: cause.javaClass.simpleName}"
}

object RuntimeStopCoordinator {
    fun stop(
        stopXray: () -> Unit,
        stopArti: () -> Unit,
        closeTun: () -> Unit,
    ): List<RuntimeStopFailure> {
        val failures = mutableListOf<RuntimeStopFailure>()

        fun attempt(component: String, action: () -> Unit) {
            try {
                action()
            } catch (error: Exception) {
                failures += RuntimeStopFailure(component, error)
            }
        }

        // Try to stop both engines even when one fails. Do not release TUN unless
        // both engine stop operations completed successfully.
        attempt("Xray", stopXray)
        attempt("Arti", stopArti)
        if (failures.isEmpty()) {
            attempt("TUN", closeTun)
        }
        return failures
    }
}
