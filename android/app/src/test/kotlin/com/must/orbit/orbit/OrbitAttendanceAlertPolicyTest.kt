package com.must.orbit.orbit

import com.must.orbit.orbit.OrbitAttendanceAlertPolicy.History
import com.must.orbit.orbit.OrbitAttendanceAlertPolicy.Ledger
import com.must.orbit.orbit.OrbitAttendanceAlertPolicy.Level
import com.must.orbit.orbit.OrbitAttendanceAlertPolicy.Options
import com.must.orbit.orbit.OrbitAttendanceAlertPolicy.Record
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class OrbitAttendanceAlertPolicyTest {
    private val now = 1_800_000_000_000L
    private val first = Record("a", 7, "NOT", true, now, now + 300_000)

    @Test fun coesSignatureAndEnvelope() {
        assertEquals("044aa53367972ab6aae6aa5c88e836be", OrbitAttendanceAlertPolicy.signature(
            linkedMapOf("nonce" to "orbit-test", "lang" to "zh_MO")))
        val record = OrbitAttendanceAlertPolicy.record(OrbitAttendanceAlertPolicy.model(200,
            """{"success":true,"model":{"lessonVO":{"id":"7"},"id":123,"open":true,"status":"NOT","currTimestamp":100,"signEndTimestamp":300100}}"""))
        assertEquals("123", record.id)
        assertEquals(7L, record.lessonId)
        assertTrue(record.pending(100L))
        assertFalse(record.pending(300100L))
        assertFalse(OrbitAttendanceAlertPolicy.record(JSONObject("""{"id":7,"open":false,"status":"NOT"}""")).pending(1))
        assertNull(OrbitAttendanceAlertPolicy.model(200, """{"success":false,"errorCode":"NO_EXISTS"}"""))
    }

    @Test fun firstThresholdIncludesExactlyFiveMinutesAndUnknownEnd() {
        for (ms in listOf(360_000L, 300_001L, 300_000L, 299_000L, 180_000L, 0L, -1L)) {
            val result = Ledger(JSONObject()).evaluate(first.copy(end = now + ms), History(), Options(), now)
            assertEquals(if (ms in 1..300_000) Level.NOTIFICATION else Level.NONE, result.level)
        }
        assertEquals(Level.NOTIFICATION, Ledger(JSONObject()).evaluate(first.copy(end = 0), History(), Options(), now).level)
        for (r in listOf(first.copy(id = "0"), first.copy(open = false), first.copy(status = "SIGNED"),
            first.copy(status = "RESIGN"), first.copy(end = now))) {
            assertEquals(Level.NONE, Ledger(JSONObject()).evaluate(r, History(2, 1), Options(true, true), now).level)
        }
    }

    @Test fun evidenceFromPrimaryBackupTeacherAndZoom() {
        val primary = JSONObject("""{"mobileSignRecordVOList":[{"status":"SIGNED"},{"status":"RESIGN"}]}""")
        val backup = JSONObject("""{"records":[{"status":"NOT"},{"status":"NOT"}]}""")
        val history = OrbitAttendanceAlertPolicy.history(primary)
        assertEquals(2, history.completed)
        val entries = listOf(history, OrbitAttendanceAlertPolicy.history(null, backup),
            OrbitAttendanceAlertPolicy.history(null, null, "Y"),
            OrbitAttendanceAlertPolicy.history(JSONObject("""{"mobileSignRecordZoomVO":{"loginTime":"2026-12-10 09:30"}}""")))
        for (entry in entries) {
            val decision = Ledger(JSONObject()).evaluate(first.copy(end = now + 600_000), entry, Options(), now)
            assertTrue(decision.isSubsequentRollCall)
            assertEquals(if (entry === history) 3 else 2, decision.number)
            assertEquals(Level.NOTIFICATION, decision.level)
        }
    }

    @Test fun observedWithoutAlertCountsAndLedgerSurvivesRestart() {
        val data = JSONObject()
        val later = first.copy(end = now + 600_000)
        assertEquals(Level.NONE, Ledger(data).evaluate(later, History(), Options(), now).level)
        val second = later.copy(id = "b")
        assertEquals(Level.STRONG, Ledger(data).evaluate(second, History(), Options(false, true), now).level)
        val restarted = Ledger(JSONObject(data.toString()))
        assertEquals(Level.NONE, restarted.evaluate(second, History(2), Options(), now).level)
        assertEquals(3, restarted.evaluate(later.copy(id = "c"), History(), Options(), now).number)
        assertEquals(Level.NONE, restarted.evaluate(later.copy(lessonId = 8), History(), Options(), now).level)
    }

    @Test fun independentAlertLevels() {
        for (a in listOf(false, true)) for (b in listOf(false, true)) {
            val options = Options(a, b)
            assertEquals(if (a) Level.STRONG else Level.NOTIFICATION,
                Ledger(JSONObject()).evaluate(first, History(), options, now).level)
            assertEquals(if (b) Level.STRONG else Level.NOTIFICATION,
                Ledger(JSONObject()).evaluate(first.copy(end = now + 600_000), History(1,1), options, now).level)
        }
    }

    @Test fun firstObservationCanAlreadyBeSigned() {
        val ledger = Ledger(JSONObject())
        ledger.evaluate(first.copy(status = "SIGNED"), History(), Options(), now)
        assertEquals(Level.NONE, ledger.evaluate(first, History(), Options(), now).level)
        val second = ledger.evaluate(first.copy(id = "b", end = now + 600_000), History(), Options(), now)
        assertEquals(2, second.number)
        assertEquals(Level.NOTIFICATION, second.level)
    }

    @Test fun expiredTokenIsTerminalAndOutageIsNot() {
        for (code in listOf(401, 302)) assertThrows(OrbitAttendanceAlertPolicy.TokenExpired::class.java) {
            OrbitAttendanceAlertPolicy.model(code, "")
        }
        assertThrows(OrbitAttendanceAlertPolicy.TokenExpired::class.java) {
            OrbitAttendanceAlertPolicy.model(200, """{"success":false,"errorCode":"ERRCODE_ACCESS_CARD_IS_INVALID_OR_EXPIRED"}""")
        }
        assertFalse(runCatching { OrbitAttendanceAlertPolicy.model(500, "{}") }.exceptionOrNull()
            is OrbitAttendanceAlertPolicy.TokenExpired)
    }
}
