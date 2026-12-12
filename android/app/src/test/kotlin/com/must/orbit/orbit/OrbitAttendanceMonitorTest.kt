package com.must.orbit.orbit

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [32])
@LooperMode(LooperMode.Mode.PAUSED)
class OrbitAttendanceMonitorTest {
    private lateinit var app: Context
    private val file get() = File(app.noBackupFilesDir, "orbit-attendance.json")
    private val manager get() = app.getSystemService(NotificationManager::class.java)
    private val now get() = System.currentTimeMillis()
    private fun posted(id: Int) = manager.activeNotifications.firstOrNull { it.id == id }?.notification
    private val labels get() = JSONObject().put("first", "First").put("channel", "Alerts")
        .put("monitor", "In class").put("nth", "Call {n}").put("expired", "Refresh login")
        .put("minutes", JSONArray(listOf("1", "2", "3", "4", "5"))).put("action", "Check in")

    @Before fun setUp() {
        app = ApplicationProvider.getApplicationContext()
        app.deleteDatabase("orbit_native_reminders.db")
        manager.cancelAll()
        seed()
    }
    @After fun tearDown() {
        OrbitAttendanceScheduler.disable(app, true)
        app.deleteDatabase("orbit_native_reminders.db")
    }

    // Exercise the production lock, persistent ledger, notification manager and
    // alarm receiver state. No network call or AndroidKeyStore emulator required.
    private fun seed(start: Long = now - 1000, end: Long = now + 600_000, strong: Boolean = false) {
        file.writeText(JSONObject().put("owner", "opaque").put("token", "test-ciphertext")
            .put("fingerprint", "digest").put("revision", "one").put("labels", labels)
            .put("firstStrong", strong)
            .put("windows", JSONArray().put(JSONObject().put("start", start).put("end", end))).toString())
    }

    private fun sample(id: String, status: String = "NOT", remaining: Long = 180_000) {
        OrbitAttendanceScheduler.observe(app, null, "one",
            OrbitAttendanceAlertPolicy.Record(id, 7, status, true, now, now + remaining),
            OrbitAttendanceAlertPolicy.History(), now)
    }

    @Test fun examGuardLeavesOnlyAnOrdinaryAttendanceNotification() {
        seed(strong = true)
        OrbitReminderStore.replaceExamWindows(app, """[{"startAtMillis":${now + 60000},"endAtMillis":${now + 600000}}]""")
        sample("during")
        assertNotNull(posted(OrbitAttendanceNotifications.alertId))
        assertFalse(OrbitDeadlineStrongSession.anyActive(app))
        assertNull(shadowOf(app as android.app.Application).nextStartedService)
    }

    @Test fun silentMonitorAndHighPriorityNotificationAreIndependent() {
        val status = OrbitAttendanceNotifications.status(app, labels)
        val silent = manager.getNotificationChannel(status.channelId)
        assertEquals(NotificationManager.IMPORTANCE_LOW, silent.importance)
        assertNull(silent.sound)
        assertFalse(silent.shouldVibrate())
        sample("a", remaining = 360_000)
        assertNull(posted(OrbitAttendanceNotifications.alertId))
        sample("a", remaining = 300_000)
        val alert = posted(OrbitAttendanceNotifications.alertId)!!
        val channel = manager.getNotificationChannel(alert.channelId)
        assertEquals(NotificationManager.IMPORTANCE_HIGH, channel.importance)
        assertTrue(channel.shouldVibrate())
        assertEquals(1, alert.actions.size)
        assertTrue(shadowOf(alert.contentIntent).isActivity)
        sample("a", "SIGNED")
        assertNull(posted(OrbitAttendanceNotifications.alertId))
        sample("a")
        assertNull(posted(OrbitAttendanceNotifications.alertId))
        sample("b", remaining = 550_000)
        assertEquals("Call 2", posted(OrbitAttendanceNotifications.alertId)!!.extras.getString(Notification.EXTRA_TITLE))
        sample("b", "RESIGN")
        assertNull(posted(OrbitAttendanceNotifications.alertId))
    }

    @Test fun strongCheckInOpensWithoutCourseChallengeOrDeadlineReceipts() {
        seed(strong = true)
        sample("a")
        assertTrue(OrbitDeadlineStrongSession.anyActive(app))
        assertFalse(OrbitStrongSession.isActive(OrbitStrongSession.state(app)))
        OrbitDeadlineStrongSession.reconcile(app, emptySet())
        assertTrue(OrbitDeadlineStrongSession.anyActive(app))
        val events = OrbitDeadlineStrongSession.open(app).getJSONArray("events")
        assertEquals(0, events.length())
        assertFalse(OrbitDeadlineStrongSession.anyActive(app))
        assertNull(posted(OrbitAttendanceNotifications.alertId))
    }

    @Test fun goingToCheckInSilencesThePlayerAndKeepsTheSameIdAcknowledged() {
        seed(strong = true)
        sample("a")
        assertTrue(OrbitDeadlineStrongSession.anyActive(app))
        OrbitAttendanceNotifications.withdraw(app)
        assertFalse(OrbitDeadlineStrongSession.anyActive(app))
        sample("a")
        assertNull(posted(OrbitAttendanceNotifications.alertId))
        assertFalse(OrbitDeadlineStrongSession.anyActive(app))
    }

    @Test fun tokenExpiryRemovesAccessAndSuspendsPollingWithoutRepeatingPrompt() {
        val plan = OrbitAttendanceScheduler.Plan("one", now + 600_000, "fake", labels)
        sample("a")
        OrbitAttendanceScheduler.expired(app, plan)
        val data = JSONObject(file.readText())
        assertFalse(data.has("token"))
        assertEquals("digest", data.getString("expired"))
        assertNull(OrbitAttendanceScheduler.plan(app))
        assertNull(posted(OrbitAttendanceNotifications.alertId))
        assertNotNull(posted(OrbitAttendanceNotifications.expiredId))
        manager.cancel(OrbitAttendanceNotifications.expiredId)
        OrbitAttendanceScheduler.expired(app, plan)
        assertNull(posted(OrbitAttendanceNotifications.expiredId))
        OrbitAttendanceScheduler.disable(app, true)
        assertFalse(file.exists())
    }

    @Test fun restoreArmsOnlyTheNextBoundaryAndDisablingRemovesTokenAndAlarm() {
        val start = now + 120_000
        seed(start = start)
        OrbitAttendanceScheduler.restore(app)
        val alarms = shadowOf(app.getSystemService(AlarmManager::class.java))
        assertEquals(start, alarms.scheduledAlarms.single().triggerAtMs)
        assertNull(OrbitAttendanceScheduler.plan(app))
        sample("a")
        assertNull(posted(OrbitAttendanceNotifications.alertId))
        OrbitAttendanceScheduler.disable(app, false)
        assertNull(alarms.nextScheduledAlarm)
        assertFalse(JSONObject(file.readText()).has("token"))
        seed(start = now - 300_000, end = now)
        OrbitAttendanceScheduler.restore(app)
        assertNull(alarms.nextScheduledAlarm)
        assertNull(OrbitAttendanceScheduler.plan(app))
    }
}
