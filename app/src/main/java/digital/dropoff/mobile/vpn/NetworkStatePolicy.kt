package digital.dropoff.mobile.vpn

/** A privacy-minimal snapshot of the Android default network. No addresses or SSIDs are retained. */
data class NetworkSnapshot(
    val transport: Transport,
    val hasInternet: Boolean,
    val validated: Boolean,
) {
    enum class Transport { WIFI, CELLULAR, ETHERNET, OTHER, NONE }

    fun summary(): String {
        if (transport == Transport.NONE) return "underlay unavailable"
        val medium = when (transport) {
            Transport.WIFI -> "Wi-Fi"
            Transport.CELLULAR -> "mobile data"
            Transport.ETHERNET -> "Ethernet"
            Transport.OTHER -> "other network"
            Transport.NONE -> "underlay unavailable"
        }
        return when {
            !hasInternet -> "$medium · no Internet capability"
            !validated -> "$medium · Internet not validated"
            else -> "$medium · Internet validated"
        }
    }

    /** Keep a present network as the VPN underlay even before validation; never invent a fallback. */
    val canBeUnderlying: Boolean get() = transport != Transport.NONE

    companion object {
        val LOST = NetworkSnapshot(Transport.NONE, hasInternet = false, validated = false)
    }
}
