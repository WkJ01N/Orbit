package com.must.orbit.orbit

import android.Manifest
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import org.json.JSONObject

data class OrbitReminderScheduleResult(
    val scheduled: Boolean,
    val usedInexactFallback: Boolean = false,
)

data class OrbitBatchScheduleResult(
    val scheduled: Int,
    val armed: Int,
    val failed: Int,
    val usedInexactFallback: Boolean,
    val scheduledNotificationIds: List<Int>,
)

object OrbitReminderManager {
    const val channelId = "orbit_course_reminders"
    const val payloadExtra = "orbit_notification_payload"
    const val alarmIdExtra = "orbit_alarm_id"

    internal const val maxArmedSystemAlarms = 300
    private const val deferredAlarmsMetadataKey = "has_deferred_alarms"

    private const val classLeadAlarmBase = 1
    private const val checkInAlarmLimit = 1_000_000
    private const val nextDaySummaryAlarmBase = 1_000_000
    private const val nextDaySummaryAlarmLimit = nextDaySummaryAlarmBase + 30

    internal const val fireAtExtra = "orbit_fire_at"
    private const val armedIdsKey = "armed_alarm_ids"
    private const val maintenanceRequestCode = 2_100_000
    private const val maintenanceIntervalMillis = 6L * 60L * 60L * 1000L
    private const val retryRetentionMillis = 24L * 60L * 60L * 1000L
    private const val courseGraceMillis = 15 * 60_000L
    private data class DeadlineOccurrence(val id: String, val due: Long)

    private fun deliveryPending(record: OrbitReminderRecord): Boolean =
        JSONObject(record.metadata).optBoolean("deliveryPending")

    // A retry changes the AlarmManager timestamp, never the course's validity
    // window. Resolve local anchors again after a clock or time zone change.
    internal fun originalTime(record: OrbitReminderRecord, meta: JSONObject): Long? = when {
        !meta.isNull("deadlineId") -> record.originalFireAtMillis()
        !meta.isNull("fireAt") || !meta.isNull("wallTime") || !meta.isNull("originalFireAt") ||
            (!meta.isNull("courseStartAt") && !meta.isNull("leadMinutes")) -> meta.originalReminderTime()
        !meta.isNull("originalFireAtMillis") -> meta.getLong("originalFireAtMillis")
        else -> null
    }

    private fun isTimedCourse(record: OrbitReminderRecord, meta: JSONObject) =
        meta.isNull("ruleId") && meta.isNull("deadlineId") &&
            (record.alarmId in classLeadAlarmBase until checkInAlarmLimit || !meta.isNull("courseEndAt"))

    internal fun courseExpired(
        record: OrbitReminderRecord, meta: JSONObject, now: Long, original: Long? = originalTime(record, meta),
    ): Boolean {
        if (!isTimedCourse(record, meta)) return false
        val at = original ?: meta.optLong("deliveryPendingSince", record.fireAtMillis)
        return now - at > courseGraceMillis ||
            (!meta.isNull("courseEndAt") && reminderInstant(meta.getString("courseEndAt")) <= now)
    }

    internal fun resetRetry(meta: JSONObject) {
        meta.remove("deliveryPending")
        meta.remove("deliveryPendingSince")
        meta.remove("deliveryAttempt")
    }

    fun schedule(
        context: Context, record: OrbitReminderRecord, exactPreferred: Boolean, allowInexactFallback: Boolean,
    ): OrbitReminderScheduleResult {
        val result = scheduleBatch(context, listOf(record), exactPreferred, allowInexactFallback)
        return OrbitReminderScheduleResult(result.scheduled == 1, result.usedInexactFallback)
    }

    fun scheduleBatch(
        context: Context,
        records: List<OrbitReminderRecord>,
        exactPreferred: Boolean,
        allowInexactFallback: Boolean,
    ): OrbitBatchScheduleResult = OrbitReminderStore.withPlanLock(context) {
        val now = System.currentTimeMillis()
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        if (!allowInexactFallback && (!exactPreferred || !canScheduleExact(alarmManager))) {
            OrbitReminderDiagnostics.event(context, "schedule_batch_rejected", reason = "exact_unavailable")
            OrbitReminderStore.updateMetadata(context, mapOf("schedule_failure" to "schedule_batch:exact_unavailable"))
            return@withPlanLock OrbitBatchScheduleResult(0, 0, records.size, false, emptyList())
        }
        // Persist no replacement command in a record. A retry or ledger refill
        // belongs to a single occurrence and must not replace unrelated alarms.
        val previous by lazy { OrbitReminderStore.load(context).values }
        val pendingCourses by lazy {
            previous.filter { it.alarmId in classLeadAlarmBase until checkInAlarmLimit }
                .mapTo(mutableSetOf()) { it.payload to JSONObject(it.metadata).optString("fireAt") }
        }
        var ignored = 0
        var replace = false
        val valid = linkedMapOf<Int, OrbitReminderRecord>()
        for (input in records) {
            val meta = JSONObject(input.metadata)
            val fullPlan = meta.remove("replaceCourseReminders") == true
            replace = replace || fullPlan
            val recovery = meta.remove("recoverIfPending") == true
            if (recovery) {
                val identity = input.payload to meta.optString("fireAt")
                if (identity !in pendingCourses || courseExpired(input, meta, now + 1000L)) {
                    ignored++
                    continue
                }
            } else if (input.fireAtMillis <= now && (!fullPlan || now - input.fireAtMillis > 60_000L)) continue
            val record = if (fullPlan || recovery) input.copy(
                fireAtMillis = if (input.fireAtMillis <= now) now + 1000L else input.fireAtMillis,
                metadata = meta.toString(),
            ) else input
            valid[record.alarmId] = record
        }
        val remove = if (replace) {
            previous.filter { isCourseReminder(it) && it.alarmId !in valid }
                .map { it.alarmId }
        } else emptyList()
        OrbitReminderStore.upsertBatch(context, valid.values.toList(), remove)
        // An upgrade can have registered alarms but no persisted window yet.
        if (remove.isNotEmpty() && OrbitReminderStore.metadata(context)[armedIdsKey] == null) {
            remove.forEach { cancelAlarmOnly(context, it) }
        }
        val result = armWindow(context, valid.keys, exactPreferred, allowInexactFallback)
        if (!allowInexactFallback) {
            // Exact-only diagnostics must never return as ordinary inexact retries.
            OrbitReminderStore.removeBatch(context, valid.keys - result.armed)
        }
        val scheduled = valid.values.filter {
            it.alarmId !in result.failed && (allowInexactFallback || it.alarmId in result.armed)
        }.map { it.notificationId }
        val failed = records.size - ignored - scheduled.size
        val armed = result.armed.count { it in valid }
        OrbitReminderDiagnostics.event(context, "schedule_batch",
            reason = "stored=${scheduled.size},armed=$armed,failed=$failed")
        ensureMaintenanceAlarm(context)
        OrbitReminderKeepAliveService.reconcile(context)
        OrbitBatchScheduleResult(scheduled.size, armed, failed, result.usedFallback, scheduled)
    }

    private class WindowResult(
        val armed: MutableSet<Int> = mutableSetOf(),
        val failed: MutableSet<Int> = mutableSetOf(),
        var usedFallback: Boolean = false,
    )

    /** One global cap across full plans, incremental additions, retries and repeat sequences. */
    private fun armWindow(
        context: Context,
        changed: Set<Int> = emptySet(),
        exactPreferred: Boolean = true,
        allowInexactFallback: Boolean = true,
        restore: List<OrbitReminderRecord>? = null,
    ): WindowResult {
        val now = System.currentTimeMillis()
        val state = OrbitReminderStore.metadata(context)
        val previous = state[armedIdsKey]?.split(',')?.mapNotNull(String::toIntOrNull)?.toSet()
        // Include just-due rows. A deferred 301st alarm can share a timestamp
        // with the entire first window, and inexact alarms can be late in Doze.
        val ordered = restore?.sortedWith(compareBy({ it.fireAtMillis }, { it.alarmId }))
            ?: OrbitReminderStore.loadEarliestFuture(context, now - retryRetentionMillis, maxArmedSystemAlarms + 1)
        val window = ordered.take(maxArmedSystemAlarms)
        val ids = window.mapTo(mutableSetOf()) { it.alarmId }
        // Evict before registering: some OEMs reject all new registrations at the cap.
        val oldIds = previous ?: OrbitReminderStore.load(context).keys
        (oldIds - ids).forEach { cancelAlarmOnly(context, it) }
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val result = WindowResult()
        for (record in window) {
            val id = record.alarmId
            if (restore == null && id !in changed && previous?.contains(id) == true) {
                result.armed.add(id)
                continue
            }
            val attempt = try {
                armAlarm(context, alarmManager, record, id !in changed || exactPreferred,
                    id !in changed || allowInexactFallback)
            } catch (error: RuntimeException) {
                OrbitReminderDiagnostics.failure(context, "arm_alarm", id, error)
                OrbitReminderScheduleResult(false)
            }
            if (attempt.scheduled) {
                result.armed.add(id)
                result.usedFallback = result.usedFallback || attempt.usedInexactFallback
            } else {
                cancelAlarmOnly(context, id)
                result.failed.add(id)
            }
        }
        // An OS rejection is not a delivery. Retain the record for maintenance.
        val deferred = ordered.size > maxArmedSystemAlarms || result.failed.isNotEmpty()
        OrbitReminderStore.updateMetadata(context, mapOf(
            deferredAlarmsMetadataKey to if (deferred) "1" else null,
            armedIdsKey to result.armed.joinToString(","),
        ))
        return result
    }

    private fun armAlarm(
        context: Context,
        alarmManager: AlarmManager,
        record: OrbitReminderRecord,
        exactPreferred: Boolean,
        allowInexactFallback: Boolean,
    ): OrbitReminderScheduleResult {
        val operation = reminderPendingIntent(
            context,
            record.alarmId,
            PendingIntent.FLAG_UPDATE_CURRENT,
            record.fireAtMillis,
        ) ?: return OrbitReminderScheduleResult(scheduled = false)

        if (exactPreferred && canScheduleExact(alarmManager)) {
            try {
                val showIntent = contentPendingIntent(context, record)
                alarmManager.setAlarmClock(
                    AlarmManager.AlarmClockInfo(record.fireAtMillis, showIntent),
                    operation,
                )
                return OrbitReminderScheduleResult(scheduled = true)
            } catch (error: SecurityException) {
                OrbitReminderDiagnostics.event(context, "schedule_exact_rejected", record.alarmId, error.javaClass.simpleName)
                // Continue to the explicit inexact fallback below.
            } catch (error: RuntimeException) {
                OrbitReminderDiagnostics.event(context, "schedule_exact_rejected", record.alarmId, error.javaClass.simpleName)
                // OEM AlarmManager implementations can reject an exact alarm.
            }
        }

        if (!allowInexactFallback) {
            return OrbitReminderScheduleResult(scheduled = false)
        }

        return try {
            alarmManager.setAndAllowWhileIdle(
                AlarmManager.RTC_WAKEUP,
                record.fireAtMillis,
                operation,
            )
            OrbitReminderScheduleResult(
                scheduled = true,
                usedInexactFallback = true,
            )
        } catch (error: RuntimeException) {
            OrbitReminderDiagnostics.failure(context, "schedule_inexact", record.alarmId, error)
            OrbitReminderScheduleResult(scheduled = false)
        }
    }

    fun cancel(context: Context, alarmId: Int) = OrbitReminderStore.withPlanLock(context) {
        OrbitReminderDiagnostics.event(context, "cancel", alarmId)
        OrbitReminderStore.remove(context, alarmId)
        cancelAlarmOnly(context, alarmId)
        armNextWindowIfNeeded(context)
        OrbitReminderKeepAliveService.reconcile(context)
    }

    fun cancelCourseReminders(context: Context) = cancelMatching(context, ::isCourseReminder)

    internal fun cancelMatching(context: Context, matches: (OrbitReminderRecord) -> Boolean) =
        OrbitReminderStore.withPlanLock(context) {
            val records = OrbitReminderStore.removeWhere(context, matches)
            records.forEach { cancelAlarmOnly(context, it.alarmId) }
            armNextWindowIfNeeded(context)
            OrbitReminderKeepAliveService.reconcile(context)
        }

    fun pendingCourseReminderCount(context: Context): Int {
        pruneExpired(context)
        return OrbitReminderStore.load(context).values.count(::isCourseReminder)
    }

    fun contains(context: Context, alarmId: Int): Boolean {
        pruneExpired(context)
        return OrbitReminderStore.get(context, alarmId) != null &&
            hasPendingAlarm(context, alarmId)
    }

    internal fun hasPendingAlarm(context: Context, alarmId: Int): Boolean =
        reminderPendingIntent(context, alarmId, PendingIntent.FLAG_NO_CREATE) != null

    internal fun pruneExpiredRecords(context: Context) {
        pruneExpired(context)
    }

    fun buildNotification(context: Context, record: OrbitReminderRecord, terminal: Boolean = false): Notification? {
        val meta = JSONObject(record.metadata)
        if (meta.optBoolean("attendance")) {
            if (!notificationsAllowed(context, OrbitAttendanceNotifications.alertChannel)) return null
            return if (terminal) null else OrbitAttendanceNotifications.build(context, record, meta)
        }
        if (!notificationsAllowed(context)) return null
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && manager.getNotificationChannel(channelId) == null) {
            manager.createNotificationChannel(
                NotificationChannel(
                    channelId,
                    record.channelName,
                    NotificationManager.IMPORTANCE_HIGH,
                ).apply {
                    description = record.channelDescription
                    lockscreenVisibility = Notification.VISIBILITY_PRIVATE
                },
            )
        }

        fun notificationBuilder() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }
        val publicVersion = notificationBuilder()
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("有一条提醒")
            .setShowWhen(false)
            .build()
        val builder = notificationBuilder()
        val strong = meta.optJSONObject("strong")?.optBoolean("enabled") == true
        val deadline = strong && OrbitDeadlineStrongSession.isDeadline(record)
        // Even a tap before the service has persisted its first state must not
        // race the quiz route with a second, asynchronous course detail sheet.
        val content = contentPendingIntent(context, record, challenge = strong && !deadline && !terminal)
        builder
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(record.title)
            .setContentText(record.body)
            .setContentIntent(content)
            .setCategory(if (strong) Notification.CATEGORY_ALARM else Notification.CATEGORY_REMINDER)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(publicVersion)
            .setAutoCancel(true)
            .setOnlyAlertOnce(!meta.optBoolean("fallback"))
            .setPriority(Notification.PRIORITY_MAX)
        record.bigText?.let { builder.setStyle(Notification.BigTextStyle().bigText(it)) }
        if (Build.VERSION.SDK_INT >= 26 && strong)
            builder.setGroup("orbit_strong").setGroupAlertBehavior(Notification.GROUP_ALERT_SUMMARY)
        val rule = meta.optString("ruleId")
        if(rule.isNotEmpty() && rule!="null") builder.setStyle(Notification.BigTextStyle().bigText(record.body))
        fun action(name: String, label: String) {
            val intent = Intent(context, OrbitReminderActionReceiver::class.java).setAction(name)
                .putExtra("rule", rule).putExtra("session", meta.optString("sessionId"))
            intent.data = android.net.Uri.parse("orbit://reminder/${record.notificationId}/$name")
            val pending = PendingIntent.getBroadcast(context, record.notificationId, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            builder.addAction(Notification.Action.Builder(null, label, pending).build())
        }
        val acknowledge = meta.optString("acknowledgeLabel")
        if (!strong && rule.isNotEmpty() && rule != "null" && acknowledge.isNotEmpty()) action("ack", acknowledge)
        if (strong && !terminal) {
            val label = meta.optString("stopLabel", "Stop")
            val locale = OrbitNativeLocale.fromTag(meta.optString("localeTag")) ?: when {
                label == "Stop" -> OrbitNativeLocale.EN
                label.contains("停") && record.body.contains("課") -> OrbitNativeLocale.ZH_HANT
                else -> OrbitNativeLocale.ZH_HANS
            }
            val guide = if (deadline) {
                locale.pick("Strong reminder: open Orbit to stop", "强提醒：打开 Orbit 即可关闭", "強提醒：開啟 Orbit 即可關閉")
            } else {
                locale.pick(
                    "Strong reminder: open Orbit and finish the task to stop",
                    "强提醒：点击打开 Orbit，完成答题后结束提醒",
                    "強提醒：點擊開啟 Orbit，完成答題後結束提醒",
                )
            }
            builder.setContentText(locale.withDetail(record.body, guide))
                .setStyle(Notification.BigTextStyle().bigText("${record.body}\n$guide"))
            val actionLabel = if (deadline) {
                acknowledge.takeIf { it.isNotBlank() && it != "null" }
                    ?: locale.pick("Open Orbit", "打开 Orbit", "開啟 Orbit")
            } else {
                locale.pick("Open and answer", "打开并答题", "開啟並答題")
            }
            builder.addAction(Notification.Action.Builder(null, actionLabel, content).build())
            val dismiss=Intent(context,OrbitReminderActionReceiver::class.java).setAction("strong_dismiss")
            dismiss.data=android.net.Uri.parse("orbit://reminder/${record.notificationId}/dismiss")
            builder.setDeleteIntent(PendingIntent.getBroadcast(context,record.notificationId,dismiss,PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        return builder.build()
    }

    fun postNotification(context: Context, incoming: OrbitReminderRecord): Boolean {
        val record = if (JSONObject(incoming.metadata).optJSONObject("strong")?.optBoolean("enabled") == true)
            OrbitExamQuietGuard.read(context).guard(incoming) else incoming
        val notification = try {
            buildNotification(context, record)
        } catch (error: RuntimeException) {
            OrbitReminderDiagnostics.failure(context, "build_notification", record.alarmId, error)
            return false
        } ?: run {
            OrbitReminderDiagnostics.event(context, "post_blocked", record.alarmId, "notifications_disabled")
            return false
        }
        val meta = JSONObject(record.metadata)
        val strong = meta.optJSONObject("strong")?.optBoolean("enabled") == true
        val deadline = strong && OrbitDeadlineStrongSession.isDeadline(record)
        if (meta.optBoolean("fallback") && OrbitDeadlineStrongSession.isDeadline(record) &&
            OrbitDeadlineStrongSession.resolved(context, record)) return true
        if (deadline) {
            val session = OrbitDeadlineStrongSession.start(context, record)
            if (!OrbitDeadlineStrongSession.active(session)) {
                return session.optString("phase") != "unconfirmed" || postNormalFallback(context, record)
            }
        }
        try {
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.notify(record.notificationId, notification)
        } catch (error: RuntimeException) {
            OrbitReminderDiagnostics.failure(context, "post", record.alarmId, error)
            if (deadline) OrbitDeadlineStrongSession.degrade(context, record)
            return false
        }
        OrbitReminderDiagnostics.event(context, "post", record.alarmId)
        return !strong || OrbitStrongReminderService.start(context, record)
    }

    fun notificationsAllowed(context: Context, channel: String = channelId): Boolean = try {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        (Build.VERSION.SDK_INT < 33 || context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) &&
            manager.areNotificationsEnabled() &&
            (Build.VERSION.SDK_INT < 26 || manager.getNotificationChannel(channel)?.importance != NotificationManager.IMPORTANCE_NONE)
    } catch (_: RuntimeException) {
        false
    }

    fun postNormalFallback(context: Context,record: OrbitReminderRecord): Boolean {
        OrbitReminderDiagnostics.event(context, "strong_fallback", record.alarmId)
        return postNotification(context, fallbackRecord(record))
    }

    private fun fallbackRecord(record: OrbitReminderRecord): OrbitReminderRecord {
        val meta = JSONObject(record.metadata)
        meta.optJSONObject("strong")?.put("enabled",false)
        meta.put("fallback",true)
        return record.copy(metadata = meta.toString())
    }

    /** The original post may already be committed when the service fails asynchronously. */
    internal fun recoverNormalFallback(context: Context, record: OrbitReminderRecord) {
        if (courseExpired(record, JSONObject(record.metadata), System.currentTimeMillis())) return
        try {
            if (postNormalFallback(context, record)) return
        } catch (error: Exception) {
            OrbitReminderDiagnostics.failure(context, "strong_fallback", record.alarmId, error)
        }
        deferDelivery(context, fallbackRecord(record))
    }

    /** Keep retry deadlines bounded after a wall-clock correction. */
    internal fun deferDelivery(context: Context, record: OrbitReminderRecord) = OrbitReminderStore.withPlanLock(context) {
        val now = System.currentTimeMillis()
        val current = OrbitReminderStore.get(context, record.alarmId)
        // A delayed foreground-service failure must not replace a newer course
        // that has since been assigned the same sequential alarm ID.
        if (current != null && (current.fireAtMillis != record.fireAtMillis || current.payload != record.payload)) {
            return@withPlanLock
        }
        val meta = JSONObject(record.metadata)
        val since = minOf(now, meta.optLong("deliveryPendingSince", now))
        val original = originalTime(record, meta)
        if (now - since > retryRetentionMillis || courseExpired(record, meta, now, original)) {
            cancel(context, record.alarmId)
            OrbitReminderDiagnostics.event(context, "retry_expired", record.alarmId)
            return@withPlanLock
        }
        val attempt = meta.optInt("deliveryAttempt", 0).coerceIn(0, 4)
        meta.put("deliveryPending", true).put("deliveryPendingSince", since)
            .put("deliveryAttempt", attempt + 1)
        if (!meta.isNull("deadlineId") || isTimedCourse(record, meta)) {
            meta.put("originalFireAtMillis", original ?: minOf(since, record.fireAtMillis))
        }
        val allowed = notificationsAllowed(context)
        val delay = if (allowed) 60_000L shl attempt else maintenanceIntervalMillis
        val retry = record.copy(fireAtMillis = now + delay, metadata = meta.toString())
        OrbitReminderStore.upsert(context, retry)
        if (allowed) {
            armWindow(context, setOf(record.alarmId))
        } else {
            cancelAlarmOnly(context, record.alarmId)
            armNextWindowIfNeeded(context)
        }
        OrbitReminderDiagnostics.event(context, "delivery_deferred", record.alarmId)
    }

    fun restorePersistedReminders(context: Context) = OrbitReminderStore.withPlanLock(context) {
        val now = System.currentTimeMillis()
        val records = OrbitReminderStore.load(context)
        val custom = try {
            OrbitReminderLedger.nextCustomRecords(context, now)
        } catch (error: Exception) {
            // The Flutter DB may be migrating or locked. Preserve its native copies.
            OrbitReminderDiagnostics.failure(context, "restore_ledger", error = error)
            null
        }
        val allowed = notificationsAllowed(context)
        val restored = linkedMapOf<Int, OrbitReminderRecord>()
        custom?.associateByTo(restored) { it.alarmId }
        // An edited assignment can reuse both its ID and its lead time.
        // Keep different due instants independent, including imminent sends.
        val missedDeadlines = mutableMapOf<DeadlineOccurrence, OrbitReminderRecord>()
        val imminent = mutableSetOf<DeadlineOccurrence>()
        val publishedAt = mutableMapOf<DeadlineOccurrence, Long>()
        val replayAt = now + 1000L
        for (record in records.values) {
            if (!record.restoreOnReboot) continue
            try {
                val meta = JSONObject(record.metadata)
                val deadline = !meta.isNull("deadlineId")
                val pending = meta.optBoolean("deliveryPending")
                if (!meta.isNull("ruleId") && custom != null && !meta.optBoolean("fallback")) {
                    if (!pending || record.alarmId !in restored) continue
                }
                // Rebase before checking expiry. A westward zone change can
                // move an apparently past local class back into the future.
                val original = originalTime(record, meta)
                val at = original ?: record.fireAtMillis
                val key = if (deadline) DeadlineOccurrence(
                    meta.getString("deadlineId"), at + meta.getLong("leadMinutes") * 60_000L,
                ) else null
                if (key != null && (pending || at <= now) &&
                    OrbitReminderLedger.awaitingDeadlineReceipt(context, record, meta)) {
                    publishedAt[key] = maxOf(publishedAt[key] ?: Long.MIN_VALUE, at)
                    // Repair receipts even if permission is still denied or
                    // the deadline passed. Never publish during reconciliation.
                    val repaired = try {
                        OrbitReminderLedger.deliver(context, record) { false } != OrbitReminderDeliveryResult.RETRY
                    } catch (error: Exception) {
                        OrbitReminderDiagnostics.failure(context, "restore_receipt", record.alarmId, error)
                        false
                    }
                    if (!repaired) {
                        meta.put("receiptOnly", true).put("deliveryPending", true).put("originalFireAtMillis", at)
                        restored[record.alarmId] = record.copy(
                            fireAtMillis = now + maintenanceIntervalMillis, metadata = meta.toString(),
                        )
                    }
                    continue
                }
                if (courseExpired(record, meta, replayAt, original)) continue
                if (at > now && (!pending || (original != null && !meta.optBoolean("fallback")))) {
                    if (key != null && at <= replayAt) imminent.add(key)
                    if (pending) resetRetry(meta)
                    restored[record.alarmId] = record.copy(fireAtMillis = at, metadata = meta.toString())
                    continue
                }
                if (pending) {
                    val since = minOf(now, meta.optLong("deliveryPendingSince", now))
                    if (now - since > retryRetentionMillis) {
                        restored.remove(record.alarmId)
                        continue
                    }
                    meta.put("deliveryPendingSince", since)
                }
                val next = if (pending && !allowed) now + maintenanceIntervalMillis else replayAt
                if (key != null) {
                    if (replayAt >= key.due || now - at > retryRetentionMillis) continue
                    val previous = missedDeadlines[key]
                    if (previous == null || previous.originalFireAtMillis() < at) {
                        meta.put("catchUp", true).put("originalFireAtMillis", at)
                        missedDeadlines[key] = record.copy(fireAtMillis = next, metadata = meta.toString())
                    }
                } else {
                    val grace = if (meta.isNull("ruleId")) courseGraceMillis else retryRetentionMillis
                    if (pending || now - at <= grace) {
                        restored[record.alarmId] = record.copy(fireAtMillis = next, metadata = meta.toString())
                    }
                }
            } catch (error: Exception) {
                OrbitReminderDiagnostics.failure(context, "restore_record", record.alarmId, error)
            }
        }
        for ((key, record) in missedDeadlines) {
            if (key !in imminent && record.originalFireAtMillis() > (publishedAt[key] ?: Long.MIN_VALUE)) {
                restored[record.alarmId] = record
            }
        }
        OrbitReminderStore.upsertBatch(context, restored.values.filter { it != records[it.alarmId] }, records.keys - restored.keys)
        armWindow(context, restore = restored.values.filter { allowed || !deliveryPending(it) })
        ensureMaintenanceAlarm(context)
        OrbitReminderKeepAliveService.reconcile(context)
    }

    fun armNextWindowIfNeeded(context: Context) = OrbitReminderStore.withPlanLock(context) {
        if (OrbitReminderStore.metadata(context)[deferredAlarmsMetadataKey] == "1") armWindow(context)
        Unit
    }

    fun ensureMaintenanceAlarm(context: Context) = try {
        registerMaintenanceAlarm(context)
    } catch (error: RuntimeException) {
        OrbitReminderDiagnostics.failure(context, "maintenance_alarm", error = error)
    }

    private fun registerMaintenanceAlarm(context: Context) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val intent = Intent(context, OrbitReminderMaintenanceReceiver::class.java).apply {
            action = "${context.packageName}.REMINDER_MAINTENANCE"
        }
        val pendingIntent = PendingIntent.getBroadcast(
            context,
            maintenanceRequestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        alarmManager.setInexactRepeating(
            AlarmManager.ELAPSED_REALTIME_WAKEUP,
            android.os.SystemClock.elapsedRealtime() + maintenanceIntervalMillis,
            maintenanceIntervalMillis,
            pendingIntent,
        )
    }

    private fun canScheduleExact(alarmManager: AlarmManager): Boolean = try {
        Build.VERSION.SDK_INT < Build.VERSION_CODES.S || alarmManager.canScheduleExactAlarms()
    } catch (_: RuntimeException) {
        false
    }

    private fun cancelAlarmOnly(context: Context, alarmId: Int) = try {
        val pendingIntent = reminderPendingIntent(context, alarmId, PendingIntent.FLAG_NO_CREATE)
        if (pendingIntent != null) {
            val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            alarmManager.cancel(pendingIntent)
            pendingIntent.cancel()
        }
        Unit
    } catch (error: RuntimeException) {
        OrbitReminderDiagnostics.failure(context, "cancel_alarm", alarmId, error)
    }

    private fun reminderPendingIntent(
        context: Context,
        alarmId: Int,
        behaviorFlag: Int,
        fireAt: Long? = null,
    ): PendingIntent? {
        val intent = Intent(context, OrbitReminderReceiver::class.java).apply {
            action = "${context.packageName}.REMINDER.$alarmId"
            putExtra(alarmIdExtra, alarmId)
            if (fireAt != null) putExtra(fireAtExtra, fireAt)
        }
        return PendingIntent.getBroadcast(
            context,
            alarmId,
            intent,
            behaviorFlag or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun contentPendingIntent(
        context: Context,
        record: OrbitReminderRecord,
        challenge: Boolean = false,
    ): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            // Do not share an updatable PendingIntent with the next alarm's preview.
            val target = if (challenge) "OPEN_CHALLENGE" else "OPEN_REMINDER"
            action = "${context.packageName}.$target.${record.notificationId}"
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(payloadExtra, if (challenge) """{"action":"strong"}""" else record.payload)
        }
        return PendingIntent.getActivity(
            context,
            record.notificationId,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun pruneExpired(context: Context) {
        val now = System.currentTimeMillis()
        // Querying status must not delete a due alarm before its broadcast arrives.
        OrbitReminderStore.removeWhere(context) { it.fireAtMillis < now - retryRetentionMillis && !deliveryPending(it) }
    }

    private fun isCourseReminder(record: OrbitReminderRecord): Boolean =
        (record.alarmId >= classLeadAlarmBase && record.alarmId < checkInAlarmLimit) ||
            (record.alarmId >= nextDaySummaryAlarmBase &&
                record.alarmId < nextDaySummaryAlarmLimit) || record.alarmId >= 3_000_000
}
