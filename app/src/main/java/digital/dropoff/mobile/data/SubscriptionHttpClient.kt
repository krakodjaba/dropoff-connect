package digital.dropoff.mobile.data

import android.content.Context
import android.os.Build
import android.provider.Settings
import java.io.ByteArrayOutputStream
import java.net.URI
import java.security.MessageDigest
import java.util.UUID
import javax.net.ssl.HttpsURLConnection

class SubscriptionException(
    val category: Category,
    message: String,
    val supportUrl: String? = null,
) : Exception(message) {
    enum class Category {
        INVALID_URL, NETWORK, TLS, BLOCKED, NOT_FOUND, REGION_BLOCKED,
        DEVICE_LIMIT, HWID_CLIENT_ERROR, SERVER, EMPTY, TOO_LARGE, REDIRECT,
    }
}

class SubscriptionHttpClient(context: Context) {
    private val app = context.applicationContext
    private val userAgent = "DROP-OFF-Mobile/${appVersion()}"
    private val hwid by lazy { createHwid() }

    fun fetch(rawUrl: String, provider: SubscriptionProvider = SubscriptionProvider.AUTO): SubscriptionResponse {
        val initial = parseHttpsUrl(rawUrl)
        var current = initial
        var redirects = 0
        while (true) {
            val connection = try {
                (current.toURL().openConnection() as HttpsURLConnection).apply {
                    requestMethod = "GET"
                    connectTimeout = 12_000
                    readTimeout = 25_000
                    useCaches = false
                    instanceFollowRedirects = false
                    setRequestProperty("User-Agent", userAgent)
                    setRequestProperty("Accept", "text/plain, application/json;q=0.9, */*;q=0.8")
                    setRequestProperty("Cache-Control", "no-cache")
                    setRequestProperty("x-hwid", hwid)
                    setRequestProperty("x-device-os", "Android")
                    setRequestProperty("x-ver-os", Build.VERSION.RELEASE.orEmpty().take(64))
                    setRequestProperty("x-device-model", "${Build.MANUFACTURER} ${Build.MODEL}".replace("\r", "").replace("\n", " ").take(96))
                    // Public subscription links are provider-facing bearer credentials; no panel admin API is used.
                }
            } catch (e: Exception) {
                throw SubscriptionException(SubscriptionException.Category.INVALID_URL, "Некорректный HTTPS URL подписки")
            }

            try {
                val status = connection.responseCode
                if (status in REDIRECT_CODES) {
                    val location = connection.getHeaderField("Location")
                        ?: throw SubscriptionException(SubscriptionException.Category.REDIRECT, "Сервер вернул redirect без Location")
                    if (++redirects > MAX_REDIRECTS) {
                        throw SubscriptionException(SubscriptionException.Category.REDIRECT, "Слишком много перенаправлений")
                    }
                    val next = current.resolve(location)
                    if (!next.scheme.equals("https", true) || next.userInfo != null ||
                        !next.host.equals(initial.host, ignoreCase = true) || effectivePort(next) != effectivePort(initial)
                    ) {
                        throw SubscriptionException(SubscriptionException.Category.REDIRECT, "Отклонено небезопасное или междоменное перенаправление подписки")
                    }
                    current = next
                    continue
                }

                val metadata = parseMetadata(connection)
                when (status) {
                    200 -> {
                        if (metadata.hwidNotSupported) {
                            throw SubscriptionException(SubscriptionException.Category.HWID_CLIENT_ERROR, "Панель требует HWID, но не приняла идентификатор устройства")
                        }
                        if (metadata.hwidLimitReached) {
                            throw SubscriptionException(
                                SubscriptionException.Category.DEVICE_LIMIT,
                                metadata.announce ?: "Достигнут лимит устройств для этой подписки",
                                metadata.supportUrl,
                            )
                        }
                    }
                    403 -> throw SubscriptionException(SubscriptionException.Category.BLOCKED, "Доступ к подписке заблокирован провайдером", metadata.supportUrl)
                    404 -> throw SubscriptionException(SubscriptionException.Category.NOT_FOUND, "Подписка не найдена или срок её действия истёк", metadata.supportUrl)
                    451 -> throw SubscriptionException(SubscriptionException.Category.REGION_BLOCKED, "Подписка недоступна в этом регионе", metadata.supportUrl)
                    in 500..599 -> throw SubscriptionException(SubscriptionException.Category.SERVER, "Сервер подписок временно недоступен: HTTP $status", metadata.supportUrl)
                    else -> throw SubscriptionException(SubscriptionException.Category.SERVER, "Сервер подписок вернул HTTP $status", metadata.supportUrl)
                }

                val bodyBytes = connection.inputStream.use { readLimited(it, MAX_BODY_BYTES) }
                if (bodyBytes.isEmpty()) {
                    throw SubscriptionException(SubscriptionException.Category.EMPTY, "Сервер вернул пустую подписку", metadata.supportUrl)
                }
                val body = bodyBytes.toString(Charsets.UTF_8).removePrefix("\uFEFF").trim()
                if (body.isBlank()) throw SubscriptionException(SubscriptionException.Category.EMPTY, "Сервер вернул пустую подписку", metadata.supportUrl)
                return SubscriptionResponse(
                    body = body,
                    contentType = connection.contentType,
                    metadata = metadata,
                    finalUrlHost = current.host,
                )
            } catch (e: SubscriptionException) {
                throw e
            } catch (e: javax.net.ssl.SSLException) {
                throw SubscriptionException(SubscriptionException.Category.TLS, "TLS-проверка сервера подписки не пройдена")
            } catch (e: java.net.SocketTimeoutException) {
                throw SubscriptionException(SubscriptionException.Category.NETWORK, "Истекло время ожидания ответа от сервера подписок")
            } catch (e: Exception) {
                throw SubscriptionException(SubscriptionException.Category.NETWORK, "Не удалось получить подписку: ${e.javaClass.simpleName}")
            } finally {
                connection.disconnect()
            }
        }
    }

    private fun effectivePort(uri: URI): Int = if (uri.port >= 0) uri.port else 443

    private fun parseHttpsUrl(raw: String): URI {
        val value = raw.trim()
        if (value.length > 4096) throw SubscriptionException(SubscriptionException.Category.INVALID_URL, "URL подписки слишком длинный")
        val uri = try { URI(value) } catch (_: Exception) {
            throw SubscriptionException(SubscriptionException.Category.INVALID_URL, "Некорректный URL подписки")
        }
        if (!uri.scheme.equals("https", true) || uri.host.isNullOrBlank() || uri.userInfo != null) {
            throw SubscriptionException(SubscriptionException.Category.INVALID_URL, "Для подписки требуется HTTPS URL без встроенных логина и пароля")
        }
        return uri
    }

    private fun parseMetadata(connection: HttpsURLConnection): SubscriptionMetadata {
        val names = listOf(
            "Subscription-Userinfo", "Profile-Title", "Profile-Update-Interval", "Support-Url",
            "Profile-Web-Page-Url", "Subscription-Refill-Date", "announce", "x-hwid-active", "x-hwid-limit", "x-hwid-not-supported",
            "x-hwid-max-devices-reached",
        )
        return SubscriptionHeaders.parse(names.associateWith { name -> connection.getHeaderField(name) })
    }

    private fun createHwid(): String {
        val androidId = Settings.Secure.getString(app.contentResolver, Settings.Secure.ANDROID_ID)
            ?.takeIf { it.isNotBlank() }
            ?: app.getSharedPreferences("dropoff_device_identity", Context.MODE_PRIVATE).let { prefs ->
                prefs.getString("fallback_seed", null) ?: UUID.randomUUID().toString().also { seed ->
                    check(prefs.edit().putString("fallback_seed", seed).commit()) { "Unable to persist fallback device seed" }
                }
            }
        val signingDigest = try {
            val info = if (Build.VERSION.SDK_INT >= 28) {
                app.packageManager.getPackageInfo(app.packageName, android.content.pm.PackageManager.GET_SIGNING_CERTIFICATES)
                    .signingInfo?.apkContentsSigners?.firstOrNull()?.toByteArray()
            } else {
                @Suppress("DEPRECATION")
                app.packageManager.getPackageInfo(app.packageName, android.content.pm.PackageManager.GET_SIGNATURES)
                    .signatures?.firstOrNull()?.toByteArray()
            }
            info?.let(::sha256) ?: app.packageName
        } catch (_: Exception) { app.packageName }
        val stableMaterial = "dropoff-hwid-v1|${app.packageName}|$signingDigest|$androidId"
        return "and-${sha256(stableMaterial.toByteArray(Charsets.UTF_8)).take(48)}"
    }

    private fun appVersion(): String = try {
        if (Build.VERSION.SDK_INT >= 33) {
            app.packageManager.getPackageInfo(app.packageName, android.content.pm.PackageManager.PackageInfoFlags.of(0)).versionName
        } else {
            @Suppress("DEPRECATION")
            app.packageManager.getPackageInfo(app.packageName, 0).versionName
        } ?: "0.1.0"
    } catch (_: Exception) { "0.1.0" }

    private fun readLimited(input: java.io.InputStream, maxBytes: Int): ByteArray {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
        var total = 0
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            total += count
            if (total > maxBytes) throw SubscriptionException(SubscriptionException.Category.TOO_LARGE, "Размер подписки превышает допустимый лимит")
            output.write(buffer, 0, count)
        }
        return output.toByteArray()
    }

    private fun sha256(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes)
        .joinToString("") { "%02x".format(it) }

    private companion object {
        const val MAX_REDIRECTS = 5
        const val MAX_BODY_BYTES = 16 * 1024 * 1024
        val REDIRECT_CODES = setOf(301, 302, 303, 307, 308)
    }
}
