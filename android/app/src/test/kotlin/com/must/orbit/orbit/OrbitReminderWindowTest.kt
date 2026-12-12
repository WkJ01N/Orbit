package com.must.orbit.orbit

import android.app.AlarmManager
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import androidx.test.core.app.ApplicationProvider
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.time.Instant
import java.time.LocalDateTime
import java.util.TimeZone

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [32])
class OrbitReminderWindowTest {
    private lateinit var context: Context
    private val now get() = System.currentTimeMillis()
    private val alarms get() = shadowOf(context.getSystemService(AlarmManager::class.java))
    private val manager = OrbitReminderManager

    @Before fun setup() {
        context = ApplicationProvider.getApplicationContext()
        clear()
    }

    @After fun clear() {
        context.deleteDatabase("orbit_native_reminders.db")
        context.getSharedPreferences("orbit_native_reminders", Context.MODE_PRIVATE).edit().clear().commit()
    }

    private fun record(id: Int, at: Long, meta: JSONObject = JSONObject()) =
        OrbitReminderRecord(id, id, at, "Title", "Body", null, "course-$id",
            "Orbit", "Orbit", true, meta.toString())

    private fun armed() = alarms.scheduledAlarms.mapNotNull { alarm ->
        shadowOf(alarm.operation).savedIntent.getIntExtra(manager.alarmIdExtra, -1).takeIf { it > 0 }
    }.sorted()

    @Test fun additionsAndCancellationsShareOneWindowWithTheEarliestThreeHundredAlarms() {
        val base = now + 600_000L
        val far = (1..305).map { record(it, base + it * 1000L) }
        manager.scheduleBatch(context, far, true, true)
        manager.schedule(context, record(4_000_001, base - 1000L), true, true)
        manager.scheduleBatch(context, listOf(record(3_000_001, base - 2000L)), true, true)
        assertEquals((1..298).toList() + listOf(3_000_001, 4_000_001), armed())
        assertEquals(307, OrbitReminderStore.countFutureReminders(context))
        manager.cancel(context, 4_000_001)
        assertEquals((1..299).toList() + 3_000_001, armed())
        assertEquals("1", OrbitReminderStore.metadata(context)["has_deferred_alarms"])
    }

    @Test fun deferredRowWithSameDueTimeIsNotStrandedAtWindowBoundary() {
        val at = now - 100L
        OrbitReminderStore.upsertBatch(context, (1..301).map { record(it, at) })
        OrbitReminderStore.updateMetadata(context, mapOf("has_deferred_alarms" to "1"))
        manager.armNextWindowIfNeeded(context)
        assertEquals((1..300).toList(), armed())
        manager.cancel(context, 1)
        assertEquals((2..301).toList(), armed())
    }

    @Test fun replacementRecoversOnlyUndeliveredCoursesEvenWhenRequestCodesChange() {
        val past = now - 120_000L
        val meta = JSONObject().put("fireAt", Instant.ofEpochMilli(past).toString())
        val old = record(8, past, meta)
        OrbitReminderStore.upsertBatch(context, listOf(old, record(22, now + 60_000L)))
        assertEquals(2, manager.pendingCourseReminderCount(context))
        meta.put("replaceCourseReminders", true).put("recoverIfPending", true)
        val candidates = listOf(record(1, past, meta).copy(payload = old.payload), record(2, past, meta))
        val result = manager.scheduleBatch(context, candidates, true, true)
        assertEquals(0, result.failed)
        assertEquals(listOf(1), result.scheduledNotificationIds)
        val retry = OrbitReminderStore.load(context).values.single()
        assertFalse(JSONObject(retry.metadata).has("replaceCourseReminders"))
        assertTrue(retry.fireAtMillis > past)
        assertEquals(old.payload, retry.payload)
        assertEquals(listOf(1), armed())
    }

    @Test fun queuedBroadcastCannotConsumeAReplacementOrAnAlarmAfterClockRollback() {
        val next = record(12, now + 60_000L)
        manager.schedule(context, next, true, true)
        for (epoch in listOf(next.fireAtMillis - 120_000L, next.fireAtMillis)) {
            val intent = Intent().putExtra(manager.alarmIdExtra, 12).putExtra(manager.fireAtExtra, epoch)
            OrbitReminderReceiver().onReceive(context, intent)
            assertEquals(next, OrbitReminderStore.get(context, 12))
            assertNull(shadowOf(context.getSystemService(NotificationManager::class.java)).getNotification(12))
            assertEquals(listOf(12), armed())
        }
    }

    @Test fun deliveryProofSurvivesCourseIdRenumberingButDoesNotBlockAnEdit() {
        val first = record(1, now, JSONObject().put("fireAt", "2027-01-01T00:00:00.000"))
        var posts = 0
        for (record in listOf(first, first.copy(alarmId = 8),
            first.copy(metadata = JSONObject().put("fireAt", "2027-01-01T00:05:00.000").toString()))) {
            OrbitReminderLedger.deliver(context, record) { posts++; true }
        }
        assertEquals(2, posts)
    }

    @Test fun restoreRebasesPastLocalEpochButPreservesAbsoluteDeadline() {
        val local = LocalDateTime.now().plusHours(2).withNano(0)
        val absolute = now + 3_600_000L
        val ddl = JSONObject().put("deadlineId", "d").put("leadMinutes", 5)
            .put("fireAt", local.plusHours(8).toString())
        OrbitReminderStore.upsertBatch(context, listOf(
            record(1, now - 1000L, JSONObject().put("fireAt", local.toString())),
            record(4_000_001, absolute, ddl),
        ))
        manager.restorePersistedReminders(context)
        assertEquals(reminderInstant(local.toString()), OrbitReminderStore.get(context, 1)!!.fireAtMillis)
        assertEquals(absolute, OrbitReminderStore.get(context, 4_000_001)!!.fireAtMillis)
    }

    @Test fun elapsedOffsetsAcrossDstUseTheCourseAnchorRatherThanAnAmbiguousLocalFireTime() {
        val previous = TimeZone.getDefault()
        try {
            TimeZone.setDefault(TimeZone.getTimeZone("America/New_York"))
            val spring = JSONObject().put("courseStartAt", "2026-03-08T03:10:00").put("leadMinutes", 15)
            val fall = JSONObject().put("wallTime", "2026-11-01T00:55:00").put("elapsedSeconds", 7200)
            assertEquals(Instant.parse("2026-03-08T06:55:00Z").toEpochMilli(), spring.originalReminderTime())
            assertEquals(Instant.parse("2026-11-01T06:55:00Z").toEpochMilli(), fall.originalReminderTime())
        } finally {
            TimeZone.setDefault(previous)
        }
    }

    @Test fun restoreKeepsLatestMissedLeadOnlyWhileTheDeadlineIsStillUseful() {
        val due = now + 60_000L
        fun lead(id: Int, minutes: Int, at: Long) = record(id, at, JSONObject()
            .put("deadlineId", "d").put("leadMinutes", minutes)
            .put("originalFireAt", Instant.ofEpochMilli(at).toString()))
        OrbitReminderStore.upsertBatch(context, listOf(
            lead(4_000_001, 10, due - 600_000L), lead(4_000_002, 5, due - 300_000L),
            lead(4_000_003, 1, now - 70_000L),
        ))
        manager.restorePersistedReminders(context)
        val replay = OrbitReminderStore.load(context).values.single()
        assertEquals(4_000_002, replay.alarmId)
        assertEquals(due - 300_000L, replay.originalFireAtMillis())
        assertTrue(JSONObject(replay.metadata).getBoolean("catchUp"))
    }

    @Test fun malformedRowsDoNotTakeUpSlotsOrPreventMigrationAndRestore() {
        val good = record(6, now + 120_000L)
        context.getSharedPreferences("orbit_native_reminders", Context.MODE_PRIVATE).edit()
            .putString("records_v1", "[null,{},${good.toJson()}]").commit()
        assertEquals(good, OrbitReminderStore.get(context, 6))
        context.openOrCreateDatabase("orbit_native_reminders.db", Context.MODE_PRIVATE, null).use {
            it.execSQL("INSERT INTO records(id,fire_at,record) VALUES(1,?,'{')", arrayOf(now + 10_000L))
        }
        assertEquals(listOf(good), OrbitReminderStore.loadEarliestFuture(context, now, 1))
        manager.restorePersistedReminders(context)
        assertEquals(listOf(6), armed())
    }

    @Test fun deniedExactAccessFallsBackButExactOnlyDiagnosticFailsClosed() {
        org.robolectric.shadows.ShadowAlarmManager.setCanScheduleExactAlarms(false)
        val result = manager.schedule(context, record(1, now + 60_000L), true, true)
        assertTrue(result.scheduled)
        assertTrue(result.usedInexactFallback)
        assertFalse(manager.schedule(context, record(2, now + 90_000L), true, false).scheduled)
        assertEquals(listOf(1), armed())
    }
}
