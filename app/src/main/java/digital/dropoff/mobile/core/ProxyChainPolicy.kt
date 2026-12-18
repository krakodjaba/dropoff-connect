package digital.dropoff.mobile.core

/** Pure validation for client-side proxy chains. Order is ENTRY → RELAY → EXIT. */
object ProxyChainPolicy {
    const val MAX_HOPS = 3

    fun validate(chainTags: List<String>, availableTags: Set<String>) {
        require(chainTags.isNotEmpty()) { "Proxy chain is empty" }
        require(chainTags.size <= MAX_HOPS) { "Цепочка ограничена $MAX_HOPS узлами" }
        require(chainTags.all(String::isNotBlank)) { "Цепочка содержит пустой tag" }
        require(chainTags.distinct().size == chainTags.size) { "В цепочке обнаружен цикл: узел повторяется" }
        chainTags.forEach { tag -> require(tag in availableTags) { "Узел цепочки больше не существует: $tag" } }
    }
}
