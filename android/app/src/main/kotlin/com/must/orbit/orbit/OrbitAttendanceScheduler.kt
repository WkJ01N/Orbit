package com.must.orbit.orbit

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.system.Os
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.KeyStore
import java.security.MessageDigest
import java.time.Instant
import java.time.ZoneId
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONArray
import org.json.JSONObject

private object AttendanceToken {
    private const val alias = "orbit-attendance-token-v1"
    private fun key(): SecretKey {
        val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        return keys.getKey(alias, null) as? SecretKey ?: KeyGenerator.getInstance("AES", "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build())
            generateKey()
        }
    }

    fun encrypt(token: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        return Base64.encodeToString(cipher.iv + cipher.doFinal(token.toByteArray()), Base64.NO_WRAP)
    }

    fun decrypt(value: String): String {
        val bytes = Base64.decode(value, Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, 12))
        return String(cipher.doFinal(bytes, 12, bytes.size - 12), Charsets.UTF_8)
    }
}

/** A single alarm points at the next class boundary. No periodic wakeups between classes. */
internal object OrbitAttendanceScheduler {
    private const val channel = "com.must.orbit.orbit/wemust_attendance"
    class Plan(val revision: String, val end: Long, val token: String, val labels: JSONObject)

    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, channel, io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "configure" -> {
                        val config = JSONObject(call.arguments as Map<*, *>)
                        if (config.optBoolean("attendanceMonitoringEnabled") &&
                            config.optBoolean("backgroundCheckInAlertEnabled") &&
                            config.optString("token").isNotBlank() && !config.isNull("token")) {
                            configure(app, config)
                        } else disable(app, false)
                    }
                    "disable" -> disable(app, false)
                    "clear" -> disable(app, true)
                    "observe" -> {
                        val data = JSONObject(call.arguments as Map<*, *>)
                        observe(app, data.getString("owner"), null, OrbitAttendanceAlertPolicy.record(data),
                            OrbitAttendanceAlertPolicy.History(data.optInt("count"), data.optInt("completed"),
                                data.optBoolean("teacher"), data.optBoolean("zoom")), data.getLong("received"))
                    }
                    else -> { result.notImplemented(); return@setMethodCallHandler }
                }
                result.success(null)
            } catch (_: Exception) {
                result.error("attendance", "Unable to update attendance monitoring", null)
            }
        }
    }

    // The activity and the independent monitor process share an atomic, non-backed-up file.
    // The plan lock serializes updates with alarm/notification delivery, never with network I/O.
    private fun file(c: Context) = File(c.noBackupFilesDir, "orbit-attendance.json")
    private fun pending(c: Context) = File(c.noBackupFilesDir, "orbit-attendance.tmp")
    private fun read(c: Context): JSONObject = try {
        JSONObject(file(c).readText())
    } catch (_: java.io.FileNotFoundException) { JSONObject() }
    private fun save(c: Context, state: JSONObject) {
        val target = file(c)
        val tmp = pending(c)
        try {
            tmp.outputStream().use {
                it.write(state.toString().toByteArray())
                it.fd.sync()
            }
            // A failed commit must be observable before publishing a notification.
            if (Build.VERSION.SDK_INT >= 26) {
                Files.move(tmp.toPath(), target.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
            } else Os.rename(tmp.path, target.path)
        } finally {
            tmp.delete()
        }
    }

    private fun configure(c: Context, config: JSONObject) = OrbitReminderStore.withPlanLock(c) {
        val previous = read(c)
        val owner = config.getString("owner")
        val state = if (owner == previous.optString("owner")) previous else {
            withdraw(c, previous)
            JSONObject().put("owner", owner)
        }
        val token = config.getString("token")
        require(token.isNotBlank() && owner.isNotBlank())
        val fingerprint = Base64.encodeToString(MessageDigest.getInstance("SHA-256").digest(token.toByteArray()), Base64.NO_WRAP)
        if (state.optString("expired") != fingerprint) {
            state.remove("expired")
            c.getSystemService(NotificationManager::class.java).cancel(OrbitAttendanceNotifications.expiredId)
            state.put("token", AttendanceToken.encrypt(token)).put("fingerprint", fingerprint)
        }
        state.put("revision", UUID.randomUUID().toString()).put("zone", ZoneId.systemDefault().id)
            .put("windows", config.getJSONArray("windows")).put("labels", config.getJSONObject("labels"))
            .put("firstStrong", config.optBoolean("strongAlertFirstCheckIn"))
            .put("laterStrong", config.optBoolean("strongAlertSubsequentCheckIn"))
        save(c, state)
        reconcile(c, state)
    }

    internal fun disable(c: Context, logout: Boolean) = OrbitReminderStore.withPlanLock(c) {
        val old = if (logout) JSONObject() else read(c)
        val kept = JSONObject().put("owner", old.opt("owner")).put("ledger", old.opt("ledger"))
            .put("expired", old.opt("expired"))
        if (logout) {
            pending(c).delete()
            if (file(c).exists() && !file(c).delete()) save(c, kept)
        } else save(c, kept)
        cancelAlarm(c)
        c.stopService(Intent(c, OrbitAttendanceMonitorService::class.java))
        OrbitAttendanceNotifications.withdraw(c)
        c.getSystemService(NotificationManager::class.java).cancel(OrbitAttendanceNotifications.expiredId)
    }

    private fun alarm(c: Context): PendingIntent = PendingIntent.getBroadcast(c, 0,
        Intent(c, OrbitAttendanceReceiver::class.java).setAction("com.must.orbit.ATTENDANCE_BOUNDARY"),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    private fun cancelAlarm(c: Context) = c.getSystemService(AlarmManager::class.java).cancel(alarm(c))

    // Keep local wall times when a device changes time zone while Flutter is gone.
    internal fun nextWindow(state: JSONObject, now: Long): Pair<Long, Long>? {
        val windows = state.optJSONArray("windows") ?: return null
        val current = ZoneId.systemDefault()
        val zone = ZoneId.of(state.optString("zone", current.id))
        fun local(ms: Long) = if (zone == current) ms else Instant.ofEpochMilli(ms)
            .atZone(zone).withZoneSameLocal(current).toInstant().toEpochMilli()
        for (i in 0 until windows.length()) {
            val row = windows.getJSONObject(i)
            val end = local(row.getLong("end"))
            if (end > now) return local(row.getLong("start")) to end
        }
        return null
    }

    fun restore(c: Context) = OrbitReminderStore.withPlanLock(c) { reconcile(c, read(c)) }

    private fun reconcile(c: Context, state: JSONObject) {
        val now = System.currentTimeMillis()
        val next = nextWindow(state, now)?.takeIf { state.has("token") }
        val active = next != null && next.first <= now
        val service = Intent(c, OrbitAttendanceMonitorService::class.java)
        if (!active) {
            c.stopService(service)
            if (withdraw(c, state)) save(c, state)
        }
        if (next == null) {
            cancelAlarm(c)
            if (state.remove("token") != null) save(c, state)
            return
        }
        val at = if (active) next.second else next.first
        val alarms = c.getSystemService(AlarmManager::class.java)
        try {
            alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, alarm(c))
        } catch (_: SecurityException) {
            alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, alarm(c))
        }
        if (active) {
            try {
                if (Build.VERSION.SDK_INT >= 26) c.startForegroundService(service) else c.startService(service)
            } catch (_: IllegalStateException) {
                // Background start was restricted. The next foreground sync can re-arm it.
            }
        }
    }

    fun plan(c: Context): Plan? = OrbitReminderStore.withPlanLock(c) {
        val state = read(c)
        val now = System.currentTimeMillis()
        val next = nextWindow(state, now) ?: return@withPlanLock null
        if (next.first > now || !state.has("token")) return@withPlanLock null
        Plan(state.getString("revision"), next.second, AttendanceToken.decrypt(state.getString("token")),
            state.getJSONObject("labels"))
    }

    fun expired(c: Context, plan: Plan) = OrbitReminderStore.withPlanLock(c) {
        val state = read(c)
        if (state.optString("revision") != plan.revision || !state.has("token")) return@withPlanLock
        state.remove("token")
        state.put("expired", state.remove("fingerprint"))
        withdraw(c, state)
        save(c, state)
        cancelAlarm(c)
        c.stopService(Intent(c, OrbitAttendanceMonitorService::class.java))
        OrbitAttendanceNotifications.expired(c, plan.labels)
    }

    private fun withdraw(c: Context, state: JSONObject): Boolean {
        if (state.remove("visible") == null) return false
        OrbitAttendanceNotifications.withdraw(c)
        return true
    }

    fun observe(c: Context, owner: String?, revision: String?, record: OrbitAttendanceAlertPolicy.Record,
                history: OrbitAttendanceAlertPolicy.History, received: Long) = OrbitReminderStore.withPlanLock(c) {
        val state = read(c)
        val now = System.currentTimeMillis()
        val window = nextWindow(state, now) ?: return@withPlanLock
        if (window.first > now || !state.has("token") || received < window.first ||
            (revision != null && revision != state.optString("revision")) ||
            (owner != null && owner != state.optString("owner")) ||
            state.optLong("lastSample") in (received + 1)..now) return@withPlanLock
        val serverNow = if (record.serverTime > 0) record.serverTime + (now - received) else now
        if (!record.pending(serverNow) || state.optString("visible") != record.key) {
            if (withdraw(c, state)) {
                state.put("lastSample", received)
                save(c, state)
            }
        }
        if (!record.pending(serverNow) && !record.completed(serverNow)) return@withPlanLock
        val data = state.optJSONObject("ledger") ?: JSONObject().also { state.put("ledger", it) }
        val before = data.toString()
        val decision = OrbitAttendanceAlertPolicy.Ledger(data).evaluate(record, history,
            OrbitAttendanceAlertPolicy.Options(state.optBoolean("firstStrong"), state.optBoolean("laterStrong")), serverNow)
        if (before == data.toString()) return@withPlanLock
        state.put("lastSample", received)
        val due = decision.level != OrbitAttendanceAlertPolicy.Level.NONE
        if (due) state.put("visible", record.key)
        save(c, state)
        if (due) {
            val until = minOf(window.second, decision.remaining?.let { now + it } ?: window.second)
            if (!OrbitAttendanceNotifications.post(c, decision, state.getJSONObject("labels"), until)) {
                state.remove("visible")
                save(c, state.put("ledger", JSONObject(before)))
            }
        }
    }
}

class OrbitAttendanceReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val pending = goAsync()
        Thread {
            try { runCatching { OrbitAttendanceScheduler.restore(context.applicationContext) } }
            finally { pending.finish() }
        }.start()
    }
}
