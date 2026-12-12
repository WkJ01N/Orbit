package com.must.orbit.orbit

import android.content.Context
import android.util.Log
import java.io.File
import java.io.RandomAccessFile
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

data class OrbitReminderRecord(
    val alarmId: Int,
    val notificationId: Int,
    val fireAtMillis: Long,
    val title: String,
    val body: String,
    val bigText: String?,
    val payload: String,
    val channelName: String,
    val channelDescription: String,
    val restoreOnReboot: Boolean,
    val metadata: String = "{}",
) {
    /** A delayed/retried DDL still identifies the originally scheduled instant. */
    fun originalFireAtMillis(): Long {
        val meta = JSONObject(metadata)
        return meta.optLong("originalFireAtMillis").takeIf { it > 0 }
            ?: listOf("originalFireAt", "fireAt").firstNotNullOfOrNull { key ->
                // Legacy local DDL strings lack a zone. The stored epoch is authoritative.
                runCatching { java.time.OffsetDateTime.parse(meta.optString(key)).toInstant().toEpochMilli() }.getOrNull()
            } ?: fireAtMillis
    }

    fun toJson(): JSONObject = JSONObject().apply {
        put("alarmId", alarmId)
        put("notificationId", notificationId)
        put("fireAtMillis", fireAtMillis)
        put("title", title)
        put("body", body)
        put("bigText", bigText)
        put("payload", payload)
        put("channelName", channelName)
        put("channelDescription", channelDescription)
        put("restoreOnReboot", restoreOnReboot)
        put("metadata", metadata)
    }

    companion object {
        fun fromJson(json: JSONObject): OrbitReminderRecord = OrbitReminderRecord(
            alarmId = json.getInt("alarmId"),
            notificationId = json.getInt("notificationId"),
            fireAtMillis = json.getLong("fireAtMillis"),
            title = json.getString("title"),
            body = json.getString("body"),
            bigText = if (json.isNull("bigText")) null else json.getString("bigText"),
            payload = json.getString("payload"),
            channelName = json.getString("channelName"),
            channelDescription = json.getString("channelDescription"),
            restoreOnReboot = json.optBoolean("restoreOnReboot", true),
            metadata = json.optString("metadata", "{}"),
        )
    }
}

object OrbitReminderStore {
    private const val SCHEMA_VERSION = 3

    // A transaction protects individual rows, but cannot span AlarmManager IPC.
    // Serialize whole plan changes (also across processes) without locking the
    // ledger, player state or a SQLite writer while calling Android services.
    private val planLock = Any()
    internal fun <T> withPlanLock(context: Context, block: () -> T): T {
        if (Thread.holdsLock(planLock)) return block()
        return synchronized(planLock) {
            RandomAccessFile(File(context.filesDir, "orbit_reminders.lock"), "rw").use { file ->
                file.channel.lock().use { block() }
            }
        }
    }

    private fun decodeRecord(raw: String): OrbitReminderRecord? = try {
        OrbitReminderRecord.fromJson(JSONObject(raw)).also { JSONObject(it.metadata) }
    } catch (_: JSONException) {
        // Never let a single malformed legacy row disable every other alarm.
        Log.w("OrbitReminders", "Invalid reminder record")
        null
    }

    private val legacyMetadataKeys = listOf(
        "database_path", "catchup_label", "catchup_notice", "original_label",
        "delivered_label", "channel_name", "channel_description",
        "schedule_failure", "strong_degraded",
    )

    private fun open(context: Context): android.database.sqlite.SQLiteDatabase {
        val file = context.getDatabasePath("orbit_native_reminders.db")
        file.parentFile?.mkdirs()
        val db = android.database.sqlite.SQLiteDatabase.openDatabase(
            file.path, null, android.database.sqlite.SQLiteDatabase.CREATE_IF_NECESSARY or
                android.database.sqlite.SQLiteDatabase.ENABLE_WRITE_AHEAD_LOGGING,
        )
        try {
            db.rawQuery("PRAGMA busy_timeout = 5000", null).use { it.moveToFirst() }
            if (db.version < SCHEMA_VERSION) {
                db.beginTransaction()
                try {
                    db.execSQL("CREATE TABLE IF NOT EXISTS records(id INTEGER PRIMARY KEY, fire_at INTEGER NOT NULL DEFAULT 0, record TEXT NOT NULL)")
                    val columns = buildSet {
                        db.rawQuery("PRAGMA table_info(records)", null).use { cursor ->
                            val nameIndex = cursor.getColumnIndex("name")
                            while (cursor.moveToNext()) {
                                if (nameIndex >= 0) add(cursor.getString(nameIndex))
                            }
                        }
                    }
                    if (!columns.contains("fire_at")) {
                        db.execSQL("ALTER TABLE records ADD COLUMN fire_at INTEGER NOT NULL DEFAULT 0")
                        val updates = mutableListOf<Pair<Int, Long>>()
                        db.rawQuery("SELECT id, record FROM records", null).use { cursor ->
                            while (cursor.moveToNext()) {
                                val id = cursor.getInt(0)
                                val fireAt = try {
                                    JSONObject(cursor.getString(1)).optLong("fireAtMillis", 0L)
                                } catch (_: Exception) {
                                    0L
                                }
                                updates.add(id to fireAt)
                            }
                        }
                        for ((id, fireAt) in updates) {
                            db.execSQL("UPDATE records SET fire_at=? WHERE id=?", arrayOf<Any>(fireAt, id))
                        }
                    }
                    db.execSQL("CREATE INDEX IF NOT EXISTS idx_records_fire_at ON records(fire_at)")
                    db.execSQL("CREATE TABLE IF NOT EXISTS metadata(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
                    db.execSQL("CREATE TABLE IF NOT EXISTS diagnostics(timestamp INTEGER NOT NULL, stage TEXT NOT NULL, alarm_id INTEGER, reason TEXT)")
                    db.execSQL("CREATE INDEX IF NOT EXISTS diagnostics_timestamp ON diagnostics(timestamp DESC)")
                    db.execSQL("CREATE TABLE IF NOT EXISTS published_reminders(identity TEXT PRIMARY KEY)")
                    val migrated = db.rawQuery("SELECT value FROM metadata WHERE key='migrated'", null).use { it.moveToFirst() }
                    if (!migrated) {
                        val prefs = context.getSharedPreferences("orbit_native_reminders", Context.MODE_PRIVATE)
                        val raw = prefs.all["records_v1"] as? String
                        if (raw != null) {
                            val records = try { JSONArray(raw) } catch (_: JSONException) { JSONArray() }
                            for (i in 0 until records.length()) {
                                val record = records.optJSONObject(i) ?: continue
                                if (decodeRecord(record.toString()) == null) continue
                                db.execSQL(
                                    "INSERT OR IGNORE INTO records(id,fire_at,record) VALUES(?,?,?)",
                                    arrayOf<Any>(record.getInt("alarmId"), record.optLong("fireAtMillis", 0L), record.toString()),
                                )
                            }
                        }
                        db.execSQL("INSERT INTO metadata(key,value) VALUES('migrated','1')")
                    }
                    val configMigrated = db.rawQuery(
                        "SELECT value FROM metadata WHERE key='config_migrated_v1'", null,
                    ).use { it.moveToFirst() }
                    if (!configMigrated) {
                        val prefs = context.getSharedPreferences("orbit_native_reminders", Context.MODE_PRIVATE)
                        for (key in legacyMetadataKeys) {
                            (prefs.all[key] as? String)?.let { value ->
                                db.execSQL("INSERT OR IGNORE INTO metadata(key,value) VALUES(?,?)", arrayOf(key, value))
                            }
                        }
                        db.execSQL("INSERT INTO metadata(key,value) VALUES('config_migrated_v1','1')")
                    }
                    db.version = SCHEMA_VERSION
                    db.setTransactionSuccessful()
                } finally { db.endTransaction() }
            }
        } catch (error: Exception) {
            db.close()
            throw error
        }
        return db
    }

    private const val examWindowsKey = "exam_quiet_windows"

    internal fun replaceExamWindows(context: Context, raw: String) {
        OrbitExamQuietGuard.parse(raw) // Validate the complete replacement before committing.
        updateMetadata(context, mapOf(examWindowsKey to raw))
    }

    internal fun examQuietGuard(context: Context): OrbitExamQuietGuard = open(context).use { db ->
        db.rawQuery("SELECT value FROM metadata WHERE key=?", arrayOf(examWindowsKey)).use {
            OrbitExamQuietGuard.parse(if (it.moveToFirst()) it.getString(0) else "[]")
        }
    }

    /** Read afresh: SharedPreferences caches cannot synchronize the two processes. */
    fun metadata(context: Context): Map<String, String> = open(context).use { db ->
        buildMap {
            db.rawQuery("SELECT key,value FROM metadata", null).use { cursor ->
                while (cursor.moveToNext()) put(cursor.getString(0), cursor.getString(1))
            }
        }
    }

    fun updateMetadata(context: Context, values: Map<String, String?>) = open(context).use { db ->
        db.beginTransaction()
        try {
            for ((key, value) in values) {
                if (value == null) db.delete("metadata", "key=?", arrayOf(key))
                else db.execSQL("INSERT OR REPLACE INTO metadata(key,value) VALUES(?,?)", arrayOf(key, value))
            }
            db.setTransactionSuccessful()
        } finally { db.endTransaction() }
    }

    fun mutateStrong(context: Context, change: (JSONObject?) -> JSONObject?): JSONObject? =
        mutateJsonState(context, "strong_session") { current ->
            current?.let { OrbitStrongReminderService.correctClock(it) }
            change(current)?.also { OrbitStrongReminderService.correctClock(it) }
        }

    fun mutateJsonState(context: Context, key: String, change: (JSONObject?) -> JSONObject?): JSONObject? = open(context).use { db ->
        db.beginTransaction()
        try {
            val current = db.rawQuery("SELECT value FROM metadata WHERE key=?", arrayOf(key)).use { c ->
                if (!c.moveToFirst()) null else try {
                    JSONObject(c.getString(0))
                } catch (_: JSONException) {
                    Log.w("OrbitReminders", "Invalid reminder state")
                    null
                }
            }
            val before = current?.toString()
            val next = change(current)
            if (next != null && before != next.toString()) db.execSQL("INSERT OR REPLACE INTO metadata(key,value) VALUES(?,?)", arrayOf(key, next.toString()))
            db.setTransactionSuccessful()
            next
        } finally { db.endTransaction() }
    }

    fun appendDiagnostic(
        context: Context,
        stage: String,
        alarmId: Int?,
        reason: String?,
    ) = open(context).use { db ->
        db.beginTransaction()
        try {
            db.execSQL(
                "INSERT INTO diagnostics(timestamp,stage,alarm_id,reason) VALUES(?,?,?,?)",
                arrayOf<Any?>(System.currentTimeMillis(), stage.take(64), alarmId, reason?.take(96)),
            )
            // A future wall-clock timestamp must not evict every subsequent
            // diagnostic when the user corrects the device clock.
            db.execSQL(
                "DELETE FROM diagnostics WHERE rowid NOT IN (SELECT rowid FROM diagnostics ORDER BY rowid DESC LIMIT 64)",
            )
            db.setTransactionSuccessful()
        } finally { db.endTransaction() }
    }

    fun diagnostics(context: Context, limit: Int = 32): List<Map<String, Any?>> =
        open(context).use { db ->
            buildList {
                db.rawQuery(
                    "SELECT timestamp,stage,alarm_id,reason FROM diagnostics ORDER BY rowid DESC LIMIT ?",
                    arrayOf(limit.coerceIn(1, 64).toString()),
                ).use { cursor ->
                    while (cursor.moveToNext()) {
                        add(
                            mapOf(
                                "timestamp" to cursor.getLong(0),
                                "stage" to cursor.getString(1),
                                "alarmId" to if (cursor.isNull(2)) null else cursor.getInt(2),
                                "reason" to if (cursor.isNull(3)) null else cursor.getString(3),
                            ),
                        )
                    }
                }
            }
        }
    fun load(context: Context): MutableMap<Int,OrbitReminderRecord> = open(context).use { db ->
        val result = mutableMapOf<Int,OrbitReminderRecord>()
        db.rawQuery("SELECT record FROM records", null).use { cursor ->
            while(cursor.moveToNext()) {
                val record = decodeRecord(cursor.getString(0)) ?: continue
                result[record.alarmId] = record
            }
        }
        result
    }
    fun get(context: Context,alarmId: Int): OrbitReminderRecord? = open(context).use { db ->
        db.rawQuery("SELECT record FROM records WHERE id=?", arrayOf(alarmId.toString())).use { cursor ->
            if (cursor.moveToFirst()) decodeRecord(cursor.getString(0)) else null
        }
    }
    fun upsert(context: Context,record: OrbitReminderRecord) = open(context).use { db ->
        db.execSQL("INSERT OR REPLACE INTO records(id,fire_at,record) VALUES(?,?,?)", arrayOf<Any>(record.alarmId,record.fireAtMillis,record.toJson().toString()))
    }
    fun upsertBatch(context: Context, records: List<OrbitReminderRecord>, remove: Collection<Int> = emptyList()) {
        if (records.isEmpty() && remove.isEmpty()) return
        open(context).use { db ->
            db.beginTransaction()
            try {
                for (id in remove) db.delete("records", "id=?", arrayOf(id.toString()))
                for (record in records) {
                    db.execSQL(
                        "INSERT OR REPLACE INTO records(id,fire_at,record) VALUES(?,?,?)",
                        arrayOf<Any>(record.alarmId, record.fireAtMillis, record.toJson().toString()),
                    )
                }
                db.setTransactionSuccessful()
            } finally { db.endTransaction() }
        }
    }
    internal fun wasPublished(context: Context, identity: String): Boolean = open(context).use { db ->
        db.rawQuery("SELECT 1 FROM published_reminders WHERE identity=?", arrayOf(identity)).use { it.moveToFirst() }
    }

    internal fun forgetPublication(context: Context, identity: String) = open(context).use { db ->
        db.delete("published_reminders", "identity=?", arrayOf(identity))
    }

    // Bound by insertion order: the user can set the clock arbitrarily far ahead and back.
    internal fun rememberPublished(context: Context, identity: String) = open(context).use { db ->
        db.beginTransaction()
        try {
            db.execSQL("INSERT OR IGNORE INTO published_reminders(identity) VALUES(?)", arrayOf(identity))
            db.execSQL("DELETE FROM published_reminders WHERE rowid <= (SELECT rowid FROM published_reminders ORDER BY rowid DESC LIMIT 1 OFFSET 2048)")
            db.setTransactionSuccessful()
        } finally { db.endTransaction() }
    }

    fun remove(context: Context,alarmId: Int) = open(context).use { db -> db.delete("records","id=?",arrayOf(alarmId.toString())) }
    fun removeBatch(context: Context, alarmIds: Collection<Int>) {
        if (alarmIds.isEmpty()) return
        open(context).use { db ->
            db.beginTransaction()
            try {
                for (alarmId in alarmIds) {
                    db.delete("records", "id=?", arrayOf(alarmId.toString()))
                }
                db.setTransactionSuccessful()
            } finally { db.endTransaction() }
        }
    }
    fun hasFutureReminders(context: Context, nowMillis: Long = System.currentTimeMillis()): Boolean =
        open(context).use { db ->
            db.rawQuery("SELECT 1 FROM records WHERE fire_at > ? LIMIT 1", arrayOf(nowMillis.toString())).use { it.moveToFirst() }
        }
    fun countFutureReminders(context: Context, nowMillis: Long = System.currentTimeMillis()): Int =
        open(context).use { db ->
            db.rawQuery("SELECT COUNT(*) FROM records WHERE fire_at > ?", arrayOf(nowMillis.toString())).use { cursor ->
                if (cursor.moveToFirst()) cursor.getInt(0) else 0
            }
        }
    fun loadEarliestFuture(context: Context, nowMillis: Long, limit: Int): List<OrbitReminderRecord> =
        open(context).use { db ->
            buildList {
                db.rawQuery(
                    "SELECT record FROM records WHERE fire_at > ? ORDER BY fire_at ASC, id ASC",
                    arrayOf(nowMillis.toString()),
                ).use { cursor ->
                    while (size < limit && cursor.moveToNext()) {
                        decodeRecord(cursor.getString(0))?.let { add(it) }
                    }
                }
            }
        }
    fun removeWhere(context: Context,predicate: (OrbitReminderRecord)->Boolean): List<OrbitReminderRecord> = open(context).use { db ->
        db.beginTransaction()
        try {
            val removed = mutableListOf<OrbitReminderRecord>()
            db.rawQuery("SELECT record FROM records",null).use { cursor ->
                while(cursor.moveToNext()) {
                    val record = decodeRecord(cursor.getString(0)) ?: continue
                    if(predicate(record)) removed.add(record)
                }
            }
            removed.forEach { db.delete("records","id=?",arrayOf(it.alarmId.toString())) }
            db.setTransactionSuccessful()
            removed
        } finally { db.endTransaction() }
    }
}
