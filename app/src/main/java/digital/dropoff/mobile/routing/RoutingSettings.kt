package digital.dropoff.mobile.routing

/** Android's VpnService package allow/deny policy. */
enum class AppRoutingMode {
    ALL,
    ONLY_SELECTED,
    EXCLUDE_SELECTED;

    companion object {
        fun fromStored(value: String?): AppRoutingMode =
            entries.firstOrNull { it.name == value } ?: ALL
    }
}

data class InstalledApp(
    val packageName: String,
    val label: String,
    val isSystem: Boolean,
)

/** A pure policy layer so package routing can be validated before VpnService.Builder is touched. */
object AppRoutingPolicy {
    fun validate(mode: AppRoutingMode, packages: Collection<String>) {
        val clean = packages.map(String::trim).filter(String::isNotEmpty).distinct()
        require(clean.size <= MAX_PACKAGES) { "Слишком много приложений в правиле маршрутизации" }
        clean.forEach { packageName ->
            require(PACKAGE_PATTERN.matches(packageName)) { "Некорректное имя Android package" }
        }
        if (mode == AppRoutingMode.ONLY_SELECTED) {
            require(clean.isNotEmpty()) { "Для режима «Только выбранные» выбери хотя бы одно приложение" }
        }
    }

    fun normalize(packages: Collection<String>): List<String> =
        packages.map(String::trim).filter(String::isNotEmpty).distinct().sorted()

    private val PACKAGE_PATTERN = Regex("^[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+$")
    const val MAX_PACKAGES = 250
}


/**
 * Resolves the mutually-exclusive Android allow/deny lists.
 * The VPN owner UID must bypass its own TUN so its protected Xray sockets and
 * optional Arti child process can reach the underlay without a tunnel loop.
 */
data class VpnPackagePolicy(
    val allowed: Set<String> = emptySet(),
    val disallowed: Set<String> = emptySet(),
) {
    init {
        require(allowed.isEmpty() || disallowed.isEmpty()) {
            "Android VpnService.Builder cannot combine allowlist and denylist"
        }
    }
}

object VpnPackagePolicyFactory {
    fun create(mode: AppRoutingMode, selected: Collection<String>, ownerPackage: String): VpnPackagePolicy {
        require(ownerPackage.isNotBlank()) { "VPN owner package must not be blank" }
        val clean = selected.map(String::trim).filter(String::isNotEmpty).distinct()
            .filterNot { it == ownerPackage }
        AppRoutingPolicy.validate(mode, clean)
        return when (mode) {
            AppRoutingMode.ALL -> VpnPackagePolicy(disallowed = setOf(ownerPackage))
            // Owner is absent from the allowlist by definition; do not call
            // addDisallowedApplication afterwards (Android forbids mixed lists).
            AppRoutingMode.ONLY_SELECTED -> VpnPackagePolicy(allowed = clean.toSet())
            AppRoutingMode.EXCLUDE_SELECTED -> VpnPackagePolicy(disallowed = (clean + ownerPackage).toSet())
        }
    }
}
