package com.must.orbit.orbit

import android.app.NotificationManager
import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/** The native process owns absolute deadlines and validates answers. */
object OrbitStrongSession {
    private val terminal = setOf("completed", "unconfirmed", "emergency", "cancelled")

    fun isActive(s: JSONObject?): Boolean = s != null && s.optString("phase") !in terminal &&
        System.currentTimeMillis() < s.optLong("expiresAt")

    fun start(context: Context, record: OrbitReminderRecord): JSONObject? = OrbitReminderStore.mutateStrong(context) { old ->
        val now = System.currentTimeMillis()
        val key = "${record.alarmId}:${record.fireAtMillis}"
        if (old != null) {
            advance(old, now)
            val records = old.optJSONArray("records") ?: JSONArray()
            for (i in 0 until records.length()) {
                val r = records.optJSONObject(i) ?: continue
                if (r.optInt("alarmId") == record.alarmId && r.optLong("fireAtMillis") == record.fireAtMillis)
                    return@mutateStrong old
            }
            if (old.optString("phase") !in terminal) {
                return@mutateStrong old.put("records", records.put(record.toJson()))
            }
            if (old.optString("id") == key) return@mutateStrong old
        }
        val settings = JSONObject(record.metadata).optJSONObject("strong") ?: JSONObject()
        val length = settings.optInt("durationSeconds", 30).coerceIn(5, 300) * 1000L
        JSONObject().apply {
            put("id", key); put("startedAt", now); put("expiresAt", now + length * 3 + 30000)
            put("duration", length); put("round", 1); put("roundEnd", now + length); put("nextRoundAt", 0)
            put("settings", settings); put("records", JSONArray().put(record.toJson()))
            put("phase", "ringing"); put("opened", false); put("progress", 0)
            OrbitStrongTasks.initialize(this, OrbitStrongTasks.create(settings))
        }
    }

    private fun advance(s: JSONObject, now: Long, leaving: Boolean = false) {
        val phase = s.optString("phase")
        if (phase in terminal) return
        val expiry = s.optLong("expiresAt")
        if (now >= expiry) {
            s.put("phase", "unconfirmed")
            return
        }

        // Preparing and answering suspend sound rounds, never the absolute expiry.
        // A timeout or explicit leave consumes a pending gap immediately.
        val deadline = when (phase) {
            "ready" -> s.optLong("prepareDeadline")
            "task" -> s.optLong("answerDeadline")
            else -> null
        }
        if (deadline != null) {
            if (!leaving && now < deadline) return
            s.put("phase", "timeout")
        }
        val roundEnd = s.getLong("roundEnd")
        if (now < roundEnd && s.optLong("nextRoundAt") == 0L) return
        val round = s.getInt("round")
        if (round >= 3) {
            s.put("phase", "unconfirmed")
            return
        }
        val next = s.optLong("nextRoundAt").takeIf { it > 0 } ?: (roundEnd + 15000)
        if (deadline == null && now < next) {
            s.put("nextRoundAt", next)
            return
        }
        s.put("round", round + 1)
        s.put("roundEnd", minOf(now + s.getLong("duration"), expiry))
        s.put("nextRoundAt", 0)
    }

    // Read the clock and check identity inside the same transaction as the
    // action. A delayed answer or hold must not complete a newer challenge.
    private fun mutate(
        context: Context,
        sessionId: String? = null,
        leaving: Boolean = false,
        change: (JSONObject, Long) -> Unit = { _, _ -> },
    ): JSONObject? {
        var finished = false
        val result = OrbitReminderStore.mutateStrong(context) { s ->
            if (s == null) return@mutateStrong null
            val now = System.currentTimeMillis()
            advance(s, now, leaving)
            if (s.optString("phase") !in terminal && (sessionId == null || sessionId == s.optString("id"))) {
                change(s, now)
                finished = s.optString("phase") == "completed" || s.optString("phase") == "emergency"
            }
            s
        }
        if (finished && result != null) finish(context, result)
        return result
    }

    fun state(context: Context) = mutate(context)

    internal fun playbackState(context: Context, guard: OrbitExamQuietGuard,
        notices: MutableList<OrbitReminderRecord>) = mutate(context) { state, _ ->
        guard.quietActive(state, notices)
    }

    fun open(context: Context) = mutate(context) { s, now ->
        if (s.optString("phase") == "ringing" && !s.optBoolean("opened")) {
            val seconds = (s.optJSONObject("settings")?.optInt("prepareSeconds", 15) ?: 15).coerceIn(5, 60)
            s.put("opened", true).put("phase", "ready")
            s.put("prepareDeadline", minOf(now + seconds * 1000L, s.getLong("expiresAt")))
        }
    }

    fun leave(context: Context) = mutate(context, leaving = true)

    fun stopTests(context: Context) {
        mutate(context) { s, _ ->
            val records = s.optJSONArray("records") ?: return@mutate
            val retained = JSONArray()
            for (i in 0 until records.length()) {
                val record = records.optJSONObject(i) ?: continue
                if (record.optString("payload") != "test_strong_reminder") retained.put(record)
            }
            s.put("records", retained)
            if (retained.length() == 0 && records.length() > 0) s.put("phase", "emergency")
        }
    }

    fun begin(context: Context, sessionId: String? = null) = mutate(context, sessionId) { s, now ->
        if (s.optString("phase") != "task") {
            val seconds = (s.optJSONObject("settings")?.optInt("answerSeconds", 30) ?: 30).coerceIn(10, 120)
            s.put("opened", true).put("phase", "task").put("wrong", false)
            s.put("answerDeadline", minOf(now + seconds * 1000L, s.getLong("expiresAt")))
        }
    }

    fun answer(context: Context, input: Int, sessionId: String? = null) = mutate(context, sessionId) { s, _ ->
        if (s.optString("phase") == "task") OrbitStrongTasks.answer(s, input)
    }

    fun emergency(context: Context, sessionId: String? = null) = mutate(context, sessionId) { s, _ ->
        s.put("phase", "emergency")
    }

    private fun finish(context: Context, s: JSONObject) {
        val records = s.optJSONArray("records") ?: JSONArray()
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val acknowledged = mutableSetOf<Pair<String, String>>()
        for (i in 0 until records.length()) {
            val record = records.optJSONObject(i) ?: continue
            try {
                (record.opt("notificationId") as? Int)?.let { manager.cancel(it) }
                val meta = record.optJSONObject("metadata") ?: JSONObject(record.optString("metadata", "{}"))
                val rule = meta.opt("ruleId") as? String ?: continue
                val session = meta.opt("sessionId") as? String ?: continue
                if (rule.isNotBlank() && session.isNotBlank() && acknowledged.add(rule to session)) {
                    OrbitReminderLedger.acknowledge(context, rule, session)
                }
            } catch (error: Exception) {
                // A corrupt legacy entry must not suppress the remaining occurrences.
                OrbitReminderDiagnostics.failure(context, "strong_finish", error = error)
            }
        }
        if (!OrbitDeadlineStrongSession.anyActive(context)) OrbitStrongReminderService.stop(context)
    }

    fun shouldPlay(s: JSONObject): Boolean = isActive(s) && s.optString("phase") !in setOf("ready", "task") &&
        System.currentTimeMillis() < s.getLong("roundEnd")
}
