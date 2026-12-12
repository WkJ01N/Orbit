package com.must.orbit.orbit

import android.app.Service
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import java.io.IOException
import java.net.URL
import java.util.UUID
import java.util.concurrent.Executors
import javax.net.ssl.HttpsURLConnection

/** Lives in :attendance. No Flutter engine, credentials, CAS login or sign-in endpoint. */
class OrbitAttendanceMonitorService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var wake: PowerManager.WakeLock? = null
    @Volatile private var current: OrbitAttendanceScheduler.Plan? = null
    @Volatile private var connection: HttpsURLConnection? = null
    private var lastHistory: Pair<String, OrbitAttendanceAlertPolicy.History>? = null
    private var lastPoll = 0L
    private val close = Runnable {
        stopMonitoring()
        stopSelf()
    }

    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val plan = runCatching { OrbitAttendanceScheduler.plan(this) }.getOrNull()
        val remaining = (plan?.end ?: 0L) - System.currentTimeMillis()
        if (plan == null || remaining <= 0) {
            close.run()
            return START_NOT_STICKY
        }
        try {
            startForeground(OrbitAttendanceNotifications.statusId, OrbitAttendanceNotifications.status(this, plan.labels))
            val old = current
            if (old?.revision == plan.revision && old.end == plan.end && intent == null) return START_STICKY
            current = plan
            handler.removeCallbacksAndMessages(null)
            wake?.let { if (it.isHeld) it.release() }
            wake = getSystemService(PowerManager::class.java).newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK, "Orbit:Attendance").apply {
                setReferenceCounted(false)
                acquire(remaining)
            }
            handler.postDelayed(close, remaining)
            if (old?.token != plan.token) lastPoll = 0L
            val delay = if (lastPoll == 0L) 0L else (lastPoll + 25_000 - SystemClock.elapsedRealtime()).coerceAtLeast(0)
            handler.postDelayed({ poll(plan) }, delay)
        } catch (_: Exception) {
            close.run()
            return START_NOT_STICKY
        }
        return START_STICKY
    }

    private fun active(plan: OrbitAttendanceScheduler.Plan) =
        current === plan && System.currentTimeMillis() < plan.end

    private fun poll(plan: OrbitAttendanceScheduler.Plan) {
        if (!active(plan)) return
        lastPoll = SystemClock.elapsedRealtime()
        worker.execute {
            try {
                val record = OrbitAttendanceAlertPolicy.record(get(plan, "/sign-records/users"))
                val received = System.currentTimeMillis()
                val pending = record.pending(record.serverTime.takeIf { it > 0 } ?: received)
                val history = if (pending && record.lessonId > 0) {
                    val key = plan.revision + ":" + record.key
                    lastHistory?.takeIf { it.first == key }?.second ?: history(plan, record.lessonId)?.also {
                        lastHistory = key to it
                    }
                } else null
                if (active(plan)) OrbitAttendanceScheduler.observe(this, null, plan.revision, record,
                    history ?: OrbitAttendanceAlertPolicy.History(), received)
            } catch (_: OrbitAttendanceAlertPolicy.TokenExpired) {
                if (current === plan) {
                    runCatching { OrbitAttendanceScheduler.expired(this, plan) }
                    handler.post { if (current === plan) close.run() }
                }
                return@execute
            } catch (_: Exception) {
                // A transient failure is not evidence that a pending sign ended.
            }
            if (active(plan)) handler.post {
                if (active(plan)) handler.postDelayed({ poll(plan) },
                    (lastPoll + 25_000 - SystemClock.elapsedRealtime()).coerceAtLeast(0))
            }
        }
    }

    private fun history(plan: OrbitAttendanceScheduler.Plan, lesson: Long): OrbitAttendanceAlertPolicy.History? {
        var received = false
        fun optional(path: String): Any? = try {
            get(plan, path).also { received = true }
        } catch (expired: OrbitAttendanceAlertPolicy.TokenExpired) {
            throw expired
        } catch (_: Exception) { null }
        val primary = optional("/sign-records/student-mobiles/lesson-zooms/$lesson/")
        val backup = if (OrbitAttendanceAlertPolicy.history(primary).count == 0)
            optional("/sign-records/lessons/$lesson/users") else null
        val hasRows = received
        val teacher = optional("/sign-statistics/$lesson/teacher-resign")
        val result = OrbitAttendanceAlertPolicy.history(primary, backup, teacher)
        return result.takeIf { hasRows || result.teacher }
    }

    private fun get(plan: OrbitAttendanceScheduler.Plan, path: String): Any? {
        if (!active(plan)) throw IOException()
        val nonce = UUID.randomUUID().toString()
        val signature = OrbitAttendanceAlertPolicy.signature(mapOf("lang" to "zh_MO", "nonce" to nonce))
        val url = URL("https://api.must.edu.mo/classtimetable-coes$path?lang=zh_MO&nonce=$nonce&signature=$signature")
        val http = url.openConnection() as HttpsURLConnection
        connection = http
        try {
            http.requestMethod = "GET"
            http.instanceFollowRedirects = false
            http.useCaches = false
            http.connectTimeout = 5000
            http.readTimeout = 6000
            http.setRequestProperty("Authorization", plan.token)
            http.setRequestProperty("Accept", "application/json")
            http.setRequestProperty("User-Agent", "okhttp/4.9.0")
            if (!active(plan)) throw IOException()
            val code = http.responseCode
            val input = if (code in 200..299) http.inputStream else http.errorStream
            val body = input?.bufferedReader(Charsets.UTF_8)?.use { reader ->
                val buffer = CharArray(4096)
                val output = StringBuilder()
                while (active(plan)) {
                    val n = reader.read(buffer)
                    if (n < 0) break
                    if (output.length + n > 1_048_576) throw IOException()
                    output.append(buffer, 0, n)
                }
                output.toString()
            }.orEmpty()
            return OrbitAttendanceAlertPolicy.model(code, body)
        } finally {
            connection = null
            http.disconnect()
        }
    }

    private fun stopMonitoring() {
        current = null
        handler.removeCallbacksAndMessages(null)
        connection?.disconnect()
        wake?.let { if (it.isHeld) it.release() }
        wake = null
        stopForeground(STOP_FOREGROUND_REMOVE)
    }

    override fun onDestroy() {
        stopMonitoring()
        worker.shutdownNow()
        super.onDestroy()
    }
}
