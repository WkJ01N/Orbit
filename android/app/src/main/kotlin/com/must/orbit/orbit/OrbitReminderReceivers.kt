package com.must.orbit.orbit

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.PowerManager
import java.util.concurrent.Executors
import org.json.JSONObject

class OrbitReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val alarmId = intent.getIntExtra(OrbitReminderManager.alarmIdExtra, -1)
        if (alarmId < 0) return
        runReminderTask(context, "receive") {
            OrbitReminderStore.withPlanLock(context) { receive(context, intent, alarmId) }
        }
    }

    private fun receive(context: Context, intent: Intent, alarmId: Int) {
        val record = OrbitReminderStore.get(context, alarmId) ?: return
        // A queued broadcast can outlive cancellation, ID reuse or a clock rollback.
        val expected = intent.getLongExtra(OrbitReminderManager.fireAtExtra, -1L)
        if (expected != -1L && expected != record.fireAtMillis) return
        val meta = JSONObject(record.metadata)
        val now = System.currentTimeMillis()
        val original = OrbitReminderManager.originalTime(record, meta)
        val expired = when {
            !meta.isNull("deadlineId") && !meta.isNull("leadMinutes") ->
                now >= record.originalFireAtMillis() + meta.getLong("leadMinutes") * 60_000L &&
                    !OrbitReminderLedger.awaitingDeadlineReceipt(context, record, meta)
            OrbitReminderManager.courseExpired(record, meta, now, original) -> true
            else -> now - record.fireAtMillis > 86_400_000L
        }
        if (!expired && meta.optBoolean("deliveryPending") && !meta.optBoolean("fallback") &&
            !meta.optBoolean("receiptOnly") && original != null && original > now) {
            OrbitReminderManager.resetRetry(meta)
            OrbitReminderManager.schedule(context, record.copy(fireAtMillis = original, metadata = meta.toString()), true, true)
            return
        }
        if (!expired && (expected != -1L || intent.action != null) && record.fireAtMillis > now) {
            OrbitReminderManager.schedule(context, record, true, true)
            return
        }
        val result = if (expired) OrbitReminderDeliveryResult.SKIPPED else try {
            OrbitReminderLedger.deliver(context, record) {
                OrbitReminderManager.postNotification(context, record)
            }
        } catch (error: Exception) {
            OrbitReminderDiagnostics.failure(context, "delivery", alarmId, error)
            OrbitReminderDeliveryResult.RETRY
        }
        if (result == OrbitReminderDeliveryResult.RETRY) {
            OrbitReminderManager.deferDelivery(context, record)
            return
        }
        OrbitReminderStore.remove(context, alarmId)
        try {
            val rule = meta.optString("ruleId")
            if (rule.isNotEmpty() && rule != "null") {
                OrbitReminderLedger.replenish(context, rule, meta.getString("sessionId"))
            }
        } finally {
            OrbitReminderManager.armNextWindowIfNeeded(context)
            OrbitReminderKeepAliveService.reconcile(context)
        }
    }
}

class OrbitReminderActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == "ack") {
            val rule = intent.getStringExtra("rule") ?: return
            val session = intent.getStringExtra("session") ?: return
            runReminderTask(context, "ack") { acknowledge(context, rule, session) }
            return
        }
        OrbitReminderProcess.beginTask(context)
        OrbitReminderDiagnostics.event("action", reason = intent.action)
        try {
            if (intent.action == OrbitReminderKeepAliveService.disableAction) {
                OrbitReminderKeepAliveService.setEnabled(context, false)
            } else if(intent.action=="strong_dismiss") {
                val pending=goAsync()
                OrbitReminderProcess.lifecycle.beginTask()
                android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                    try {
                        for(s in OrbitDeadlineStrongSession.states(context).filter(OrbitDeadlineStrongSession::active)) {
                            val record=OrbitExamQuietGuard.read(context).guard(OrbitReminderRecord.fromJson(s.getJSONObject("record")))
                            OrbitReminderManager.buildNotification(context,record)?.let { (context.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager).notify(record.notificationId,it) }
                        }
                        val state=OrbitStrongSession.state(context)
                        if(OrbitStrongSession.isActive(state)) {
                            val records=state!!.getJSONArray("records")
                            for(i in 0 until records.length()) {
                                val record=OrbitExamQuietGuard.read(context).guard(OrbitReminderRecord.fromJson(records.getJSONObject(i)))
                                OrbitReminderManager.buildNotification(context,record)?.let { (context.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager).notify(record.notificationId,it) }
                            }
                        }
                    } catch(error: Exception) {
                        OrbitReminderDiagnostics.failure(context,"strong_repost",error=error)
                    } finally {
                        try { pending?.finish() } finally { OrbitReminderProcess.lifecycle.endTask() }
                    }
                },2000)
            } else if(intent.action=="stop") { /* Old notification: open the confirmation instead. */ OrbitStrongSession.open(context) }
        } catch (error: Exception) {
            OrbitReminderDiagnostics.failure(context, "action", error = error)
        } finally { OrbitReminderProcess.lifecycle.endTask() }
    }

    private fun acknowledge(context: Context, rule: String, session: String) {
        val active = OrbitStrongSession.state(context)
        val records = active?.optJSONArray("records")
        val strong = OrbitStrongSession.isActive(active) && records != null && (0 until records.length()).any {
            val record = records.optJSONObject(it) ?: return@any false
            val meta = runCatching { JSONObject(record.optString("metadata", "{}")) }.getOrNull()
            meta?.optString("ruleId") == rule && meta.optString("sessionId") == session
        }
        if (strong) {
            OrbitStrongSession.open(context)
            context.startActivity(Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP))
        } else {
            OrbitReminderLedger.acknowledge(context, rule, session)
            OrbitStrongReminderService.acknowledge(context, rule, session)
        }
    }
}

// Plan operations already serialize. A burst of simultaneous alarms should
// not spawn hundreds of threads waiting on the same process/file lock.
private val reminderWorker = Executors.newSingleThreadExecutor()

/** Keep blocking file locks, SQLite waits and AlarmManager IPC off the main looper. */
private fun BroadcastReceiver.runReminderTask(context: Context, stage: String, action: () -> Unit) {
    OrbitReminderProcess.beginTask(context)
    val pending = goAsync()
    // AlarmManager only guarantees CPU time until onReceive returns.
    val wake = if (pending == null) null else try {
        val power = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Orbit:ReminderBroadcast").apply {
            acquire(9_000L)
        }
    } catch (_: RuntimeException) {
        null
    }
    val task = Runnable {
        try {
            OrbitReminderDiagnostics.event(stage)
            action()
        } catch (error: Exception) {
            OrbitReminderDiagnostics.failure(context, stage, error = error)
        } finally {
            runCatching { if (wake?.isHeld == true) wake.release() }
            try { pending?.finish() } finally { OrbitReminderProcess.lifecycle.endTask() }
        }
    }
    // A directly invoked receiver has no asynchronous broadcast to finish.
    if (pending == null) return task.run()
    try {
        reminderWorker.execute(task)
    } catch (_: RuntimeException) {
        task.run()
    }
}

private fun BroadcastReceiver.restoreAsync(context: Context, stage: String) = runReminderTask(context, stage) {
    OrbitReminderManager.restorePersistedReminders(context)
}

class OrbitReminderRestoreReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = restoreAsync(context, "restore")
}

class OrbitReminderMaintenanceReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = restoreAsync(context, "maintenance")
}
