package com.must.orbit.orbit

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeParseException

internal fun reminderInstant(value: String): Long = try {
    OffsetDateTime.parse(value).toInstant().toEpochMilli()
} catch (_: DateTimeParseException) {
    LocalDateTime.parse(value).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()
}

internal fun JSONObject.originalReminderTime(): Long {
    // Calendar anchors follow the device zone. Relative intervals are elapsed
    // seconds even when the anchor crosses the spring gap or autumn overlap.
    if (!isNull("wallTime")) return reminderInstant(getString("wallTime")) + getLong("elapsedSeconds") * 1000L
    if (!isNull("originalFireAt")) return reminderInstant(getString("originalFireAt"))
    if (!isNull("courseStartAt") && !isNull("leadMinutes")) {
        return reminderInstant(getString("courseStartAt")) - getInt("leadMinutes") * 60_000L
    }
    return reminderInstant(getString("fireAt"))
}

internal enum class OrbitReminderDeliveryResult { DELIVERED, SKIPPED, RETRY }

/** Shares the v5 delivery ledger with Flutter. SQLite serializes cross-process actions. */
object OrbitReminderLedger {

    private fun open(context: Context): SQLiteDatabase? {
        val path = OrbitReminderStore.metadata(context)["database_path"] ?: return null
        val db = SQLiteDatabase.openDatabase(path, null, SQLiteDatabase.OPEN_READWRITE or SQLiteDatabase.ENABLE_WRITE_AHEAD_LOGGING)
        try {
            db.rawQuery("PRAGMA busy_timeout = 5000", null).use { it.moveToFirst() }
        } catch (error: Exception) {
            db.close()
            throw error
        }
        return db
    }

    private fun identity(record: OrbitReminderRecord): JSONObject = JSONObject(record.metadata)

    private fun deadlineSlot(meta: JSONObject) =
        "@deadline|${meta.getString("deadlineId")}|${meta.getInt("leadMinutes")}"

    private fun publicationKey(rule: String, session: String, meta: JSONObject): String =
        org.json.JSONArray().put("published").put(rule).put(session)
            .put(meta.optInt("sendIndex", 1)).put(meta.optBoolean("fallback")).toString()

    // A failed ledger write leaves a local publication proof. Its retry
    // must not compete with reminders which still need an audible post.
    internal fun awaitingDeadlineReceipt(
        context: Context, record: OrbitReminderRecord, meta: JSONObject,
    ): Boolean {
        if (meta.isNull("deadlineId") || meta.isNull("leadMinutes")) return false
        val session = "${deadlineSlot(meta)}|${record.originalFireAtMillis()}"
        return meta.optBoolean("receiptOnly") ||
            OrbitReminderStore.wasPublished(context, publicationKey("@deadline", session, meta))
    }

    fun acknowledged(context: Context, record: OrbitReminderRecord): Boolean {
        val meta = identity(record)
        val rule = meta.optString("ruleId")
        if (rule.isEmpty() || rule == "null") return false
        open(context)?.use { db ->
            db.rawQuery(
                "SELECT acknowledged FROM reminder_delivery WHERE rule_id=? AND session_id=?",
                arrayOf(rule, meta.optString("sessionId")),
            ).use {
                return it.moveToFirst() && it.getInt(0) == 1
            }
        }
        return false
    }

    internal fun deliver(
        context: Context,
        record: OrbitReminderRecord,
        publish: () -> Boolean,
    ): OrbitReminderDeliveryResult {
        return OrbitReminderStore.withPlanLock(context) { deliverLocked(context, record, publish) }
    }

    private fun deliverLocked(
        context: Context,
        record: OrbitReminderRecord,
        publish: () -> Boolean,
    ): OrbitReminderDeliveryResult {
        val meta = identity(record)
        val deadline = !meta.isNull("deadlineId") && !meta.isNull("leadMinutes")
        val rule = if (deadline) "@deadline" else meta.optString("ruleId")
        if (rule.isEmpty() || rule == "null") {
            // Course IDs are reassigned when Dart rebuilds the plan. Use the
            // occurrence, not the request code, to survive a clock rollback.
            val key = if (record.restoreOnReboot && !meta.isNull("fireAt") && !meta.optBoolean("fallback")) {
                org.json.JSONArray().put(record.payload).put(meta.getString("fireAt")).toString()
            } else null
            if (key != null && OrbitReminderStore.wasPublished(context, key)) return OrbitReminderDeliveryResult.SKIPPED
            if (!publish()) return OrbitReminderDeliveryResult.RETRY
            if (key != null) OrbitReminderStore.rememberPublished(context, key)
            return OrbitReminderDeliveryResult.DELIVERED
        }
        val slot = if (deadline) deadlineSlot(meta) else null
        val session = if (deadline) "$slot|${record.originalFireAtMillis()}" else meta.getString("sessionId")
        val index = meta.optInt("sendIndex", 1)
        val db = open(context) ?: return OrbitReminderDeliveryResult.RETRY
        db.use {
            val skipped = it.rawQuery(
                "SELECT acknowledged,processed_index FROM reminder_delivery WHERE rule_id=? AND session_id=?",
                arrayOf(rule, session),
            ).use { cursor ->
                cursor.moveToFirst() && (cursor.getInt(0) == 1 ||
                    cursor.getInt(1) > index || (cursor.getInt(1) == index && !meta.optBoolean("fallback")))
            }
            if (skipped) {
                OrbitReminderDiagnostics.event("delivery_skipped", record.alarmId, "acknowledged_or_processed")
                return OrbitReminderDeliveryResult.SKIPPED
            }
            // A notification can succeed while Flutter's database rejects the
            // subsequent write. Retry the receipt without playing the alarm
            // again, even after the receiver process has been restarted.
            val fallback = meta.optBoolean("fallback")
            val receipt = publicationKey(rule, session, meta)
            val published = meta.optBoolean("receiptOnly") || OrbitReminderStore.wasPublished(context, receipt)
            if (!published) {
                if (deadline && (meta.optBoolean("deliveryPending") || meta.optBoolean("catchUp")) &&
                    laterLeadDelivered(it, meta, record.originalFireAtMillis())) {
                    return OrbitReminderDeliveryResult.SKIPPED
                }
                if (!publish()) return OrbitReminderDeliveryResult.RETRY
                OrbitReminderStore.rememberPublished(context, receipt)
            }
            // No SQLite writer is held across notification or service IPC.
            it.beginTransactionNonExclusive()
            try {
                it.execSQL("INSERT OR IGNORE INTO reminder_delivery(rule_id,session_id) VALUES(?,?)", arrayOf(rule, session))
                it.execSQL(
                    "UPDATE reminder_delivery SET processed_index=MAX(processed_index,?),catchup_index=MAX(catchup_index,?) WHERE rule_id=? AND session_id=?",
                    arrayOf<Any>(index, if (meta.optBoolean("catchUp")) index else 0, rule, session),
                )
                it.delete("reminder_schedule", "rule_id=? AND session_id=? AND send_index<=?", arrayOf(rule, session, index.toString()))
                if (slot != null) {
                    // Before versioned receipts, the session was just the lead-time slot.
                    it.delete("reminder_schedule", "rule_id=? AND session_id=? AND fire_at=?",
                        arrayOf(rule, slot, record.originalFireAtMillis().toString()))
                    removeSupersededLeads(it, meta, record.originalFireAtMillis())
                }
                it.setTransactionSuccessful()
            } finally { it.endTransaction() }
            // Fallback posts may replace an already processed strong alarm.
            // Retain their own bounded receipt so duplicate broadcasts skip them.
            if (!fallback) OrbitReminderStore.forgetPublication(context, receipt)
            return if (published) OrbitReminderDeliveryResult.SKIPPED else OrbitReminderDeliveryResult.DELIVERED
        }
    }

    // A newer normal alarm can succeed before maintenance sees an older
    // deferred one. Its native row is gone, but the versioned receipt remains.
    private fun laterLeadDelivered(db: SQLiteDatabase, meta: JSONObject, at: Long): Boolean {
        val due = at + meta.getLong("leadMinutes") * 60_000L
        val prefix = "@deadline|${meta.getString("deadlineId")}|"
        db.rawQuery(
            """SELECT session_id FROM reminder_delivery WHERE rule_id='@deadline'
               AND processed_index>0 AND instr(session_id,?)=1""",
            arrayOf(prefix),
        ).use { rows ->
            while (rows.moveToNext()) {
                val session = rows.getString(0)
                val sent = session.substringAfterLast('|').toLongOrNull() ?: continue
                if (sent <= at || sent >= due || (due - sent) % 60_000L != 0L) continue
                if (session == "$prefix${(due - sent) / 60_000L}|$sent") return true
            }
        }
        return false
    }

    // If several leads elapsed during sleep, posting the newest also retires
    // older leads for that same due instant. Never retire an edited occurrence.
    private fun removeSupersededLeads(db: SQLiteDatabase, meta: JSONObject, at: Long) {
        val due = at + meta.getLong("leadMinutes") * 60_000L
        val prefix = "@deadline|${meta.getString("deadlineId")}|"
        val superseded = mutableListOf<Pair<String, Long>>()
        db.rawQuery(
            "SELECT session_id,fire_at FROM reminder_schedule WHERE rule_id='@deadline' AND fire_at<?",
            arrayOf(at.toString()),
        ).use { rows ->
            while (rows.moveToNext()) {
                val session = rows.getString(0)
                val earlier = rows.getLong(1)
                val minutes = (due - earlier) / 60_000L
                if (due - earlier != minutes * 60_000L) continue
                val slot = prefix + minutes
                if (session == slot || session == "$slot|$earlier") superseded.add(session to earlier)
            }
        }
        for ((session, earlier) in superseded) {
            db.delete("reminder_schedule", "rule_id='@deadline' AND session_id=? AND fire_at=?",
                arrayOf(session, earlier.toString()))
        }
    }

    fun acknowledge(context: Context, rule: String, session: String) = OrbitReminderStore.withPlanLock(context) {
        open(context)?.use { db ->
            db.beginTransactionNonExclusive()
            try {
                db.execSQL("INSERT OR IGNORE INTO reminder_delivery(rule_id,session_id) VALUES(?,?)", arrayOf(rule, session))
                db.execSQL("UPDATE reminder_delivery SET acknowledged=1 WHERE rule_id=? AND session_id=?", arrayOf(rule, session))
                db.delete("reminder_schedule", "rule_id=? AND session_id=?", arrayOf(rule, session))
                db.setTransactionSuccessful()
            } finally { db.endTransaction() }
        }
        OrbitReminderManager.cancelMatching(context) {
            val meta = identity(it)
            meta.optString("ruleId") == rule && meta.optString("sessionId") == session
        }
    }

    fun replenish(context: Context, ruleId: String? = null, sessionId: String? = null) =
        OrbitReminderStore.withPlanLock(context) {
            val now = System.currentTimeMillis()
            val records = nextCustomRecords(context, now, ruleId, sessionId) ?: return@withPlanLock
            val needed = records.filter { record ->
                val existing = OrbitReminderStore.get(context, record.alarmId)
                existing == null || (!identity(existing).optBoolean("deliveryPending") &&
                    (existing.fireAtMillis <= now || existing.fireAtMillis != record.fireAtMillis))
            }
            if (needed.isNotEmpty()) OrbitReminderManager.scheduleBatch(context, needed, true, true)
        }

    /** Null means no ledger is configured. Keep the native copy in that case. */
    internal fun nextCustomRecords(
        context: Context, now: Long, ruleId: String? = null, sessionId: String? = null,
    ): List<OrbitReminderRecord>? {
        val db = open(context) ?: return null
        val groups = linkedMapOf<Pair<String, String>, Pair<Long, JSONObject>>()
        db.use {
            val filter = if (ruleId != null && sessionId != null) " AND s.rule_id=? AND s.session_id=?" else ""
            val args = if (filter.isNotEmpty()) arrayOf(ruleId!!, sessionId!!) else null
            val sql = """
                SELECT s.rule_id,s.session_id,s.spec FROM reminder_schedule s
                LEFT JOIN reminder_delivery d ON s.rule_id=d.rule_id AND s.session_id=d.session_id
                WHERE s.rule_id NOT IN ('@deadline','@builtin') AND COALESCE(d.acknowledged,0)=0
                AND s.send_index>COALESCE(d.processed_index,0)
            """.trimIndent()
            it.rawQuery(sql + filter, args).use { cursor ->
                while (cursor.moveToNext()) {
                    val key = cursor.getString(0) to cursor.getString(1)
                    try {
                        val meta = JSONObject(cursor.getString(2))
                        if (meta.getString("ruleId") != key.first || meta.getString("sessionId") != key.second) continue
                        meta.getInt("alarmId")
                        meta.getInt("notificationId")
                        meta.getString("title")
                        meta.getString("body")
                        meta.getString("payload")
                        val at = meta.originalReminderTime()
                        if (at < now - 86_400_000L) continue
                        val previous = groups[key]?.first
                        // A real send due before a catch-up takes priority. Otherwise,
                        // select the latest missed send, then the earliest future one.
                        fun rank(time: Long) = when {
                            time > now + 1000L -> 2
                            time <= now -> 1
                            else -> 0
                        }
                        if (previous == null || rank(at) < rank(previous) ||
                            (rank(at) == rank(previous) && (if (at <= now) at > previous else at < previous))) {
                            groups[key] = at to meta
                        }
                    } catch (_: Exception) {
                        android.util.Log.w("OrbitReminders", "Invalid reminder schedule")
                    }
                }
            }
        }
        val config = OrbitReminderStore.metadata(context)
        return groups.values.map { (at, next) ->
            var title = next.getString("title")
            var body = next.getString("body")
            val catchUp = at <= now
            val label = "[${config["catchup_label"] ?: "Catch-up"}] "
            if (next.optBoolean("catchUp")) {
                title = title.removePrefix(label)
                body = body.lines().dropLast(3).joinToString("\n")
            }
            if (catchUp) {
                val format = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.getDefault())
                title = label + title
                body += "\n${config["original_label"] ?: "Originally scheduled"}: ${format.format(Date(at))}\n" +
                    "${config["delivered_label"] ?: "Delivered"}: ${format.format(Date(now))}\n${config["catchup_notice"] ?: "This is a catch-up message, not a real-time reminder."}"
            }
            next.put("catchUp", catchUp)
            OrbitReminderRecord(next.getInt("alarmId"), next.getInt("notificationId"),
                if (catchUp) now + 1000 else at, title, body, null, next.getString("payload"),
                config["channel_name"] ?: "Course reminders", config["channel_description"] ?: "Course reminders", true, next.toString())
        }
    }
}
