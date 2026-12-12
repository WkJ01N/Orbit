package com.must.orbit.orbit

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteException
import androidx.test.core.app.ApplicationProvider
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [32])
class OrbitReminderReceiptTest {
    private lateinit var context: Context
    private lateinit var db: SQLiteDatabase

    @Before fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        context.deleteDatabase("orbit_native_reminders.db")
        context.deleteDatabase("receipt_test.db")
        db = context.openOrCreateDatabase("receipt_test.db", Context.MODE_PRIVATE, null)
        db.enableWriteAheadLogging()
        db.execSQL("""CREATE TABLE reminder_delivery(rule_id TEXT, session_id TEXT,
            acknowledged INTEGER DEFAULT 0, processed_index INTEGER DEFAULT 0,
            catchup_index INTEGER DEFAULT 0, PRIMARY KEY(rule_id,session_id))""")
        db.execSQL("CREATE TABLE reminder_schedule(rule_id TEXT, session_id TEXT, send_index INTEGER, fire_at INTEGER, spec TEXT)")
        OrbitReminderStore.updateMetadata(context, mapOf("database_path" to db.path))
    }

    @After fun tearDown() {
        db.close()
        context.deleteDatabase("receipt_test.db")
        context.deleteDatabase("orbit_native_reminders.db")
    }

    private fun record(meta: JSONObject) = OrbitReminderRecord(
        3_000_007, 3_000_007, System.currentTimeMillis(), "t", "b", null, "session",
        "Reminders", "Reminders", true, meta.toString(),
    )

    private fun custom() = JSONObject().put("ruleId", "r").put("sessionId", "s").put("sendIndex", 2)

    @Test fun retriedReceiptAfterSuccessfulPublishDoesNotRingAgain() {
        val record = record(custom())
        db.execSQL("INSERT INTO reminder_schedule VALUES('r','s',2,0,'{}')")
        db.execSQL("""CREATE TRIGGER fail_receipt BEFORE UPDATE ON reminder_delivery
            BEGIN SELECT RAISE(ABORT, 'write failure'); END""")
        var posts = 0
        assertThrows(SQLiteException::class.java) {
            OrbitReminderLedger.deliver(context, record) { posts++; true }
        }
        db.rawQuery("SELECT * FROM reminder_schedule", null).use { assertEquals(1, it.count) }
        db.execSQL("DROP TRIGGER fail_receipt")
        val retry = record.copy(fireAtMillis = record.fireAtMillis + 60_000)
        OrbitReminderLedger.deliver(context, retry) { posts++; true }
        assertEquals(1, posts)
        db.rawQuery("SELECT processed_index FROM reminder_delivery", null).use {
            assertTrue(it.moveToFirst())
            assertEquals(2, it.getInt(0))
        }
        db.rawQuery("SELECT * FROM reminder_schedule", null).use { assertEquals(0, it.count) }
    }

    @Test fun onlyOneDeferredFallbackMayReplaceTheStrongPost() {
        val record = record(custom())
        val fallback = record.copy(metadata = custom().put("fallback", true).toString())
        var posts = 0
        for (item in listOf(record, fallback, fallback, record)) {
            OrbitReminderLedger.deliver(context, item) { posts++; true }
        }
        assertEquals(2, posts)
    }

    @Test fun concurrentRetriesForSameDeadlineShareOneReceiptAndEditedDueTimeCanFire() {
        fun deadline(epoch: Long) = record(JSONObject().put("deadlineId", "ddl")
            .put("leadMinutes", 1).put("originalFireAtMillis", epoch))
        val posts = AtomicInteger()
        val original = System.currentTimeMillis() - 60_000
        val executor = Executors.newFixedThreadPool(4)
        try {
            val futures = (1..8).map {
                executor.submit<OrbitReminderDeliveryResult> {
                    OrbitReminderLedger.deliver(context, deadline(original)) { posts.incrementAndGet(); true }
                }
            }
            val results = futures.map { it.get(10, TimeUnit.SECONDS) }
            assertEquals(1, results.count { it == OrbitReminderDeliveryResult.DELIVERED })
            assertEquals(1, posts.get())
            OrbitReminderLedger.deliver(context, deadline(original + 60_000)) { posts.incrementAndGet(); true }
            assertEquals(2, posts.get())
        } finally {
            executor.shutdownNow()
        }
    }

    @Test fun correctionOfFutureClockDoesNotHideNewFailures() {
        context.openOrCreateDatabase("orbit_native_reminders.db", Context.MODE_PRIVATE, null).use {
            it.execSQL("INSERT INTO diagnostics(timestamp,stage) VALUES(?, 'future')", arrayOf(Long.MAX_VALUE))
        }
        OrbitReminderStore.appendDiagnostic(context, "after_reset", null, null)
        assertEquals("after_reset", OrbitReminderStore.diagnostics(context, 1).single()["stage"])
    }

    @Test fun catchUpRetiresOnlyEarlierLeadsOfTheSameDueInstant() {
        val now = System.currentTimeMillis()
        fun schedule(minutes: Int, at: Long) {
            db.execSQL("INSERT INTO reminder_schedule VALUES('@deadline',?,1,?,'{}')",
                arrayOf<Any>("@deadline|a|b|$minutes|$at", at))
        }
        schedule(60, now - 55 * 60_000L)
        schedule(30, now - 24 * 60_000L) // different due date
        schedule(5, now)
        schedule(1, now + 4 * 60_000L)
        val latest = record(JSONObject().put("deadlineId", "a|b").put("leadMinutes", 5)
            .put("catchUp", true).put("originalFireAtMillis", now))
        assertEquals(OrbitReminderDeliveryResult.DELIVERED, OrbitReminderLedger.deliver(context, latest) { true })
        db.rawQuery("SELECT fire_at FROM reminder_schedule ORDER BY fire_at", null).use {
            assertEquals(2, it.count)
            assertTrue(it.moveToFirst())
            assertEquals(now - 24 * 60_000L, it.getLong(0))
            assertTrue(it.moveToNext())
            assertEquals(now + 4 * 60_000L, it.getLong(0))
        }
    }

    @Test fun mixedSchedulesAndCorruptJsonDoNotBlockTheNextValidCustomAlarm() {
        val at = System.currentTimeMillis() + 90_000L
        val spec = custom().put("title", "t").put("body", "b").put("payload", "session")
            .put("alarmId", 3_000_007).put("notificationId", 3_000_007)
            .put("fireAt", java.time.Instant.ofEpochMilli(at).toString())
        db.execSQL("INSERT INTO reminder_schedule VALUES('@deadline','slot',1,0,'{}')")
        db.execSQL("INSERT INTO reminder_schedule VALUES('r','s',1,0,'{')")
        db.execSQL("INSERT INTO reminder_schedule VALUES('r','s',2,?,?)", arrayOf<Any>(at, spec.toString()))
        OrbitReminderManager.restorePersistedReminders(context)
        assertEquals(at, OrbitReminderStore.get(context, 3_000_007)!!.fireAtMillis)
        assertTrue(OrbitReminderManager.hasPendingAlarm(context, 3_000_007))
    }
}
