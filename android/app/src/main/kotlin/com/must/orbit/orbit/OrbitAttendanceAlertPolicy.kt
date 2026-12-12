package com.must.orbit.orbit

import java.io.IOException
import java.security.MessageDigest
import java.time.LocalDate
import org.json.JSONArray
import org.json.JSONObject

/** JVM-only counterpart of evaluateCheckInAlert. All instants are epoch milliseconds. */
internal object OrbitAttendanceAlertPolicy {
    data class Record(
        val id: String = "",
        val lessonId: Long = 0,
        val status: String = "",
        val open: Boolean = true,
        val serverTime: Long = 0,
        val end: Long = 0,
    ) {
        private val validId get() = id.lowercase() !in setOf("", "-1", "0", "null", "none")
        fun completed(now: Long) = validId && (status in setOf("SIGNED", "RESIGN") ||
            (status == "NOT" && end > 0 && end <= now))
        fun pending(now: Long) = open && validId &&
            status.trim().uppercase() == "NOT" && (end <= 0 || now < end)
        val key get() = "$lessonId:$id"
    }

    data class History(val count: Int = 0, val completed: Int = 0,
                       val teacher: Boolean = false, val zoom: Boolean = false)
    data class Options(val firstStrong: Boolean = false, val laterStrong: Boolean = false)
    enum class Level { NONE, NOTIFICATION, STRONG }
    data class Decision(val level: Level, val number: Int, val remaining: Long?) {
        val isSubsequentRollCall get() = number >= 2
    }

    /** The same mutable JSON value is committed under the cross-process plan lock. */
    class Ledger(private val data: JSONObject) {
        fun evaluate(record: Record, history: History, options: Options, serverNow: Long): Decision {
            val inactive = Decision(Level.NONE, 0, null)
            if (!record.pending(serverNow) && !record.completed(serverNow)) return inactive
            val lesson = if (record.lessonId > 0) record.lessonId.toString() else record.key
            val rows = data.optJSONArray(lesson) ?: JSONArray().also { data.put(lesson, it) }
            val index = (0 until rows.length()).firstOrNull { rows.getJSONObject(it).optString("id") == record.id }
                ?: rows.length().also { rows.put(JSONObject().put("id", record.id)) }
            val entry = rows.getJSONObject(index)
            if (record.completed(serverNow)) entry.put("closed", true)
            if (entry.optBoolean("closed")) return inactive
            val number = maxOf(index + 1, history.completed + 1, history.count,
                if (history.teacher || history.zoom) 2 else 1)
            val remaining = if (record.end > 0) record.end - serverNow else null
            val due = !entry.optBoolean("alerted") && (number >= 2 || remaining == null || remaining <= 300_000)
            val strong = if (number >= 2) options.laterStrong else options.firstStrong
            if (due) entry.put("alerted", true)
            return Decision(if (!due) Level.NONE else if (strong) Level.STRONG else Level.NOTIFICATION, number, remaining)
        }
    }

    fun signature(fields: Map<String, String>): String {
        val input = fields.toSortedMap().entries.joinToString("") { it.key + "=" + it.value } + "teaching-evaluation"
        return MessageDigest.getInstance("MD5").digest(input.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
    }

    class TokenExpired : IOException()
    private val expired = setOf("ACCESS_CHECK", "AUTHORIZATION_NULL_AND_VOID", "F_GET_TOKEN_FAILED",
        "ERRCODE_AUTHORIZATION_NULL_AND_VOID", "ERRCODE_ACCESS_CARD_IS_INVALID_OR_EXPIRED",
        "ACCOUNT_DISABLE", "ACCOUNT_FREEZE_OR_DEACTIVATE", "ACCOUNT_EXCEPTION", "ERRCODE_ERROR_OF_UPDATING_SCEPTER")

    fun model(code: Int, body: String): Any? {
        if (code == 401 || code in setOf(301, 302, 303, 307, 308)) throw TokenExpired()
        val data = JSONObject(body)
        val error = data.optString("errorCode")
        if (error in expired) throw TokenExpired()
        if (error == "NO_EXISTS") return null
        if (code !in 200..299 || !data.optBoolean("success", true)) throw IOException()
        return if (data.has("model")) data.opt("model").takeUnless { it == JSONObject.NULL } else data
    }

    private fun flag(value: Any?) = value.toString().trim().uppercase() in setOf("1", "TRUE", "YES", "Y")

    fun record(value: Any?): Record {
        val row = value as? JSONObject ?: return Record()
        return Record(
            id = row.optString("id").trim(),
            lessonId = row.optLong("lessonId").takeIf { it > 0 } ?: row.optJSONObject("lessonVO")?.optLong("id") ?: 0,
            status = row.optString("status").trim().uppercase(),
            open = row.isNull("open") || flag(row.opt("open")),
            serverTime = row.optLong("currTimestamp"), end = row.optLong("signEndTimestamp"),
        )
    }

    private fun entries(data: Any?): List<String> {
        if (data is JSONObject) {
            for (key in listOf("list", "records")) {
                val rows = entries(data.optJSONArray(key))
                if (rows.isNotEmpty()) return rows
            }
            return listOfNotNull(data.optString("status").trim().uppercase().takeIf { it.isNotEmpty() && it != "NULL" })
        }
        if (data !is JSONArray) return emptyList()
        return (0 until data.length()).flatMap { entries(data.optJSONObject(it)) }
    }

    fun history(primary: Any?, backup: Any? = null, teacher: Any? = null): History {
        val row = primary as? JSONObject
        val statuses = entries(row?.opt("mobileSignRecordVOList"))
            .ifEmpty { entries(row?.opt("mobileSignRecordStatisticsVOList")) }.ifEmpty { entries(backup) }
        val login = row?.optJSONObject("mobileSignRecordZoomVO")?.optString("loginTime").orEmpty().trim()
        val zoom = login.toDoubleOrNull()?.let { it.isFinite() && it > 0 }
            ?: runCatching { LocalDate.parse(login.take(10)) }.isSuccess
        return History(statuses.size, statuses.count { it == "SIGNED" || it == "RESIGN" },
            flag(teacher) || flag(row?.opt("teacherResignInd")), zoom)
    }
}
