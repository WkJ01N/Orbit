package com.must.orbit.orbit

import android.app.ActivityManager
import android.app.NotificationManager
import android.content.Context
import android.os.Process
import org.json.JSONArray
import org.json.JSONObject

/** DDL acknowledgement is independent of the course challenge. */
object OrbitDeadlineStrongSession {
    fun isDeadline(record: OrbitReminderRecord) = JSONObject(record.metadata).optString("acknowledgementMode") == "openApp"
    // A retry changes the alarm time, never the occurrence the user confirms.
    private fun key(record: OrbitReminderRecord) = "${record.alarmId}:${record.originalFireAtMillis()}"
    // One malformed entry must not block every other receipt or the shared
    // course player. Check live records before consuming them in a transaction.
    private fun validSession(session: JSONObject): Boolean {
        if (session.opt("id") !is String || session.opt("expiresAt") !is Number) return false
        when (session.optString("phase")) {
            "completed", "cancelled", "unconfirmed" -> return true
            "ringing" -> Unit
            else -> return false
        }
        if (session.opt("startedAt") !is Number || session.optLong("duration") !in 5_000L..300_000L) return false
        return try {
            val record = OrbitReminderRecord.fromJson(session.getJSONObject("record"))
            val metadata = JSONObject(record.metadata)
            metadata.optBoolean("attendance") ||
                (metadata.opt("deadlineId") is String && metadata.opt("leadMinutes") is Number)
        } catch (_: org.json.JSONException) {
            false
        }
    }

    private fun mutate(context: Context, change: (JSONObject) -> Unit): JSONObject =
        OrbitReminderStore.mutateJsonState(context, "deadline_strong_sessions") { old ->
            (old ?: JSONObject()).also { root ->
                val kept = JSONArray()
                val sessions = root.optJSONArray("sessions") ?: JSONArray()
                val now = System.currentTimeMillis()
                for (i in 0 until sessions.length()) {
                    val s = sessions.optJSONObject(i) ?: continue
                    if (s.optLong("expiresAt") > now - 7 * 86400000L && validSession(s)) kept.put(s)
                }
                root.put("sessions", kept)
                val events = root.optJSONArray("events")
                val receipts = JSONArray()
                for (i in 0 until (events?.length() ?: 0)) {
                    val event = events?.optJSONObject(i) ?: continue
                    if (event.opt("id") is String && event.opt("deadlineId") is String &&
                        event.opt("leadMinutes") is Number && event.opt("fireAtMillis") is Number
                    ) receipts.put(event)
                }
                root.put("events", receipts)
                change(root)
            }
        }!!
    fun visibility(context: Context, visible: Boolean) {
        OrbitReminderStore.updateMetadata(context, mapOf("app_visible_pid" to if (visible) Process.myPid().toString() else null))
        if (visible) open(context)
    }
    fun foreground(context: Context): Boolean {
        val pid = OrbitReminderStore.metadata(context)["app_visible_pid"]?.toIntOrNull() ?: return false
        val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        return try {
            manager.runningAppProcesses?.any {
                it.pid == pid && it.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
            } == true
        } catch (_: SecurityException) {
            false
        }
    }
    private fun advance(s: JSONObject, now: Long) {
        if (s.optString("phase") in setOf("completed", "cancelled", "unconfirmed")) return
        OrbitStrongReminderService.correctClock(s, now)
        val started = s.getLong("startedAt")
        val length = s.getLong("duration")
        if (now >= s.getLong("expiresAt")) {
            s.put("phase", if (s.optBoolean("attendance")) "cancelled" else "unconfirmed")
            return
        }
        val round = ((now - started) / (length + 15000)).toInt().coerceIn(0,2) + 1
        s.put("round", round).put("roundEnd", started + (round - 1) * (length + 15000) + length)
    }
    fun active(s: JSONObject) = s.optString("phase") == "ringing" && System.currentTimeMillis() < s.optLong("expiresAt")
    fun shouldPlay(s: JSONObject) = active(s) && System.currentTimeMillis() < s.optLong("roundEnd")
    private fun confirm(root: JSONObject, s: JSONObject) {
        if (!active(s)) return
        s.put("phase", "completed")
        if (s.optBoolean("attendance")) return
        val r = s.getJSONObject("record")
        val meta = JSONObject(r.getString("metadata"))
        root.getJSONArray("events").put(JSONObject().put("id", s.getString("id"))
            .put("deadlineId", meta.getString("deadlineId")).put("leadMinutes", meta.getInt("leadMinutes"))
            .put("fireAtMillis", s.optLong("originalFireAtMillis", r.getLong("fireAtMillis"))))
    }
    fun start(context: Context, record: OrbitReminderRecord): JSONObject {
        val meta = JSONObject(record.metadata)
        val attendance = meta.optBoolean("attendance")
        val visible = !attendance && foreground(context)
        val id = key(record)
        var selected: JSONObject? = null
        mutate(context) { root ->
            val sessions = root.getJSONArray("sessions")
            for (i in 0 until sessions.length()) if (sessions.getJSONObject(i).getString("id") == id) selected = sessions.getJSONObject(i)
            if (selected == null) {
                // A rescheduled deadline can reuse the same notification ID.
                for (i in 0 until sessions.length()) {
                    val previous = sessions.getJSONObject(i)
                    if (active(previous) && previous.getJSONObject("record").getInt("alarmId") == record.alarmId) {
                        previous.put("phase", "cancelled")
                    }
                }
                val length = (JSONObject(record.metadata).getJSONObject("strong").optInt("durationSeconds",30).coerceIn(5,300) * 1000L)
                selected = JSONObject().put("id",id).put("startedAt",record.fireAtMillis)
                    .put("originalFireAtMillis", record.originalFireAtMillis())
                    .put("expiresAt",record.fireAtMillis + length * 3 + 30000).put("duration",length)
                    .put("round",1).put("roundEnd",record.fireAtMillis+length).put("phase","ringing").put("record",record.toJson())
                if (attendance) selected!!.put("attendance", true)
                    .put("expiresAt", minOf(meta.getLong("until"), record.fireAtMillis + length))
                sessions.put(selected)
            }
            advance(selected!!,System.currentTimeMillis())
            if (visible) confirm(root, selected!!)
        }
        return selected!!
    }
    internal fun resolved(context: Context, record: OrbitReminderRecord): Boolean {
        val id = key(record)
        return states(context).any {
            it.optString("id") == id && it.optString("phase") in setOf("completed", "cancelled")
        }
    }

    /** A failed notification/start must not leave an invisible session for another player to pick up. */
    internal fun degrade(context: Context, record: OrbitReminderRecord) {
        if (!isDeadline(record)) return
        val id = key(record)
        mutate(context) { root ->
            val sessions = root.getJSONArray("sessions")
            for (i in sessions.length() - 1 downTo 0) {
                val session = sessions.getJSONObject(i)
                if (session.optString("phase") == "ringing" && session.optString("id") == id &&
                    session.getJSONObject("record").getLong("fireAtMillis") == record.fireAtMillis
                ) sessions.remove(i)
            }
        }
    }
    fun states(context: Context, onActive: (JSONObject) -> Unit = {}): List<JSONObject> {
        val root = mutate(context) { root ->
            val sessions = root.getJSONArray("sessions")
            for (i in 0 until sessions.length()) {
                val state = sessions.getJSONObject(i)
                advance(state, System.currentTimeMillis())
                if (active(state)) onActive(state)
            }
        }
        val sessions = root.getJSONArray("sessions")
        return (0 until sessions.length()).map { sessions.getJSONObject(it) }
    }
    fun anyActive(context: Context) = states(context).any(::active)
    // Attendance shares the open-app player, never DDL receipts or reconciliation.
    fun dismissAttendance(context: Context, occurrence: Long?) {
        var changed = false
        mutate(context) { root ->
            val sessions = root.getJSONArray("sessions")
            for (i in 0 until sessions.length()) {
                val s = sessions.getJSONObject(i)
                if (s.optBoolean("attendance") && s.optString("phase") == "ringing" &&
                    (occurrence == null || s.optLong("originalFireAtMillis") == occurrence)) {
                    s.put("phase", "cancelled")
                    changed = true
                }
            }
        }
        if (changed) OrbitStrongReminderService.stop(context)
    }
    fun open(context: Context, refreshPlayer: Boolean = true): JSONObject {
        val removed = mutableListOf<Int>()
        val root = mutate(context) { root ->
            val sessions = root.getJSONArray("sessions")
            for (i in 0 until sessions.length()) {
                val s = sessions.getJSONObject(i)
                advance(s, System.currentTimeMillis())
                if (s.optBoolean("attendance") && !refreshPlayer) continue
                if (active(s)) { removed.add(s.getJSONObject("record").getInt("notificationId")); confirm(root,s) }
            }
        }
        cancelNotifications(context, removed)
        if (removed.isNotEmpty() && refreshPlayer) OrbitStrongReminderService.stop(context)
        return JSONObject().put("events",root.getJSONArray("events"))
    }
    fun eventsHandled(context: Context, ids: Set<String>): JSONObject {
        val root = mutate(context) { root ->
            val remaining=JSONArray(); val events=root.getJSONArray("events")
            for(i in 0 until events.length()) if(events.getJSONObject(i).getString("id") !in ids) remaining.put(events.getJSONObject(i))
            root.put("events",remaining)
        }
        return JSONObject().put("events",root.getJSONArray("events"))
    }
    fun reconcile(context: Context, valid: Set<String>) {
        val cancelled=mutableListOf<Int>()
        mutate(context) { root ->
            val sessions=root.getJSONArray("sessions")
            for(i in 0 until sessions.length()) {
                val s=sessions.getJSONObject(i)
                advance(s, System.currentTimeMillis())
                if(!active(s) || s.optBoolean("attendance")) continue
                val record=s.getJSONObject("record"); val meta=JSONObject(record.getString("metadata"))
                val occurrence = s.optLong("originalFireAtMillis", record.getLong("fireAtMillis"))
                val identity="${meta.getString("deadlineId")}:${meta.getInt("leadMinutes")}:$occurrence"
                if(identity !in valid) { s.put("phase","cancelled");cancelled.add(record.getInt("notificationId")) }
            }
        }
        cancelNotifications(context, cancelled)
        if(cancelled.isNotEmpty() && !anyActive(context) && !OrbitStrongSession.isActive(OrbitStrongSession.state(context))) OrbitStrongReminderService.stop(context)
    }
    private fun cancelNotifications(context: Context, ids: List<Int>) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        for (id in ids) {
            try {
                manager.cancel(id)
            } catch (error: Exception) {
                OrbitReminderDiagnostics.failure(context, "deadline_cancel", id, error)
            }
        }
    }
}
