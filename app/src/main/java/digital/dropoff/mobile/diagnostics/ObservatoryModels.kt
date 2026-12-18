package digital.dropoff.mobile.diagnostics

import digital.dropoff.mobile.connection.ConnectionProfile

/** Network probe methods exposed in Observatory settings. */
enum class PingMethod(
    val title: String,
    val subtitle: String,
    val scope: String,
) {
    HTTP_GET("HTTP GET", "HTTPS GET через проверяемый proxy outbound", "PROXY PATH"),
    HTTP_HEAD("HTTP HEAD", "HTTPS HEAD через проверяемый proxy outbound", "PROXY PATH"),
    TCP_CONNECT("TCP CONNECT", "TCP CONNECT к контрольному endpoint через proxy outbound", "PROXY PATH"),
    ICMP_ECHO("ICMP / Reachability", "Android InetAddress.isReachable к адресу сервера напрямую; не проходит через proxy", "DIRECT HOST"),

    ;

    companion object {
        fun fromStored(value: String?): PingMethod =
            entries.firstOrNull { it.name == value } ?: HTTP_HEAD
    }
}

/** Connection selection policy shown below the main Connect button. */
enum class ObservatoryMode(
    val title: String,
    val description: String,
    val rounds: Int,
) {
    MANUAL("Вручную", "Использовать выбранный сервер. Проверки запускаются только по запросу.", 0),
    AUTO("Авто", "Перед подключением проверить серверы и выбрать доступный с хорошей задержкой.", 1),
    LESS_PING("Быстрее", "Три измерения; выбрать сервер с лучшей медианной задержкой.", 3),
    STABILITY("Стабильнее", "Пять измерений; сначала учитывать потери и стабильность, затем задержку.", 5),

    ;

    companion object {
        fun fromStored(value: String?): ObservatoryMode =
            entries.firstOrNull { it.name == value } ?: AUTO
    }
}

data class NodeProbeResult(
    val groupId: String,
    val nodeTag: String,
    val method: PingMethod,
    val successSamples: Int,
    val totalSamples: Int,
    val minLatencyMs: Long?,
    val medianLatencyMs: Long?,
    val averageLatencyMs: Long?,
    val jitterMs: Long?,
    val packetLossPercent: Int,
    val checkedAtEpochMs: Long,
    val error: String? = null,
    val connectionProfile: ConnectionProfile? = null,
    val recoveryAttempted: Boolean = false,
    val recoveryCandidatesTried: Int = 0,
) {
    val isReachable: Boolean get() = successSamples > 0
    val successRatePercent: Int get() = if (totalSamples <= 0) 0 else successSamples * 100 / totalSamples

    fun compactLabel(): String = medianLatencyMs?.let { "$it ms" } ?: "timeout"
}

fun nodeProbeKey(groupId: String, nodeTag: String): String = "$groupId::$nodeTag"

object ObservatorySelectionPolicy {
    /**
     * Selects only nodes with at least one successful sample. Stability mode additionally
     * requires a 60% success rate so one lucky response cannot hide a mostly dead route.
     */
    fun choose(results: List<NodeProbeResult>, mode: ObservatoryMode): NodeProbeResult? {
        val reachable = results.filter { it.isReachable }
        if (reachable.isEmpty() || mode == ObservatoryMode.MANUAL) return null

        return when (mode) {
            ObservatoryMode.MANUAL -> null
            ObservatoryMode.AUTO -> reachable.minWithOrNull(
                compareBy<NodeProbeResult> { it.medianLatencyMs ?: Long.MAX_VALUE }
                    .thenBy { it.packetLossPercent },
            )
            ObservatoryMode.LESS_PING -> reachable.minWithOrNull(
                compareBy<NodeProbeResult> { it.medianLatencyMs ?: Long.MAX_VALUE }
                    .thenBy { it.packetLossPercent }
                    .thenBy { it.jitterMs ?: Long.MAX_VALUE },
            )
            ObservatoryMode.STABILITY -> reachable
                .filter { it.successRatePercent >= 60 }
                .minWithOrNull(
                    compareBy<NodeProbeResult> { it.packetLossPercent }
                        .thenBy { it.jitterMs ?: Long.MAX_VALUE }
                        .thenBy { it.medianLatencyMs ?: Long.MAX_VALUE },
                )
        }
    }
}
