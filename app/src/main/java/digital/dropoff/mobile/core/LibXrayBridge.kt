package digital.dropoff.mobile.core

import android.net.VpnService
import android.util.Log
import org.json.JSONObject
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Proxy

/** Thin reflection adapter around the official gomobile-generated libXray AAR.
 * Reflection keeps the app source compilable before the pinned AAR is fetched.
 */
class LibXrayBridge {
    @Volatile private var xrayStartAttempted = false
    @Volatile private var dnsResetRequired = false

    private val apiClass: Class<*> by lazy {
        sequenceOf("libXray.LibXray", "libxray.LibXray", "LibXray.LibXray")
            .mapNotNull { name -> runCatching { Class.forName(name) }.getOrNull() }
            .firstOrNull() ?: error("libXray AAR not loaded; run Gradle preBuild to fetch the pinned artifact")
    }

    fun registerSocketProtector(service: VpnService) {
        val register = apiClass.methods.firstOrNull {
            it.name.equals("registerDialerController", ignoreCase = true) && it.parameterCount == 1
        } ?: error("libXray DialerController registration API not found")
        val controllerType = register.parameterTypes[0]
        require(controllerType.isInterface) { "Expected gomobile DialerController interface" }
        val callback = Proxy.newProxyInstance(controllerType.classLoader, arrayOf(controllerType)) { proxy, method, args ->
            when (method.name.lowercase()) {
                "protectfd" -> {
                    val fd = (args?.firstOrNull() as? Number)?.toInt() ?: return@newProxyInstance false
                    service.protect(fd)
                }
                "tostring" -> "DROP//OFF VpnService socket protector"
                "hashcode" -> System.identityHashCode(proxy)
                "equals" -> proxy === args?.firstOrNull()
                else -> null
            }
        }
        invokeStatic(register, callback)
    }

    fun setDns(service: VpnService, endpoint: String) {
        // libXray.SetDNS calls the Android resolver hook and the socket-protection callback.
        val method = apiClass.methods.firstOrNull {
            it.name.equals("setDNS", ignoreCase = true) && it.parameterCount == 2
        } ?: error("libXray Android setDNS API not found")
        val parameterType = method.parameterTypes[0]
        val controller = Proxy.newProxyInstance(parameterType.classLoader, arrayOf(parameterType)) { _, called, args ->
            if (called.name.equals("protectFd", true)) {
                val fd = (args?.firstOrNull() as? Number)?.toInt() ?: return@newProxyInstance false
                service.protect(fd)
            } else null
        }
        val result = invokeStatic(method, controller, endpoint)
        if (result is Throwable) throw IllegalStateException("libXray DNS setup failed", result)
    }

    fun resetDns() {
        val method = apiClass.methods.firstOrNull {
            it.name.equals("resetDNS", true) && it.parameterCount == 0
        } ?: error("libXray Android resetDNS API not found")
        invokeStatic(method)
    }

    fun invoke(method: String, payload: JSONObject = JSONObject()): JSONObject {
        val invoke = apiClass.methods.firstOrNull {
            it.name.equals("invoke", ignoreCase = true) && it.parameterCount == 1 && it.parameterTypes[0] == String::class.java
        } ?: error("libXray Invoke(JSON) entrypoint not found")
        val request = JSONObject()
            .put("apiVersion", 3)
            .put("method", method)
            .put("payload", payload)
        val raw = try {
            invoke.invoke(null, request.toString()) as? String
        } catch (e: InvocationTargetException) {
            throw IllegalStateException("libXray call '$method' failed", e.targetException)
        } ?: error("libXray returned an empty response")
        val response = JSONObject(raw)
        if (!response.optBoolean("success")) {
            val detail = response.optString("error").take(300).ifBlank { "Unknown native error" }
            throw IllegalStateException("$method: $detail")
        }
        return response.optJSONObject("data") ?: JSONObject()
    }

    @Synchronized
    fun start(service: VpnService, tunFd: Int, xrayConfig: JSONObject, dnsBootstrap: String = "1.1.1.1:53") {
        check(!xrayStartAttempted) { "Xray start requested while a previous runtime is not confirmed stopped" }
        registerSocketProtector(service)
        require(dnsBootstrap.matches(Regex("^\\[?[0-9a-fA-F:.]+]?:[0-9]{1,5}$"))) { "DNS bootstrap должен быть IP:port" }
        // DNS setup can partially mutate the global resolver hook before returning an error.
        // Mark it for rollback before making the native call.
        dnsResetRequired = true
        setDns(service, dnsBootstrap)
        val env = xrayConfig.optJSONObject("env") ?: JSONObject().also { xrayConfig.put("env", it) }
        env.put("xray.tun.fd", tunFd.toString())
        // A failed gomobile call may still have started part of the native runtime.
        // Keep this flag set until stopXray explicitly confirms cleanup.
        xrayStartAttempted = true
        invoke("runXray", JSONObject().put("xrayJson", xrayConfig.toString()))
        Log.i(TAG, "Xray start acknowledged by libXray")
    }

    /**
     * Starts the short-lived Xray instance owned by Observatory.
     * Mark the runtime as attempted BEFORE crossing the native boundary:
     * runXray may partially start and still return an error.
     */
    @Synchronized
    fun startProbe(config: JSONObject) {
        check(!xrayStartAttempted) { "Xray probe start requested while a previous runtime is not confirmed stopped" }
        xrayStartAttempted = true
        try {
            invoke("runXray", JSONObject().put("xrayJson", config.toString()))
            Log.i(TAG, "Observatory Xray probe start acknowledged")
        } catch (error: Exception) {
            Log.e(TAG, "Observatory Xray probe start failed; cleanup is still required", error)
            throw error
        }
    }

    /**
     * Best-effort recovery for a temporary Observatory runtime.
     * Retry stop and verify native state; never silently mark a possibly-live
     * native runtime as stopped.
     */
    @Synchronized
    fun stopProbe() {
        val failures = mutableListOf<Throwable>()
        repeat(3) { attempt ->
            try {
                invoke("stopXray")
                Log.i(TAG, "Xray stop requested (attempt ${attempt + 1})")
            } catch (error: Exception) {
                failures += error
                Log.e(TAG, "Xray stop failed (attempt ${attempt + 1})", error)
            }

            val running = runCatching {
                invoke("getXrayState").optBoolean("running", true)
            }.onFailure { failures += it }.getOrDefault(true)

            if (!running) {
                xrayStartAttempted = false
                Log.i(TAG, "Xray runtime confirmed stopped")
                return
            }

            xrayStartAttempted = true
            if (attempt < 2) {
                try {
                    Thread.sleep(250L * (attempt + 1))
                } catch (interrupted: InterruptedException) {
                    Thread.currentThread().interrupt()
                    throw IllegalStateException("Interrupted while recovering Xray runtime", interrupted)
                }
            }
        }

        val result = IllegalStateException("Xray cleanup incomplete: native runtime is still running or state is unavailable")
        failures.forEach(result::addSuppressed)
        throw result
    }

    @Synchronized
    fun stop() {
        val failures = mutableListOf<Throwable>()

        // The Service can be recreated while libXray's native singleton remains in
        // this app process. Inspect native state even when this wrapper instance did
        // not initiate the start; never trust the Kotlin flag as the sole source.
        val runningBefore = runCatching {
            invoke("getXrayState").optBoolean("running", true)
        }.getOrNull()
        val runtimeMayHaveBeenRunning = xrayStartAttempted || runningBefore != false
        if (runtimeMayHaveBeenRunning) dnsResetRequired = true
        if (runtimeMayHaveBeenRunning) {
            try {
                stopProbe()
            } catch (error: Exception) {
                xrayStartAttempted = true
                failures += error
                Log.e(TAG, "libXray stop failed; runtime remains unconfirmed", error)
            }
        }

        // Do not reset the Android DNS hook while Xray may still be alive.
        if (!xrayStartAttempted && dnsResetRequired) {
            try {
                resetDns()
                dnsResetRequired = false
                Log.i(TAG, "libXray DNS hook reset")
            } catch (error: Exception) {
                failures += error
                Log.e(TAG, "libXray DNS reset failed", error)
            }
        }

        if (failures.isNotEmpty()) {
            val result = IllegalStateException(
                "libXray cleanup incomplete: ${failures.size} operation(s) failed; " +
                    "Xray startAttempted=$xrayStartAttempted, DNS reset required=$dnsResetRequired",
            )
            failures.forEach(result::addSuppressed)
            throw result
        }
    }

    fun version(): String = runCatching { invoke("xrayVersion").optString("version") }.getOrDefault("Xray")

    private fun invokeStatic(method: java.lang.reflect.Method, vararg args: Any?): Any? = try {
        method.invoke(null, *args)
    } catch (e: InvocationTargetException) {
        throw IllegalStateException("libXray ${method.name} failed", e.targetException)
    }

    private companion object {
        const val TAG = "DropOffLibXray"
    }
}
