package digital.dropoff.mobile.vpn

import digital.dropoff.mobile.data.VpnState
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

object VpnStateBus {
    private val mutable = MutableStateFlow(VpnState())
    val state = mutable.asStateFlow()
    fun publish(value: VpnState) { mutable.value = value }
}
