package digital.dropoff.mobile.diagnostics

import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

data class DiagnosticEvent(
    val timestamp: Long,
    val level: String,
    val title: String,
    val detail: String,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("timestamp", timestamp)
        .put("level", level)
        .put("title", title)
        .put("detail", detail)

    fun timeLabel(): String = SimpleDateFormat("dd.MM HH:mm:ss", Locale.getDefault()).format(Date(timestamp))

    /** Export only fixed event metadata. Detail may contain node tags or endpoint data. */
    fun toReportLine(): String = "${timeLabel()} [$level] ${title.take(80)}"

    companion object {
        fun fromJson(json: JSONObject): DiagnosticEvent = DiagnosticEvent(
            timestamp = json.optLong("timestamp"),
            level = json.optString("level", "INFO"),
            title = json.optString("title", "Event"),
            detail = json.optString("detail"),
        )
    }
}
