package com.must.orbit.orbit

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.RingtoneManager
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
import org.robolectric.shadows.ShadowMediaPlayer
import java.time.Duration
import java.time.Instant

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [32])
@LooperMode(LooperMode.Mode.PAUSED)
class OrbitReminderPlaybackTest {
    private lateinit var context: Context

    @Before fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        context.deleteDatabase("orbit_native_reminders.db")
        context.getSharedPreferences("orbit_native_reminders", Context.MODE_PRIVATE).edit().clear().commit()
    }

    @After fun tearDown() {
        context.deleteDatabase("orbit_native_reminders.db")
    }

    private fun reminder(id: Int, metadata: JSONObject, sound: Boolean = false) = OrbitReminderRecord(
        id, id, System.currentTimeMillis(), "Title", "Body", null, "item-$id", "Orbit", "Orbit", true,
        metadata.put("strong", JSONObject().put("enabled", true)
            .put("soundEnabled", sound).put("vibrationEnabled", false)).toString(),
    )

    @Test fun clockRollbackKeepsRemainingTimeAcrossRoundsAndTasks() {
        val start = 10_000_000L
        val state = JSONObject().put("phase", "task").put("startedAt", start)
            .put("expiresAt", start + 120_000).put("roundEnd", start + 30_000)
            .put("answerDeadline", start + 20_000).put("nextRoundAt", 0)
        OrbitStrongReminderService.correctClock(state, start, 500L)
        val now = start + 5_000 - 3_600_000
        OrbitStrongReminderService.correctClock(state, now, 5_500L)
        assertEquals(115_000L, state.getLong("expiresAt") - now)
        assertEquals(25_000L, state.getLong("roundEnd") - now)
        assertEquals(15_000L, state.getLong("answerDeadline") - now)
        assertEquals(0L, state.getLong("nextRoundAt"))
        val snapshot = state.toString()
        OrbitStrongReminderService.correctClock(state, now + 1_000, 6_500L)
        assertEquals(snapshot, state.toString())
    }

    @Test fun delayedDeadlineKeepsOriginalUtcIdentityThroughReconcileAndRetry() {
        val original = System.currentTimeMillis() - 3_600_000L
        val record = reminder(4_000_001, JSONObject().put("acknowledgementMode", "openApp")
            .put("originalFireAt", Instant.ofEpochMilli(original).toString())
            .put("deadlineId", "assignment").put("leadMinutes", 60))
        OrbitDeadlineStrongSession.start(context, record)
        OrbitDeadlineStrongSession.reconcile(context, setOf("assignment:60:$original"))
        assertTrue(OrbitDeadlineStrongSession.anyActive(context))
        val receipt = OrbitDeadlineStrongSession.open(context, refreshPlayer = false).getJSONArray("events").getJSONObject(0)
        assertEquals(original, receipt.getLong("fireAtMillis"))
        assertTrue(OrbitDeadlineStrongSession.resolved(context, record))
        val replay = OrbitDeadlineStrongSession.start(context, record.copy(fireAtMillis = record.fireAtMillis + 500))
        assertFalse(OrbitDeadlineStrongSession.active(replay))
        assertEquals(1, OrbitDeadlineStrongSession.states(context).size)
    }

    @Test fun failedSwitchPreservesTheLiveForegroundAndDoesNotRetryEveryTick() {
        val controller = Robolectric.buildService(OrbitStrongReminderService::class.java).create()
        val service = controller.get()
        val course = reminder(17, JSONObject())
        val deadline = reminder(4_000_001, JSONObject().put("acknowledgementMode", "openApp")
            .put("deadlineId", "assignment").put("leadMinutes", 60))
        fun intent(record: OrbitReminderRecord) = Intent().putExtra("record", record.toJson().toString())
        try {
            service.onStartCommand(intent(course), 0, 1)
            service.onStartCommand(intent(deadline), 0, 2)
            shadowOf(service).setThrowInStartForeground(SecurityException("denied"))
            OrbitStrongSession.open(context)
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(2))
            assertFalse(shadowOf(service).isStoppedBySelf)
            assertEquals(course.notificationId, shadowOf(service).lastForegroundNotificationId)
            assertTrue(OrbitDeadlineStrongSession.anyActive(context))
            val failed = OrbitReminderStore.diagnostics(context).filter { it["stage"] == "strong_foreground_failed" }
            assertEquals(1, failed.size)
        } finally {
            controller.destroy()
        }
    }

    @Test fun focusIsTransientAndReleasedWhenUserOpensTheChallenge() {
        verifyAlarmFocusReleased { OrbitStrongSession.open(context) }
    }

    @Test fun anExamAddedDuringPlaybackAbandonsAlarmFocusOnTheNextTick() {
        verifyAlarmFocusReleased {
            val now = System.currentTimeMillis()
            OrbitReminderStore.replaceExamWindows(context,
                """[{"startAtMillis":$now,"endAtMillis":${now + 300000}}]""")
        }
        assertEquals("cancelled", OrbitStrongSession.state(context)!!.getString("phase"))
    }

    private fun verifyAlarmFocusReleased(stop: () -> Unit) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        shadowOf(manager).setNotificationPolicyAccessGranted(true)
        manager.setInterruptionFilter(NotificationManager.INTERRUPTION_FILTER_ALL)
        val channel = NotificationChannel(OrbitReminderManager.channelId, "Orbit", NotificationManager.IMPORTANCE_HIGH)
        channel.setSound(RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM),
            AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build())
        manager.createNotificationChannel(channel)
        ShadowMediaPlayer.setMediaInfoProvider { ShadowMediaPlayer.MediaInfo(60_000, 1) }
        val controller = Robolectric.buildService(OrbitStrongReminderService::class.java).create()
        try {
            val audio = shadowOf(controller.get().getSystemService(Context.AUDIO_SERVICE) as AudioManager)
            audio.setNextFocusRequestResponse(AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
            audio.setStreamVolume(5)
            val intent = Intent().putExtra("record", reminder(17, JSONObject(), sound = true).toJson().toString())
            controller.get().onStartCommand(intent, 0, 1)
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(100))
            val request = requireNotNull(audio.lastAudioFocusRequest) {
                "filter=${manager.currentInterruptionFilter}, sound=${manager.getNotificationChannel(channel.id).sound}, " +
                    "diagnostics=${OrbitReminderStore.diagnostics(context)}"
            }.audioFocusRequest
            assertEquals(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT, request.focusGain)
            assertEquals(AudioAttributes.USAGE_ALARM, request.audioAttributes.usage)
            stop()
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(250))
            assertSame(request, audio.lastAbandonedAudioFocusRequest)
        } finally {
            controller.destroy()
        }
    }
}
