package com.must.orbit.orbit

import android.Manifest
import android.app.Application
import android.app.ForegroundServiceStartNotAllowedException
import android.app.Notification
import android.app.NotificationManager
import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.os.Build
import android.os.Looper
import androidx.test.core.app.ApplicationProvider
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode
import org.robolectric.shadows.ShadowPowerManager
import java.time.Duration

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [32])
@LooperMode(LooperMode.Mode.PAUSED)
class OrbitReminderServiceReliabilityTest {
    private lateinit var app: Application
    private lateinit var notifications: NotificationManager

    @Before fun setUp() {
        app = ApplicationProvider.getApplicationContext()
        app.deleteDatabase("orbit_native_reminders.db")
        app.getSharedPreferences("orbit_native_reminders", Context.MODE_PRIVATE).edit().clear().commit()
        notifications = app.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 33) shadowOf(app).grantPermissions(Manifest.permission.POST_NOTIFICATIONS)
        shadowOf(notifications).setNotificationsEnabled(true)
    }

    @After fun tearDown() {
        app.deleteDatabase("orbit_native_reminders.db")
    }

    private fun reminder(id: Int, at: Long = System.currentTimeMillis()): OrbitReminderRecord {
        val metadata = JSONObject().put("strong", JSONObject()
            .put("enabled", true).put("durationSeconds", 30)
            .put("soundEnabled", false).put("vibrationEnabled", false))
        if (id >= 4_000_000) {
            metadata.put("acknowledgementMode", "openApp").put("deadlineId", "d$id").put("leadMinutes", 60)
        }
        return OrbitReminderRecord(id, id, at, "Title", "Body", null, "item-$id",
            "Orbit", "Orbit", true, metadata.toString())
    }

    private fun command(record: OrbitReminderRecord) = Intent(app, OrbitStrongReminderService::class.java)
        .putExtra("record", record.toJson().toString())

    private fun exams(start: Long, end: Long) {
        OrbitReminderStore.replaceExamWindows(app, """[{"startAtMillis":$start,"endAtMillis":$end}]""")
    }

    @Test fun examGuardUsesClosedIntervalsAndCoversRetriesAndOldPlans() {
        val now = System.currentTimeMillis()
        exams(now + 120_000, now + 600_000)
        val guard = OrbitExamQuietGuard.read(app)
        assertTrue(guard.conflicts(now, 30))
        assertFalse(guard.conflicts(now - 1, 30))
        assertTrue(guard.conflicts(now + 600_000))
        assertFalse(guard.conflicts(now + 600_001))
        assertTrue(guard.blocks(reminder(7, now - 600_000), now))
        val deadline = reminder(4_000_001)
        val safe = guard.guard(deadline, now)
        assertFalse(JSONObject(safe.metadata).getJSONObject("strong").getBoolean("enabled"))
        assertFalse(OrbitDeadlineStrongSession.isDeadline(safe))
        assertEquals(deadline.fireAtMillis, safe.fireAtMillis)
        val test = reminder(2_000_003).copy(payload = "test_strong_reminder")
        assertSame(test, guard.guard(test, now))
        OrbitReminderStore.replaceExamWindows(app, "[]")
        assertFalse(OrbitExamQuietGuard.read(app).blocks(deadline, now))
    }

    @Test fun examGuardDowngradesBeforePostingWithoutStartingAChallenge() {
        val now = System.currentTimeMillis()
        exams(now - 1000, now + 300_000)
        for (id in listOf(10, 3_000_001, 4_000_001)) {
            assertTrue(OrbitReminderManager.postNotification(app, reminder(id)))
            val notice = shadowOf(notifications).getNotification(id)
            assertEquals(Notification.CATEGORY_REMINDER, notice.category)
            assertNull(notice.group)
        }
        assertFalse(OrbitDeadlineStrongSession.anyActive(app))
        assertFalse(OrbitStrongSession.isActive(OrbitStrongSession.state(app)))
        assertNull(shadowOf(app).nextStartedService)
    }

    @Test fun newExamStopsBothRunningSessionsAndClearingWindowsNeverRestartsThem() {
        val controller = Robolectric.buildService(OrbitStrongReminderService::class.java).create()
        try {
            val service = controller.get()
            service.onStartCommand(command(reminder(21)), 0, 1)
            service.onStartCommand(command(reminder(4_000_001)), 0, 2)
            assertTrue(OrbitStrongSession.isActive(OrbitStrongSession.state(app)))
            assertTrue(OrbitDeadlineStrongSession.anyActive(app))
            val now = System.currentTimeMillis()
            exams(now, now + 300_000)
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(300))
            assertEquals("cancelled", OrbitStrongSession.state(app)!!.getString("phase"))
            assertEquals("cancelled", OrbitDeadlineStrongSession.states(app).single().getString("phase"))
            OrbitReminderStore.replaceExamWindows(app, "[]")
            assertEquals(Service.START_NOT_STICKY, service.onStartCommand(null, 0, 3))
        } finally {
            controller.destroy()
        }
        for (id in listOf(21, 4_000_001)) {
            assertEquals(Notification.CATEGORY_REMINDER, shadowOf(notifications).getNotification(id).category)
        }
    }

    @Test fun courseGuideAndDeadlineActionUseTheSameLocaleAsTheWidget() {
        fun notice(id: Int, tag: String?, body: String = "Body", stop: String = "Stop"): Notification {
            val record = reminder(id)
            val meta = JSONObject(record.metadata).put("localeTag", tag).put("stopLabel", stop)
            return OrbitReminderManager.buildNotification(app, record.copy(body = body, metadata = meta.toString()))!!
        }
        for (tag in listOf("zh", "zh_CN", "zh-SG", "ZH-HANS-TW")) {
            val course = notice(17, tag)
            assertTrue(course.extras.getCharSequence(Notification.EXTRA_TEXT).toString().startsWith("Body（强提醒"))
            assertEquals("打开并答题", course.actions.single().title)
            assertEquals("打开 Orbit", notice(4_000_001, tag).actions.single().title)
        }
        for (tag in listOf("zh_HK", "zh-MO", "zh-TW", "zh_Hant_CN")) {
            val course = notice(17, tag)
            assertTrue(course.extras.getCharSequence(Notification.EXTRA_BIG_TEXT).toString().startsWith("Body\n強提醒"))
            assertEquals("開啟並答題", course.actions.single().title)
            assertEquals("開啟 Orbit", notice(4_000_001, tag).actions.single().title)
        }
        assertEquals("Open and answer", notice(17, null).actions.single().title)
        assertEquals("開啟並答題", notice(17, null, "課程", "停止").actions.single().title)
        assertEquals("打开并答题", notice(17, null, "课程", "停止").actions.single().title)
    }

    @Test fun expiredDeadlineTitlesUseTheOriginalReminderLocale() {
        val controller = Robolectric.buildService(OrbitStrongReminderService::class.java).create()
        val tags = listOf("zh", "zh-Hant-CN", null)
        try {
            tags.forEachIndexed { index, tag ->
                val record = reminder(4_000_001 + index)
                val meta = JSONObject(record.metadata).put("localeTag", tag)
                controller.get().onStartCommand(command(record.copy(metadata = meta.toString())), 0, index + 1)
            }
            OrbitReminderStore.mutateJsonState(app, "deadline_strong_sessions") { state ->
                val sessions = state!!.getJSONArray("sessions")
                for (i in 0 until sessions.length()) sessions.getJSONObject(i).put("expiresAt", System.currentTimeMillis() - 1)
                state
            }
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(1))
        } finally {
            controller.destroy()
        }
        listOf("Title（未确认）", "Title（未確認）", "Title (Not confirmed)").forEachIndexed { index, expected ->
            val notice = shadowOf(notifications).getNotification(4_000_001 + index)
            assertEquals(expected, notice.extras.getCharSequence(Notification.EXTRA_TITLE))
        }
    }

    @Test fun malformedSessionAndReceiptDoNotBlockOtherDeadlineConfirmations() {
        val first = reminder(4_000_001)
        val second = reminder(4_000_002)
        OrbitDeadlineStrongSession.start(app, first)
        OrbitDeadlineStrongSession.open(app, refreshPlayer = false)
        val healthy = OrbitDeadlineStrongSession.start(app, second)
        val broken = JSONObject(healthy.toString()).put("id", "broken")
        broken.getJSONObject("record").put("metadata", "{")
        OrbitReminderStore.mutateJsonState(app, "deadline_strong_sessions") { state ->
            state!!.getJSONArray("sessions").put(JSONObject.NULL).put(broken)
            state.getJSONArray("events").put("broken").put(JSONObject())
            state
        }
        val live = OrbitDeadlineStrongSession.states(app).single(OrbitDeadlineStrongSession::active)
        assertEquals(healthy.getString("id"), live.getString("id"))
        assertEquals(healthy.getLong("expiresAt"), live.getLong("expiresAt"))
        val events = OrbitDeadlineStrongSession.open(app, refreshPlayer = false).getJSONArray("events")
        assertEquals(2, events.length())
        assertEquals("d4000001", events.getJSONObject(0).getString("deadlineId"))
        assertEquals("d4000002", events.getJSONObject(1).getString("deadlineId"))
        assertFalse(OrbitDeadlineStrongSession.anyActive(app))
    }

    @Config(sdk = [32, 35])
    @Test fun guardPromotionDeniedInGuardProcessKeepsFutureScheduleAndUserPreference() {
        val future = reminder(17, System.currentTimeMillis() + 60_000)
        OrbitReminderStore.upsert(app, future)
        OrbitReminderStore.updateMetadata(app, mapOf("enhanced_reminder_mode" to "true"))
        val controller = Robolectric.buildService(OrbitReminderKeepAliveService::class.java)
        val service = controller.get()
        shadowOf(service).setThrowInStartForeground(ForegroundServiceStartNotAllowedException("denied"))
        controller.create()
        try {
            assertEquals(Service.START_NOT_STICKY, service.onStartCommand(null, 0, 9))
            assertEquals(9, shadowOf(service).stopSelfResultId)
            assertTrue(OrbitReminderKeepAliveService.isEnabled(app))
            assertEquals(future, OrbitReminderStore.get(app, future.alarmId))
        } finally {
            controller.destroy()
        }
    }

    @Config(sdk = [32, 35])
    @Test fun deadlineStartRejectedDoesNotLeaveAnInvisiblePlayerForNextCourse() {
        val rejected = object : ContextWrapper(app) {
            override fun startForegroundService(service: Intent): ComponentName? =
                throw ForegroundServiceStartNotAllowedException("denied")
        }
        val deadline = reminder(4_000_001)
        assertTrue(OrbitReminderManager.postNotification(rejected, deadline))
        val fallback = shadowOf(notifications).getNotification(deadline.notificationId)
        assertNotNull(fallback)
        assertNull(fallback.group)
        assertFalse(OrbitDeadlineStrongSession.anyActive(app))
    }

    @Test fun malformedLaterStartDoesNotStopAnExistingChallenge() {
        val controller = Robolectric.buildService(OrbitStrongReminderService::class.java).create()
        val service = controller.get()
        try {
            service.onStartCommand(command(reminder(17)), 0, 1)
            val expiry = OrbitStrongSession.state(app)!!.getLong("expiresAt")
            service.onStartCommand(Intent().putExtra("record", "{"), 0, 2)
            assertFalse(shadowOf(service).isStoppedBySelf)
            assertTrue(OrbitStrongReminderService.active)
            assertEquals(expiry, OrbitStrongSession.state(app)!!.getLong("expiresAt"))
        } finally {
            controller.destroy()
        }
    }

    @Test fun delayedOpenRefreshesTheCurrentChallengeWithoutDeliveringAnOldCourse() {
        val first = reminder(17)
        val next = reminder(18)
        OrbitStrongSession.start(app, first)
        val opened = OrbitStrongSession.open(app)!!
        val controller = Robolectric.buildService(OrbitStrongReminderService::class.java).create()
        val service = controller.get()
        try {
            assertTrue(OrbitStrongReminderService.start(app, first, opened = true))
            service.onStartCommand(shadowOf(app).nextStartedService, 0, 1)
            assertTrue(OrbitStrongReminderService.active)
            assertEquals(first.notificationId, shadowOf(service).lastForegroundNotificationId)
            assertEquals(opened.getLong("prepareDeadline"), OrbitStrongSession.state(app)!!.getLong("prepareDeadline"))

            assertTrue(OrbitStrongReminderService.start(app, first, opened = true))
            val delayed = checkNotNull(shadowOf(app).nextStartedService)
            OrbitStrongSession.emergency(app)
            service.onStartCommand(command(next), 0, 2)
            service.onStartCommand(delayed, 0, 3)
            val records = OrbitStrongSession.state(app)!!.getJSONArray("records")
            assertEquals(1, records.length())
            assertEquals(next.alarmId, records.getJSONObject(0).getInt("alarmId"))
            assertEquals(next.notificationId, shadowOf(service).lastForegroundNotificationId)
        } finally {
            controller.destroy()
        }
    }

    @Test fun endingCourseTransfersForegroundToRemainingDeadlineAndReleasesWakeLock() {
        val controller = Robolectric.buildService(OrbitStrongReminderService::class.java).create()
        val service = controller.get()
        val deadline = reminder(4_000_001)
        try {
            service.onStartCommand(command(reminder(17)), 0, 1)
            service.onStartCommand(command(reminder(18)), 0, 2)
            service.onStartCommand(command(deadline), 0, 3)
            assertEquals(2, OrbitStrongSession.state(app)!!.getJSONArray("records").length())
            OrbitStrongSession.emergency(app)
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(1))
            assertEquals(deadline.notificationId, shadowOf(service).lastForegroundNotificationId)
            assertFalse(shadowOf(service).isStoppedBySelf)
            assertTrue(ShadowPowerManager.getLatestWakeLock().isHeld)
            OrbitDeadlineStrongSession.open(app, refreshPlayer = false)
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(1))
            assertTrue(shadowOf(service).isStoppedBySelf)
        } finally {
            controller.destroy()
        }
        assertFalse(ShadowPowerManager.getLatestWakeLock().isHeld)
        assertFalse(OrbitStrongReminderService.active)
    }

    @Test fun startingANewCourseDoesNotRepostAnOldUnconfirmedDeadline() {
        val expired = reminder(4_000_001, System.currentTimeMillis() - 180_000)
        assertFalse(OrbitDeadlineStrongSession.active(OrbitDeadlineStrongSession.start(app, expired)))
        val controller = Robolectric.buildService(OrbitStrongReminderService::class.java).create()
        try {
            controller.get().onStartCommand(command(reminder(17)), 0, 1)
            OrbitStrongSession.emergency(app)
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(1))
        } finally {
            controller.destroy()
        }
        assertNull(shadowOf(notifications).getNotification(expired.notificationId))
    }
}
