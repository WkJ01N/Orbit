package com.must.orbit.orbit

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.media.MediaPlayer
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowMediaPlayer
import org.robolectric.shadows.util.DataSource
import java.time.Instant

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [32])
class OrbitReminderAuditWave2Test {
    private lateinit var context: Context
    private lateinit var db: SQLiteDatabase
    private lateinit var notifications: NotificationManager
    private val manager = OrbitReminderManager
    private val minute = 60_000L
    private val now get() = System.currentTimeMillis()

    @Before fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        notifications = context.getSystemService(NotificationManager::class.java)
        context.deleteDatabase("orbit_native_reminders.db")
        context.deleteDatabase("wave2.db")
        db = context.openOrCreateDatabase("wave2.db", Context.MODE_PRIVATE, null)
        db.enableWriteAheadLogging()
        db.execSQL("""CREATE TABLE reminder_delivery(rule_id TEXT, session_id TEXT,
            acknowledged INTEGER DEFAULT 0, processed_index INTEGER DEFAULT 0,
            catchup_index INTEGER DEFAULT 0, PRIMARY KEY(rule_id,session_id))""")
        db.execSQL("CREATE TABLE reminder_schedule(rule_id TEXT,session_id TEXT,send_index INTEGER,fire_at INTEGER,spec TEXT)")
        OrbitReminderStore.updateMetadata(context, mapOf("database_path" to db.path))
    }

    @After fun tearDown() {
        db.close()
        context.deleteDatabase("wave2.db")
        context.deleteDatabase("orbit_native_reminders.db")
    }

    private fun timestamp(ms: Long) = Instant.ofEpochMilli(ms).toString()

    private fun record(id: Int, at: Long, meta: JSONObject) = OrbitReminderRecord(
        id, id, at, "Private course", "Room 101", "Private assignment", "secret-$id",
        "Orbit", "Orbit", true, meta.toString(),
    )

    private fun course(id: Int, at: Long, end: Long) = record(id, at, JSONObject()
        .put("fireAt", timestamp(at)).put("courseEndAt", timestamp(end)))

    private fun lead(id: Int, minutes: Int, due: Long): OrbitReminderRecord {
        val at = due - minutes * minute
        return record(id, at, JSONObject().put("deadlineId", "task|one").put("leadMinutes", minutes)
            .put("originalFireAt", timestamp(at)))
    }

    private fun receive(id: Int) {
        OrbitReminderReceiver().onReceive(context, Intent().putExtra(manager.alarmIdExtra, id))
    }

    private fun denyAndDefer(vararg records: OrbitReminderRecord) {
        shadowOf(notifications).setNotificationsEnabled(false)
        OrbitReminderStore.upsertBatch(context, records.toList())
        for (r in records) {
            receive(r.alarmId)
            val retained = OrbitReminderStore.get(context, r.alarmId)!!
            assertTrue(JSONObject(retained.metadata).getBoolean("deliveryPending"))
        }
        shadowOf(notifications).setNotificationsEnabled(true)
    }

    private fun posts() = OrbitReminderStore.diagnostics(context, 64).asReversed()
        .filter { it["stage"] == "post" }.map { it["alarmId"] }

    @Test fun expiredCourseIsRejectedAtDeferralRestoreAndReceiveDespiteFreshRetryTime() {
        val at = now - 3 * minute
        val ended = course(1, at, now - minute)
        OrbitReminderStore.upsert(context, ended)
        manager.deferDelivery(context, ended)
        assertNull(OrbitReminderStore.get(context, 1))

        denyAndDefer(course(2, at, now + minute), course(3, at, now + minute))
        for (id in listOf(2, 3)) {
            val retry = OrbitReminderStore.get(context, id)!!
            val meta = JSONObject(retry.metadata).put("courseEndAt", timestamp(now - 1))
            OrbitReminderStore.upsert(context, retry.copy(fireAtMillis = now, metadata = meta.toString()))
        }
        // An in-flight broadcast and a later maintenance pass must both expire.
        receive(2)
        assertNull(OrbitReminderStore.get(context, 2))
        manager.restorePersistedReminders(context)
        receive(3)
        assertTrue(OrbitReminderStore.load(context).isEmpty())
        assertTrue(posts().isEmpty())
        assertTrue(shadowOf(notifications).allNotifications.isEmpty())
    }

    @Test fun graceUsesOriginalAnchorAndDoesNotApplyToAfterClassCustomRules() {
        val at = now - 20 * minute
        val stale = course(11, at, now + minute)
        val retry = JSONObject(stale.metadata).put("deliveryPending", true).put("deliveryPendingSince", now)
        OrbitReminderStore.upsert(context, stale.copy(fireAtMillis = now, metadata = retry.toString()))
        val custom = JSONObject().put("ruleId", "rule").put("sessionId", "session").put("sendIndex", 1)
            .put("fireAt", timestamp(at)).put("courseEndAt", timestamp(at - minute))
            .put("alarmId", 3_000_001).put("notificationId", 3_000_001)
            .put("title", "Custom").put("body", "After class").put("payload", "session")
        db.execSQL("INSERT INTO reminder_schedule VALUES('rule','session',1,?,?)",
            arrayOf<Any>(at, custom.toString()))
        denyAndDefer(record(3_000_001, at, custom))
        manager.restorePersistedReminders(context)
        assertNull(OrbitReminderStore.get(context, 11))
        receive(3_000_001)
        assertEquals(listOf(3_000_001), posts())
        assertNotNull(shadowOf(notifications).getNotification(3_000_001))
    }

    @Test fun replacementAndLateServiceFallbackCannotReviveAnEndedCourse() {
        val ended = course(14, now - 2 * minute, now - minute)
        OrbitReminderStore.upsert(context, ended)
        val request = JSONObject(ended.metadata).put("recoverIfPending", true).put("replaceCourseReminders", true)
        val scheduled = manager.scheduleBatch(context, listOf(ended.copy(metadata = request.toString())), true, true)
        assertEquals(0, scheduled.scheduled)
        manager.recoverNormalFallback(context, ended)
        assertTrue(OrbitReminderStore.load(context).isEmpty())
        assertTrue(posts().isEmpty())
    }

    @Test fun clockRollbackRearmsOriginalCourseInsteadOfPublishingEarly() {
        val original = now + 5 * minute
        val upcoming = course(15, original, original + minute)
        val meta = JSONObject(upcoming.metadata).put("deliveryPending", true).put("deliveryPendingSince", now)
        OrbitReminderStore.upsert(context, upcoming.copy(fireAtMillis = now, metadata = meta.toString()))
        receive(15)
        val restored = OrbitReminderStore.get(context, 15)!!
        assertEquals(original, restored.fireAtMillis)
        assertFalse(JSONObject(restored.metadata).has("deliveryPending"))
        assertTrue(manager.hasPendingAlarm(context, 15))
        assertTrue(posts().isEmpty())
    }

    @Test fun permissionRestorationPostsOnlyLatestPendingOrMissedLeadPerDueInstant() {
        val due = now + 20 * minute
        val edited = due + minute
        denyAndDefer(lead(41, 60, due), lead(42, 30, due), lead(43, 60, edited))
        OrbitReminderStore.upsert(context, lead(44, 30, edited))
        manager.restorePersistedReminders(context)
        manager.restorePersistedReminders(context)
        assertEquals(setOf(42, 44), OrbitReminderStore.load(context).keys)
        for (id in 41..44) receive(id)
        assertEquals(listOf(42, 44), posts())
        assertEquals(2, shadowOf(notifications).allNotifications.size)
        assertTrue(OrbitReminderStore.load(context).isEmpty())
    }

    @Test fun imminentNormalLeadWinsOverPendingReplay() {
        val due = now + 30 * minute + 900
        denyAndDefer(lead(51, 60, due))
        OrbitReminderStore.upsert(context, lead(52, 30, due))
        manager.restorePersistedReminders(context)
        val remaining = OrbitReminderStore.load(context).values.single()
        assertEquals(52, remaining.alarmId)
        assertEquals(due - 30 * minute, remaining.fireAtMillis)
        receive(51)
        receive(52)
        assertEquals(listOf(52), posts())
    }

    @Test fun earlierDeferredLeadCannotReplayAfterNewerRegularLeadWasDelivered() {
        val due = now + 20 * minute
        denyAndDefer(lead(71, 60, due))
        OrbitReminderStore.upsert(context, lead(72, 30, due))
        receive(72)
        manager.restorePersistedReminders(context)
        receive(71)
        assertEquals(listOf(72), posts())
        assertNull(shadowOf(notifications).getNotification(71))
        assertTrue(OrbitReminderStore.load(context).isEmpty())
    }

    @Test fun alreadyDisplayedLeadRepairsFailedReceiptSeparatelyFromNewerMissedLead() {
        val due = now + 20 * minute
        db.execSQL("""CREATE TRIGGER fail_receipt BEFORE UPDATE ON reminder_delivery
            BEGIN SELECT RAISE(ABORT, 'write failure'); END""")
        OrbitReminderStore.upsert(context, lead(61, 60, due))
        receive(61)
        assertEquals(listOf(61), posts())
        OrbitReminderStore.upsert(context, lead(62, 30, due))
        manager.restorePersistedReminders(context)
        assertTrue(JSONObject(OrbitReminderStore.get(context, 61)!!.metadata).getBoolean("receiptOnly"))
        db.execSQL("DROP TRIGGER fail_receipt")
        manager.restorePersistedReminders(context)
        assertNull(OrbitReminderStore.get(context, 61))
        receive(61)
        receive(62)
        assertEquals(listOf(61, 62), posts())
        db.rawQuery("SELECT processed_index FROM reminder_delivery WHERE processed_index=1", null).use {
            assertEquals(2, it.count)
        }
    }

    @Test fun privateNotificationHasOnlyGenericPublicCopy() {
        val notification = manager.buildNotification(context, course(1, now, now + minute))!!
        assertEquals(Notification.VISIBILITY_PRIVATE, notifications.getNotificationChannel(manager.channelId).lockscreenVisibility)
        assertEquals(Notification.VISIBILITY_PRIVATE, notification.visibility)
        assertEquals("Private course", notification.extras.getString(Notification.EXTRA_TITLE))
        val publicCopy = notification.publicVersion!!
        assertEquals("有一条提醒", publicCopy.extras.getString(Notification.EXTRA_TITLE))
        assertNull(publicCopy.extras.getCharSequence(Notification.EXTRA_TEXT))
        assertNull(publicCopy.extras.getCharSequence(Notification.EXTRA_BIG_TEXT))
        assertNull(publicCopy.contentIntent)
        assertTrue(publicCopy.actions.isNullOrEmpty())
    }

    @Test fun existingChannelSettingsArePreservedForDeadlineNotifications() {
        notifications.createNotificationChannel(NotificationChannel(
            manager.channelId, "Configured", NotificationManager.IMPORTANCE_LOW,
        ).apply { lockscreenVisibility = Notification.VISIBILITY_SECRET })
        val notification = manager.buildNotification(context, lead(1, 30, now + minute))!!
        val channel = notifications.getNotificationChannel(manager.channelId)
        assertEquals(NotificationManager.IMPORTANCE_LOW, channel.importance)
        assertEquals(Notification.VISIBILITY_SECRET, channel.lockscreenVisibility)
        assertEquals(Notification.VISIBILITY_PRIVATE, notification.visibility)
        assertEquals("有一条提醒", notification.publicVersion.extras.getString(Notification.EXTRA_TITLE))
    }

    @Test fun previewReleasesOnceAndRejectsLatePreparedAndCompletionCallbacks() {
        val uri = Uri.parse("content://test/preview")
        val players = mutableListOf<MediaPlayer>()
        val replies = mutableListOf<String>()
        val preview = ReminderPreview()
        val result = object : MethodChannel.Result {
            override fun success(value: Any?) { replies.add("finished") }
            override fun error(code: String, message: String?, details: Any?) { replies.add(code) }
            override fun notImplemented() = fail("Unexpected channel reply")
        }
        ShadowMediaPlayer.setCreateListener { player, _ -> players.add(player) }
        ShadowMediaPlayer.addMediaInfo(DataSource.toDataSource(context, uri), ShadowMediaPlayer.MediaInfo())
        preview.play(context, uri, result)
        val first = players.single()
        val prepared = shadowOf(first).onPreparedListener
        val completed = shadowOf(first).onCompletionListener
        assertEquals(ShadowMediaPlayer.State.PREPARING, shadowOf(first).state)
        preview.play(context, uri, result)
        assertEquals(ShadowMediaPlayer.State.END, shadowOf(first).state)
        prepared.onPrepared(first)
        completed.onCompletion(first)
        assertEquals(listOf("finished"), replies)
        val second = shadowOf(players.last())
        second.invokePreparedListener()
        assertEquals(ShadowMediaPlayer.State.STARTED, second.state)
        second.invokeCompletionListener()
        assertEquals(ShadowMediaPlayer.State.END, second.state)
        preview.play(context, uri, result)
        val failed = shadowOf(players.last())
        failed.invokeErrorListener(MediaPlayer.MEDIA_ERROR_UNKNOWN, 0)
        assertEquals(ShadowMediaPlayer.State.END, failed.state)
        preview.play(context, uri, result)
        preview.stop()
        preview.stop()
        assertEquals(ShadowMediaPlayer.State.END, shadowOf(players.last()).state)
        assertEquals(listOf("finished", "finished", "preview", "finished"), replies)
    }
}
