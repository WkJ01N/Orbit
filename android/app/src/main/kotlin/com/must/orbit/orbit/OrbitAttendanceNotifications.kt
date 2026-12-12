package com.must.orbit.orbit

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import org.json.JSONObject

internal object OrbitAttendanceNotifications {
    const val statusId = 2_091_100
    const val alertId = 2_091_101
    const val expiredId = 2_091_102
    const val alertChannel = "orbit_attendance_alert"
    private const val monitorChannel = "orbit_attendance_monitor"
    private const val loginChannel = "orbit_attendance_login"

    private fun manager(context: Context) = context.getSystemService(NotificationManager::class.java)

    @Suppress("DEPRECATION")
    private fun builder(context: Context, id: String, label: String, importance: Int): Notification.Builder {
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            manager(context).createNotificationChannel(NotificationChannel(id, label, importance).apply {
                enableVibration(importance == NotificationManager.IMPORTANCE_HIGH)
                if (importance == NotificationManager.IMPORTANCE_LOW) setSound(null, null)
            })
            Notification.Builder(context, id)
        } else Notification.Builder(context)
        return builder.setSmallIcon(R.mipmap.ic_launcher).setShowWhen(false)
            .setVisibility(Notification.VISIBILITY_PRIVATE).setOnlyAlertOnce(true)
    }

    private fun openOrbit(context: Context) = PendingIntent.getActivity(context, statusId,
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    @Suppress("DEPRECATION")
    fun status(context: Context, labels: JSONObject): Notification =
        builder(context, monitorChannel, labels.getString("monitor"), NotificationManager.IMPORTANCE_LOW)
            .setContentTitle(labels.getString("monitor")).setContentIntent(openOrbit(context))
            .setOngoing(true).setPriority(Notification.PRIORITY_LOW).setSound(null).setVibrate(null)
            .setCategory(Notification.CATEGORY_SERVICE).build()

    fun expired(context: Context, labels: JSONObject) {
        if (!OrbitReminderManager.notificationsAllowed(context, loginChannel)) return
        val text = labels.getString("expired")
        manager(context).notify(expiredId,
            builder(context, loginChannel, "WeMUST", NotificationManager.IMPORTANCE_DEFAULT)
                .setContentTitle("WeMUST").setContentText(text).setStyle(Notification.BigTextStyle().bigText(text))
                .setAutoCancel(true).setContentIntent(openOrbit(context)).build())
    }

    fun post(context: Context, decision: OrbitAttendanceAlertPolicy.Decision, labels: JSONObject, until: Long): Boolean {
        val now = System.currentTimeMillis()
        if (until <= now) return false
        val title = when {
            decision.isSubsequentRollCall -> labels.getString("nth").replace("{n}", decision.number.toString())
            decision.remaining == null -> labels.getString("first")
            else -> labels.getJSONArray("minutes").getString(((decision.remaining - 1) / 60_000).toInt().coerceIn(0, 4))
        }
        // Both the monitor service and foreground observations use this path.
        val strong = decision.level == OrbitAttendanceAlertPolicy.Level.STRONG &&
            !OrbitExamQuietGuard.read(context).conflicts(now)
        val meta = JSONObject().put("attendance", true).put("until", until)
            .put("strong", JSONObject().put("enabled", strong).put("durationSeconds", 30))
        if (strong) meta.put("acknowledgementMode", "openApp")
        val record = OrbitReminderRecord(alertId, alertId, now, title, labels.getString("action"), null,
            "wemust_attendance", labels.getString("channel"), "", false, meta.toString())
        return OrbitReminderManager.postNotification(context, record)
    }

    @Suppress("DEPRECATION")
    fun build(context: Context, record: OrbitReminderRecord, meta: JSONObject): Notification? {
        val remaining = meta.optLong("until") - System.currentTimeMillis()
        if (remaining <= 0) return null
        val intent = Intent(context, OrbitAttendanceOpenActivity::class.java)
            .putExtra("occurrence", record.fireAtMillis)
        val open = PendingIntent.getActivity(context, alertId, intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val builder = builder(context, alertChannel, record.channelName, NotificationManager.IMPORTANCE_HIGH)
            .setContentTitle(record.title).setContentText(record.body).setAutoCancel(true)
            .setCategory(Notification.CATEGORY_REMINDER).setPriority(Notification.PRIORITY_MAX)
            .setContentIntent(open).addAction(R.mipmap.ic_launcher, record.body, open)
        if (Build.VERSION.SDK_INT >= 26) {
            if (manager(context).getNotificationChannel(alertChannel)?.importance == NotificationManager.IMPORTANCE_NONE) return null
            builder.setTimeoutAfter(remaining)
        } else builder.setDefaults(Notification.DEFAULT_SOUND or Notification.DEFAULT_VIBRATE)
        return builder.build()
    }

    fun withdraw(context: Context, occurrence: Long? = null) {
        OrbitDeadlineStrongSession.dismissAttendance(context, occurrence)
        manager(context).cancel(alertId)
    }
}

/** An activity PendingIntent can open the official app directly on Android 12+. */
class OrbitAttendanceOpenActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        runCatching { OrbitAttendanceNotifications.withdraw(this, intent.getLongExtra("occurrence", -1)) }
        if (OrbitWemustLauncher.open(this, fallbackToApp = true) !in setOf("linkLaunched", "appLaunched")) {
            startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP))
        }
        finish()
    }
}
