package com.must.orbit.orbit

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/** Inclusive epoch milliseconds, with the hand-in buffer already added by Dart. */
internal class OrbitExamQuietGuard private constructor(private val windows: List<LongRange>) {
    fun overlaps(start: Long, end: Long): Boolean =
        windows.any { start <= it.last && end >= it.first }

    fun conflicts(at: Long, seconds: Int = 30): Boolean =
        overlaps(at, at + seconds.coerceIn(5, 300) * 3000L + 30_000L)

    fun blocks(record: OrbitReminderRecord, now: Long = System.currentTimeMillis()): Boolean {
        if (record.payload == TEST || windows.isEmpty()) return false
        val strong = JSONObject(record.metadata).optJSONObject("strong") ?: return false
        if (!strong.optBoolean("enabled")) return false
        val seconds = strong.optInt("durationSeconds", 30)
        // Check both scheduled and actual delivery (late alarms and retries).
        return conflicts(record.fireAtMillis, seconds) || conflicts(now, seconds)
    }

    fun guard(record: OrbitReminderRecord, now: Long = System.currentTimeMillis()) =
        if (blocks(record, now)) ordinary(record) else record

    /** Cancel in the same transaction that advances playback, so a refresh,
     * process restart or later round cannot revive a silenced occurrence. */
    fun quietActive(state: JSONObject, notices: MutableList<OrbitReminderRecord>) {
        val now = System.currentTimeMillis()
        if (!overlaps(minOf(now, state.optLong("startedAt", now)), state.getLong("expiresAt"))) return
        val records = state.optJSONArray("records")
        if (records == null) {
            val record = OrbitReminderRecord.fromJson(state.getJSONObject("record"))
            if (record.payload == TEST) return
            notices.add(ordinary(record))
        } else {
            val tests = JSONArray()
            for (i in 0 until records.length()) {
                val row = records.getJSONObject(i)
                val record = OrbitReminderRecord.fromJson(row)
                if (record.payload == TEST) tests.put(row) else notices.add(ordinary(record))
            }
            if (tests.length() > 0) {
                state.put("records", tests)
                return
            }
        }
        state.put("phase", "cancelled")
    }

    companion object {
        const val TEST = "test_strong_reminder"

        fun parse(raw: String): OrbitExamQuietGuard {
            val rows = JSONArray(raw)
            return OrbitExamQuietGuard(List(rows.length()) {
                val row = rows.getJSONObject(it)
                val start = row.getLong("startAtMillis")
                val end = row.getLong("endAtMillis")
                require(end >= start)
                start..end
            })
        }

        fun read(context: Context): OrbitExamQuietGuard = try {
            OrbitReminderStore.examQuietGuard(context)
        } catch (_: Exception) {
            // Do not start alarm audio when the shared state is unreadable.
            OrbitExamQuietGuard(listOf(Long.MIN_VALUE..Long.MAX_VALUE))
        }

        fun ordinary(record: OrbitReminderRecord): OrbitReminderRecord {
            val meta = JSONObject(record.metadata)
            meta.optJSONObject("strong")?.put("enabled", false)
            meta.remove("acknowledgementMode")
            return record.copy(metadata = meta.toString())
        }
    }
}
