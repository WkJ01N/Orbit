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

    // Custom rules live at 3_000_000 + reminder_schedule rowid and are rebuilt from
    // the delivery ledger after a reboot; deadlines use 4_000_000 + id and only exist
    // in the persisted store, so they must be re-armed instead of dropped.
    private const val customReminderAlarmBase = 3_000_000
    private const val deadlineReminderAlarmBase = 4_000_000
    private const val maintenanceRequestCode = 2_100_000
    private const val maintenanceIntervalMillis = 6L * 60L * 60L * 1000L
    private const val retryRetentionMillis = 24L * 60L * 60L * 1000L

    private fun deliveryPending(record: OrbitReminderRecord): Boolean =
        org.json.JSONObject(record.metadata).optBoolean("deliveryPending")

    fun schedule(
        context: Context,
        record: OrbitReminderRecord,
        exactPreferred: Boolean,
        allowInexactFallback: Boolean,
    ): OrbitReminderScheduleResult {
        OrbitReminderDiagnostics.event(context, "schedule", record.alarmId)
        if (record.fireAtMillis <= System.currentTimeMillis()) {
            OrbitReminderStore.remove(context, record.alarmId)
            return OrbitReminderScheduleResult(scheduled = false)
        }

        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        OrbitReminderStore.upsert(context, record)
        val result = armAlarm(
            context = context,
            alarmManager = alarmManager,
            record = record,
            exactPreferred = exactPreferred,
            allowInexactFallback = allowInexactFallback,
            emitDiagnostics = true,
        )
        if (!result.scheduled) {
            OrbitReminderStore.remove(context, record.alarmId)
            return result
        }
        OrbitReminderKeepAliveService.reconcile(context)
        return result
    }

    fun scheduleBatch(
        context: Context,
        records: List<OrbitReminderRecord>,
        exactPreferred: Boolean,
        allowInexactFallback: Boolean,
    ): OrbitBatchScheduleResult {
        val now = System.currentTimeMillis()
        val (validRaw, expired) = records.partition { it.fireAtMillis > now }
        var failed = expired.size
        if (expired.isNotEmpty()) {
            OrbitReminderStore.removeBatch(context, expired.map { it.alarmId })
        }
        if (validRaw.isEmpty()) {
            OrbitReminderStore.updateMetadata(context, mapOf(deferredAlarmsMetadataKey to null))
            OrbitReminderKeepAliveService.reconcile(context)
            return OrbitBatchScheduleResult(
                scheduled = 0,
                armed = 0,
                failed = failed,
                usedInexactFallback = false,
                scheduledNotificationIds = emptyList(),
            )
        }
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        if (!allowInexactFallback && (!exactPreferred || !canScheduleExact(alarmManager))) {
            OrbitReminderDiagnostics.event(context, "schedule_batch_rejected", reason = "exact_unavailable")
            OrbitReminderStore.updateMetadata(context, mapOf("schedule_failure" to "schedule_batch:exact_unavailable"))
            return OrbitBatchScheduleResult(
                scheduled = 0,
                armed = 0,
                failed = records.size,
                usedInexactFallback = false,
                scheduledNotificationIds = emptyList(),
            )
        }
        val valid = validRaw.sortedWith(compareBy({ it.fireAtMillis }, { it.alarmId }))
        OrbitReminderStore.upsertBatch(context, valid)

        val toArm = valid.take(maxArmedSystemAlarms)
        val deferred = valid.drop(maxArmedSystemAlarms)
        var armed = 0
        var usedFallback = false
        val failedIds = mutableListOf<Int>()
        val scheduledIds = ArrayList<Int>(valid.size)

        for (record in toArm) {
            val attempt = armAlarm(
                context = context,
                alarmManager = alarmManager,
                record = record,
                exactPreferred = exactPreferred,
                allowInexactFallback = allowInexactFallback,
                emitDiagnostics = false,
            )
            if (attempt.scheduled) {
                armed++
                usedFallback = usedFallback || attempt.usedInexactFallback
                scheduledIds.add(record.notificationId)
            } else {
                failed++
                failedIds.add(record.alarmId)
            }
        }
        for (record in deferred) {
            scheduledIds.add(record.notificationId)
        }
        if (failedIds.isNotEmpty()) {
            OrbitReminderStore.removeBatch(context, failedIds)
        }
        OrbitReminderStore.updateMetadata(
            context,
            mapOf(deferredAlarmsMetadataKey to if (deferred.isNotEmpty()) "1" else null),
        )
        OrbitReminderDiagnostics.event(
            context,
            "schedule_batch",
            reason = "stored=${scheduledIds.size},armed=$armed,failed=$failed",
        )
        ensureMaintenanceAlarm(context)
        OrbitReminderKeepAliveService.reconcile(context)
        return OrbitBatchScheduleResult(
            scheduled = scheduledIds.size,
            armed = armed,
            failed = failed,
            usedInexactFallback = usedFallback,
            scheduledNotificationIds = scheduledIds,
        )
    }

    private fun armAlarm(
        context: Context,
        alarmManager: AlarmManager,
        record: OrbitReminderRecord,
        exactPreferred: Boolean,
        allowInexactFallback: Boolean,
        emitDiagnostics: Boolean,
    ): OrbitReminderScheduleResult {
        cancelAlarmOnly(context, record.alarmId)
        val operation = reminderPendingIntent(
            context,
            record.alarmId,
            PendingIntent.FLAG_UPDATE_CURRENT,
        ) ?: return OrbitReminderScheduleResult(scheduled = false)

        if (exactPreferred && canScheduleExact(alarmManager)) {
            try {
                val showIntent = contentPendingIntent(context, record)
                alarmManager.setAlarmClock(
                    AlarmManager.AlarmClockInfo(record.fireAtMillis, showIntent),
                    operation,
                )
                if (emitDiagnostics) {
                    OrbitReminderDiagnostics.event(context, "schedule_exact", record.alarmId)
                }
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
            if (emitDiagnostics) {
                OrbitReminderDiagnostics.event(context, "schedule_rejected", record.alarmId, "exact_unavailable")
                OrbitReminderStore.updateMetadata(context, mapOf("schedule_failure" to "schedule:exact_unavailable"))
            }
            return OrbitReminderScheduleResult(scheduled = false)
        }

        return try {
            alarmManager.setAndAllowWhileIdle(
                AlarmManager.RTC_WAKEUP,
                record.fireAtMillis,
                operation,
            )
            if (emitDiagnostics) {
                OrbitReminderDiagnostics.event(context, "schedule_inexact", record.alarmId)
            }
            OrbitReminderScheduleResult(
                scheduled = true,
                usedInexactFallback = true,
            )
        } catch (error: RuntimeException) {
            OrbitReminderDiagnostics.failure(context, "schedule_inexact", record.alarmId, error)
            OrbitReminderScheduleResult(scheduled = false)
        }
    }

    fun cancel(context: Context, alarmId: Int) {
        OrbitReminderDiagnostics.event(context, "cancel", alarmId)
        cancelAlarmOnly(context, alarmId)
        OrbitReminderStore.remove(context, alarmId)
        OrbitReminderKeepAliveService.reconcile(context)
    }

    fun cancelCourseReminders(context: Context) {
        OrbitReminderDiagnostics.event(context, "cancel_course_reminders")
        val records = OrbitReminderStore.removeWhere(context, ::isCourseReminder)
        records.forEach { cancelAlarmOnly(context, it.alarmId) }
        OrbitReminderStore.updateMetadata(context, mapOf(deferredAlarmsMetadataKey to null))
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
        if(!notificationsAllowed(context))return null
        if (
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return null
        }

        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(
                    channelId,
                    record.channelName,
                    NotificationManager.IMPORTANCE_HIGH,
                ).apply {
                    description = record.channelDescription
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                },
            )
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }
        val meta = org.json.JSONObject(record.metadata)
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
            .setCategory(Notification.CATEGORY_ALARM)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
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
            val label=meta.optString("stopLabel","Stop")
            val locale=meta.optString("localeTag")
            val english=if(locale.isNotEmpty()) locale.startsWith("en") else label=="Stop"
            val traditional=if(locale.isNotEmpty()) locale.contains("Hant") || locale=="zh" || locale.contains("TW") else label.contains("停") && record.body.contains("課")
            val guide=if(deadline) { if(english) "Strong reminder: open Orbit to stop" else if(traditional) "強提醒：開啟 Orbit 即可關閉" else "强提醒：打开 Orbit 即可关闭" } else if(english) "Strong reminder: open Orbit and finish the task to stop" else if(traditional) "強提醒：點擊開啟 Orbit，完成答題後結束提醒" else "强提醒：点击打开 Orbit，完成答题后结束提醒"
            builder.setContentText("${record.body} · $guide").setStyle(Notification.BigTextStyle().bigText("${record.body}\n$guide"))
            builder.addAction(Notification.Action.Builder(null,if(deadline) meta.optString("acknowledgeLabel","Open Orbit") else if(english) "Open and answer" else if(traditional) "開啟並答題" else "打开并答题",content).build())
            val dismiss=Intent(context,OrbitReminderActionReceiver::class.java).setAction("strong_dismiss")
            dismiss.data=android.net.Uri.parse("orbit://reminder/${record.notificationId}/dismiss")
            builder.setDeleteIntent(PendingIntent.getBroadcast(context,record.notificationId,dismiss,PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        return builder.build()
    }

    fun postNotification(context: Context, record: OrbitReminderRecord): Boolean {
        if (OrbitDeadlineStrongSession.isDeadline(record)) {
            val session = OrbitDeadlineStrongSession.start(context,record)
            if (!OrbitDeadlineStrongSession.active(session)) return true
        }
        val notification = buildNotification(context, record) ?: run {
            OrbitReminderDiagnostics.event(context, "post_blocked", record.alarmId, "notifications_disabled")
            return false
        }
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(record.notificationId, notification)
        OrbitReminderDiagnostics.event(context, "post", record.alarmId)
        if (org.json.JSONObject(record.metadata).optJSONObject("strong")?.optBoolean("enabled") == true)
            return OrbitStrongReminderService.start(context, record)
        return true
    }
    fun notificationsAllowed(context: Context): Boolean {
        if(Build.VERSION.SDK_INT>=33 && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED)return false
        val manager=context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if(!manager.areNotificationsEnabled())return false
        return Build.VERSION.SDK_INT<26 || manager.getNotificationChannel(channelId)?.importance!=NotificationManager.IMPORTANCE_NONE
    }
    fun postNormalFallback(context: Context,record: OrbitReminderRecord): Boolean {
        OrbitReminderDiagnostics.event(context, "strong_fallback", record.alarmId)
        return postNotification(context, fallbackRecord(record))
    }

    private fun fallbackRecord(record: OrbitReminderRecord): OrbitReminderRecord {
        val meta = org.json.JSONObject(record.metadata)
        meta.optJSONObject("strong")?.put("enabled",false)
        meta.put("fallback",true)
        return record.copy(metadata = meta.toString())
    }

    /** The original post may already be committed when the service fails asynchronously. */
    internal fun recoverNormalFallback(context: Context, record: OrbitReminderRecord) {
        try {
            if (postNormalFallback(context, record)) return
        } catch (error: Exception) {
            OrbitReminderDiagnostics.failure(context, "strong_fallback", record.alarmId, error)
        }
        deferDelivery(context, fallbackRecord(record))
    }

    /** Persist before retrying; permission denial waits for maintenance/foreground recovery. */
    internal fun deferDelivery(context: Context, record: OrbitReminderRecord) {
        val now = System.currentTimeMillis()
        val meta = org.json.JSONObject(record.metadata)
        val since = meta.optLong("deliveryPendingSince", now)
        if (now - since > retryRetentionMillis) {
            OrbitReminderStore.remove(context, record.alarmId)
            OrbitReminderDiagnostics.event(context, "retry_expired", record.alarmId)
            return
        }
        val attempt = meta.optInt("deliveryAttempt", 0).coerceIn(0, 4)
        meta.put("deliveryPending", true).put("deliveryPendingSince", since)
            .put("deliveryAttempt", attempt + 1)
        val retry = record.copy(fireAtMillis = now + (60_000L shl attempt), metadata = meta.toString())
        OrbitReminderStore.upsert(context, retry)
        if (notificationsAllowed(context)) {
            if (!schedule(context, retry, true, true).scheduled) OrbitReminderStore.upsert(context, retry)
        }
        OrbitReminderDiagnostics.event(context, "delivery_deferred", record.alarmId)
    }

    fun restorePersistedReminders(context: Context) {
        val now = System.currentTimeMillis()
        val records = OrbitReminderStore.load(context).values.toList()
        val toRemove = mutableListOf<Int>()
        val toUpsert = mutableListOf<OrbitReminderRecord>()
        val candidates = mutableListOf<OrbitReminderRecord>()
        val allowDeliveryRetry = notificationsAllowed(context)

        records.forEach { record ->
            try {
                when {
                    !record.restoreOnReboot -> toRemove.add(record.alarmId)
                    deliveryPending(record) -> {
                        val since = org.json.JSONObject(record.metadata).optLong("deliveryPendingSince", now)
                        if (now - since > retryRetentionMillis) {
                            toRemove.add(record.alarmId)
                        } else if (allowDeliveryRetry) {
                            val retry = record.copy(fireAtMillis = maxOf(now + 1000L, record.fireAtMillis))
                            toUpsert.add(retry)
                            candidates.add(retry)
                        }
                    }
                    record.alarmId >= customReminderAlarmBase &&
                        record.alarmId < deadlineReminderAlarmBase ->
                        toRemove.add(record.alarmId)
                    record.fireAtMillis <= now -> toRemove.add(record.alarmId)
                    else -> {
                        val rebased = rebaseRecord(record)
                        if (rebased.fireAtMillis <= now) {
                            toRemove.add(record.alarmId)
                        } else {
                            if (rebased.fireAtMillis != record.fireAtMillis) toUpsert.add(rebased)
                            candidates.add(rebased)
                        }
                    }
                }
            } catch (error: Exception) {
                OrbitReminderDiagnostics.failure(context, "restore_record", record.alarmId, error)
            }
        }
        toRemove.forEach { cancelAlarmOnly(context, it) }
        OrbitReminderStore.removeBatch(context, toRemove)
        OrbitReminderStore.upsertBatch(context, toUpsert)

        val ordered = candidates.sortedWith(compareBy({ it.fireAtMillis }, { it.alarmId }))
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        ordered.take(maxArmedSystemAlarms).forEach { record ->
            try {
                armAlarm(
                    context = context,
                    alarmManager = alarmManager,
                    record = record,
                    exactPreferred = true,
                    allowInexactFallback = true,
                    emitDiagnostics = false,
                )
            } catch (error: Exception) {
                OrbitReminderDiagnostics.failure(context, "restore_record", record.alarmId, error)
            }
        }
        ordered.drop(maxArmedSystemAlarms).forEach { cancelAlarmOnly(context, it.alarmId) }
        OrbitReminderStore.updateMetadata(
            context,
            mapOf(deferredAlarmsMetadataKey to if (ordered.size > maxArmedSystemAlarms) "1" else null),
        )
        ensureMaintenanceAlarm(context)
        OrbitReminderLedger.replenish(context)
        OrbitReminderKeepAliveService.reconcile(context)
    }

    fun armNextWindowIfNeeded(context: Context) {
        if (OrbitReminderStore.metadata(context)[deferredAlarmsMetadataKey] != "1") return
        val now = System.currentTimeMillis()
        val window = OrbitReminderStore.loadEarliestFuture(context, now, maxArmedSystemAlarms)
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        for (record in window) {
            if (!hasPendingAlarm(context, record.alarmId)) {
                armAlarm(
                    context = context,
                    alarmManager = alarmManager,
                    record = record,
                    exactPreferred = true,
                    allowInexactFallback = true,
                    emitDiagnostics = false,
                )
            }
        }
        if (OrbitReminderStore.countFutureReminders(context, now) <= maxArmedSystemAlarms) {
            OrbitReminderStore.updateMetadata(context, mapOf(deferredAlarmsMetadataKey to null))
        }
    }
    private fun rebaseRecord(record: OrbitReminderRecord): OrbitReminderRecord {
        val time=org.json.JSONObject(record.metadata).optString("fireAt")
        if(time.isEmpty())return record
        val millis=try {java.time.OffsetDateTime.parse(time).toInstant().toEpochMilli()}
            catch(_: Exception){java.time.LocalDateTime.parse(time).atZone(java.time.ZoneId.systemDefault()).toInstant().toEpochMilli()}
        return record.copy(fireAtMillis=millis)
    }

    fun ensureMaintenanceAlarm(context: Context) {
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

    private fun canScheduleExact(alarmManager: AlarmManager): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.S || alarmManager.canScheduleExactAlarms()

    private fun cancelAlarmOnly(context: Context, alarmId: Int) {
        val pendingIntent = reminderPendingIntent(context, alarmId, PendingIntent.FLAG_NO_CREATE)
        if (pendingIntent != null) {
            val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            alarmManager.cancel(pendingIntent)
            pendingIntent.cancel()
        }
    }

    private fun reminderPendingIntent(
        context: Context,
        alarmId: Int,
        behaviorFlag: Int,
    ): PendingIntent? {
        val intent = Intent(context, OrbitReminderReceiver::class.java).apply {
            action = "${context.packageName}.REMINDER.$alarmId"
            putExtra(alarmIdExtra, alarmId)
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
        OrbitReminderStore.removeWhere(context) { it.fireAtMillis <= now && !deliveryPending(it) }
    }

    private fun isCourseReminder(record: OrbitReminderRecord): Boolean =
        (record.alarmId >= classLeadAlarmBase && record.alarmId < checkInAlarmLimit) ||
            (record.alarmId >= nextDaySummaryAlarmBase &&
                record.alarmId < nextDaySummaryAlarmLimit) || record.alarmId >= 3_000_000
}
