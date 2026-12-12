package com.must.orbit.orbit

import android.app.*
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.net.Uri
import android.os.*
import org.json.JSONObject

/** One shared player; further deliveries never renew an active deadline. */
class OrbitStrongReminderService : Service() {
    companion object {
        @Volatile var active = false
            private set
        private val occurrences = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
        private const val clockDriftToleranceMillis = 3_000L

        // Both processes read these absolute timestamps. Keep them coordinated
        // across a backward clock change, without rewriting state every tick.
        internal fun correctClock(
            state: JSONObject,
            now: Long = System.currentTimeMillis(),
            elapsed: Long = SystemClock.elapsedRealtime(),
        ) {
            when (state.optString("phase")) {
                "ringing", "ready", "task", "timeout" -> Unit
                else -> return
            }
            val offset = now - elapsed
            val anchor = state.optLong("clockOffset", offset)
            val shift = offset - anchor
            if (!state.has("clockOffset") || elapsed < state.optLong("clockElapsed")) {
                // Legacy state or reboot. An old session cannot begin in the future.
                if (state.optLong("startedAt") > now + 1_000) state.put("phase", "unconfirmed")
            } else if (shift < -clockDriftToleranceMillis) {
                for (field in listOf("startedAt", "expiresAt", "roundEnd", "nextRoundAt", "prepareDeadline", "answerDeadline")) {
                    val value = state.optLong(field)
                    if (value > 0) state.put(field, value + shift)
                }
            } else if (shift <= clockDriftToleranceMillis) return
            state.put("clockOffset", offset).put("clockElapsed", elapsed)
        }
        fun acknowledge(context: Context, rule: String, session: String): Boolean {
            if (!occurrences.remove("$rule|$session") || occurrences.isNotEmpty()) return false
            if (!OrbitDeadlineStrongSession.anyActive(context)) stop(context)
            return true
        }
        fun stopTests(context: Context) { OrbitStrongSession.stopTests(context) }
        fun stop(context: Context) { requestRefresh(context) }

        // Starts issued by the UI do not own a pending-start reference in
        // :reminders. Neither may a redelivery after process death consume one.
        private fun trackStart(context: Context, intent: Intent) {
            val pid = android.os.Process.myPid()
            val process = if (Build.VERSION.SDK_INT >= 28) Application.getProcessName() else try {
                val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                manager.runningAppProcesses?.firstOrNull { it.pid == pid }?.processName
            } catch (_: SecurityException) {
                null
            }
            if (process == "${context.packageName}:reminders") {
                intent.putExtra("starterPid", pid)
                OrbitReminderProcess.lifecycle.beginServiceStart()
            }
        }

        private fun finishStart(intent: Intent?) {
            if (intent?.getIntExtra("starterPid", -1) == android.os.Process.myPid()) {
                OrbitReminderProcess.lifecycle.endServiceStart()
            }
        }

        private fun requestRefresh(context: Context): Boolean {
            // Re-evaluate both states in the service rather than stopping a
            // player that may now belong to a simultaneous course or DDL.
            val intent = Intent(context, OrbitStrongReminderService::class.java).setAction("refresh")
            trackStart(context, intent)
            try {
                if (context.startService(intent) == null)
                    throw IllegalStateException("Cannot refresh strong reminders")
                OrbitReminderDiagnostics.event("strong_refresh_requested")
                return true
            } catch(e: Exception) {
                finishStart(intent)
                // The running service polls the shared state independently.
                OrbitReminderDiagnostics.failure(context, "strong_refresh", error = e)
                return false
            }
        }
        fun start(context: Context, record: OrbitReminderRecord, opened: Boolean = false): Boolean {
            // MainActivity already opened the persisted challenge. A delayed UI
            // command must never deliver its snapshot into a newer challenge.
            if (opened) return requestRefresh(context)
            val safe = OrbitExamQuietGuard.read(context).guard(record)
            if (safe !== record) {
                degradeDeadline(context, record)
                return OrbitReminderManager.postNotification(context, safe)
            }
            val intent = Intent(context, OrbitStrongReminderService::class.java)
                .putExtra("record", record.toJson().toString())
            trackStart(context, intent)
            try {
                val component = if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent) else context.startService(intent)
                if (component == null) throw IllegalStateException("Service not started")
                OrbitReminderDiagnostics.event("strong_start_requested", record.alarmId)
                return true
            } catch (e: Exception) {
                finishStart(intent)
                OrbitReminderDiagnostics.strongFailure(context, "start", record.alarmId, e)
                degradeDeadline(context, record)
                return try {
                    OrbitReminderManager.postNormalFallback(context, record)
                } catch (error: Exception) {
                    OrbitReminderDiagnostics.failure(context, "strong_fallback", record.alarmId, error)
                    false
                }
            }
        }
        private fun degradeDeadline(context: Context, record: OrbitReminderRecord) {
            try {
                OrbitDeadlineStrongSession.degrade(context, record)
            } catch (error: Exception) {
                OrbitReminderDiagnostics.failure(context, "strong_degrade", record.alarmId, error)
            }
        }
    }
    private val handler = Handler(Looper.getMainLooper())
    private val ticker = Runnable { tick() }
    private var player: MediaPlayer? = null
    private var abandonFocus: (() -> Unit)? = null
    private var vibration: Vibrator? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var nextWakeRefresh = 0L
    private var attemptedKey: String? = null
    private var foreground: OrbitReminderRecord? = null
    private var blockedSwitch: Int? = null
    private var latestStartId = 0
    private var tickFailures = 0
    private val observedSessions = mutableSetOf<String>()
    private val finalNotices = mutableMapOf<Int, Notification>()

    override fun onCreate() {
        super.onCreate()
        OrbitReminderDiagnostics.attach(this)
        OrbitReminderProcess.serviceCreated(this)
    }
    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        latestStartId = startId
        blockedSwitch = null
        finishStart(intent)
        val running = foreground != null
        var incoming: OrbitReminderRecord? = null
        try {
            if (intent != null && intent.action != "refresh" && intent.action != "stop") {
                val record = OrbitReminderRecord.fromJson(JSONObject(requireNotNull(intent.getStringExtra("record"))))
                incoming = record
                // Promotion has a short OS deadline. Never wait on either SQLite writer first.
                if (!running) promote(record)
                val safe = OrbitExamQuietGuard.read(this).guard(record)
                if (safe !== record) {
                    degradeDeadline(this, record)
                    queueOrdinary(safe)
                } else if (!OrbitReminderLedger.acknowledged(this, record)) {
                    if (OrbitDeadlineStrongSession.isDeadline(record)) {
                        OrbitDeadlineStrongSession.start(this, record)
                    } else if (OrbitStrongSession.isActive(OrbitStrongSession.start(this, record))) {
                        val meta = JSONObject(record.metadata)
                        val rule = meta.optString("ruleId")
                        occurrences.add(if (rule.isNotEmpty() && rule != "null") "$rule|${meta.optString("sessionId")}" else "@builtin|${record.payload}")
                    }
                }
            }
        } catch (error: Exception) {
            if (!running) stopSelfResult(startId)
            if (!running && incoming != null && foreground == null) {
                OrbitReminderDiagnostics.strongFailure(this, "foreground", incoming.alarmId, error)
            } else {
                OrbitReminderDiagnostics.failure(this, "strong_service", error = error)
            }
            if (!running) removeForeground()
            incoming?.let {
                degradeDeadline(this, it)
                recover(it)
            }
            if (!running) return START_NOT_STICKY
        }
        // A previous stopSelfResult may have lost a race with this command.
        // Always resume polling, even for a duplicate, stale or rejected command.
        handler.removeCallbacks(ticker)
        return if (tick()) START_STICKY else START_NOT_STICKY
    }

    private fun promote(record: OrbitReminderRecord) {
        val notification = checkNotNull(OrbitReminderManager.buildNotification(this, record)) { "Notification blocked" }
        startForeground(record.notificationId, notification)
        val first = foreground == null
        foreground = record
        active = true
        if (first) {
            safely("strong_clear_failure") { OrbitReminderStore.updateMetadata(this, mapOf("strong_degraded" to null)) }
            safely("strong_wake_create") {
                val power = getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Orbit:StrongReminder")
                    .apply { setReferenceCounted(false) }
            }
        }
    }

    private fun recover(record: OrbitReminderRecord) = safely("strong_service_fallback") {
        OrbitReminderManager.recoverNormalFallback(this, record)
    }

    private inline fun safely(stage: String, operation: () -> Unit) {
        try {
            operation()
        } catch (error: Exception) {
            OrbitReminderDiagnostics.failure(this, stage, error = error)
        }
    }
    private fun terminalNotice(record: OrbitReminderRecord) = safely("strong_terminal") {
        OrbitReminderManager.buildNotification(this, record, terminal = true)?.let {
            val locale = OrbitNativeLocale.fromTag(JSONObject(record.metadata).optString("localeTag")) ?: OrbitNativeLocale.EN
            val label = locale.pick("Not confirmed", "未确认", "未確認")
            val notice=Notification.Builder.recoverBuilder(this,it)
                .setContentTitle(locale.withDetail(record.title, label)).setContentText(record.body)
                .setStyle(Notification.BigTextStyle().bigText(record.body)).setDeleteIntent(null)
                .setActions(*emptyArray<Notification.Action>()).setSound(null).setVibrate(null).build()
            finalNotices[record.notificationId] = notice
        }
    }

    private fun postFinalNotices() {
        if (finalNotices.isEmpty()) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val entries = finalNotices.iterator()
        for ((id, notice) in entries) {
            if (id == foreground?.notificationId) continue
            safely("strong_terminal_post") { manager.notify(id, notice) }
            entries.remove()
        }
    }

    private fun queueOrdinary(record: OrbitReminderRecord) = safely("exam_notification") {
        OrbitReminderManager.buildNotification(this, record)?.let {
            finalNotices[record.notificationId] = it
        }
    }

    private fun tick(): Boolean {
        try {
            val guard = OrbitExamQuietGuard.read(this)
            val at = System.currentTimeMillis()
            if (foreground?.payload != OrbitExamQuietGuard.TEST && guard.overlaps(at, at)) mute()
            val quiet = mutableListOf<OrbitReminderRecord>()
            val course = OrbitStrongSession.playbackState(this, guard, quiet)
            var deadlines = OrbitDeadlineStrongSession.states(this) { guard.quietActive(it, quiet) }
            if (quiet.isNotEmpty()) {
                mute()
                quiet.forEach(::queueOrdinary)
            }
            if (OrbitDeadlineStrongSession.foreground(this)) {
                OrbitDeadlineStrongSession.open(this, refreshPlayer = false)
                deadlines = OrbitDeadlineStrongSession.states(this)
            }
            val activeCourse = course?.takeIf(OrbitStrongSession::isActive)
            val activeDeadlines = deadlines.filter(OrbitDeadlineStrongSession::active)
            // Expired records stay in the store for deduplication. Only announce
            // transitions observed by this player, never last week's sessions.
            if (course != null && course.optString("phase") == "unconfirmed" && observedSessions.remove(course.getString("id"))) {
                val records = course.getJSONArray("records")
                for (i in 0 until records.length()) terminalNotice(OrbitReminderRecord.fromJson(records.getJSONObject(i)))
            }
            for (s in deadlines) {
                if (s.optString("phase") == "unconfirmed" && observedSessions.remove(s.getString("id"))) {
                    terminalNotice(OrbitReminderRecord.fromJson(s.getJSONObject("record")))
                }
            }
            observedSessions.clear()
            activeCourse?.let { observedSessions.add(it.getString("id")) }
            activeDeadlines.forEach { observedSessions.add(it.getString("id")) }

            if (activeCourse == null && activeDeadlines.isEmpty()) {
                mute()
                stopSelfResult(latestStartId)
                return false
            }
            val courseRecord = activeCourse?.let { OrbitReminderRecord.fromJson(it.getJSONArray("records").getJSONObject(0)) }
            val playingDeadline = activeDeadlines.firstOrNull(OrbitDeadlineStrongSession::shouldPlay)
            val coursePlaying = activeCourse != null && OrbitStrongSession.shouldPlay(activeCourse)
            val effective = when {
                coursePlaying -> courseRecord!!
                playingDeadline != null -> OrbitReminderRecord.fromJson(playingDeadline.getJSONObject("record"))
                else -> courseRecord ?: OrbitReminderRecord.fromJson(activeDeadlines.first().getJSONObject("record"))
            }
            if (!switchForeground(effective, activeCourse, activeDeadlines)) return false
            finalNotices.remove(effective.notificationId)
            postFinalNotices()
            val round = if (coursePlaying) activeCourse.getInt("round") else playingDeadline?.getInt("round")
            val identity = "${effective.alarmId}:${effective.fireAtMillis}:$round"
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (round == null || !OrbitReminderManager.notificationsAllowed(this, playbackChannel(effective)) ||
                manager.currentInterruptionFilter != NotificationManager.INTERRUPTION_FILTER_ALL) {
                mute()
            } else if (attemptedKey != identity) {
                mute()
                attemptedKey = identity
                play(effective)
            }
            // Renew before expiry with a non-reference-counted lock. A hung
            // service can only hold it until the short timeout.
            val now = SystemClock.elapsedRealtime()
            if (now >= nextWakeRefresh) {
                nextWakeRefresh = now + 5_000L
                safely("strong_wake_acquire") { wakeLock?.acquire(10_000L) }
            }
            tickFailures = 0
        } catch (error: Exception) {
            mute()
            OrbitReminderDiagnostics.failure(this, "strong_tick", error = error)
            if (++tickFailures >= 3) {
                val record = foreground
                removeForeground()
                record?.let { recover(it) }
                stopSelfResult(latestStartId)
                return false
            }
        }
        handler.postDelayed(ticker, 250)
        return true
    }

    private fun switchForeground(
        effective: OrbitReminderRecord,
        course: JSONObject?,
        deadlines: List<JSONObject>,
    ): Boolean {
        val old = foreground
        if (old != null && old.notificationId == effective.notificationId && old.fireAtMillis == effective.fireAtMillis) return true
        val records = course?.optJSONArray("records")
        val oldActive = old != null && (
            (records != null && (0 until records.length()).any { records.getJSONObject(it).getInt("notificationId") == old.notificationId }) ||
                deadlines.any { it.getJSONObject("record").getInt("notificationId") == old.notificationId }
            )
        if (oldActive && blockedSwitch == effective.notificationId) return true
        try {
            promote(effective)
            blockedSwitch = null
        } catch (error: Exception) {
            OrbitReminderDiagnostics.strongFailure(this, "foreground", effective.alarmId, error)
            if (oldActive) {
                // Keep the working foreground and avoid retrying a denied IPC every 250 ms.
                blockedSwitch = effective.notificationId
                return true
            }
            mute()
            removeForeground()
            degradeDeadline(this, effective)
            recover(effective)
            stopSelfResult(latestStartId)
            return false
        }
        if (old != null && old.notificationId != effective.notificationId) safely("strong_previous") {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            // Android may remove the old foreground notification on replacement.
            if (oldActive) OrbitReminderManager.buildNotification(this, old)?.let { manager.notify(old.notificationId, it) }
            else manager.cancel(old.notificationId)
        }
        return true
    }

    private fun releaseAudio() {
        val previous = player
        val abandon = abandonFocus
        player = null
        abandonFocus = null
        safely("strong_player_release") { previous?.release() }
        safely("strong_focus_release") { abandon?.invoke() }
    }

    private fun mute() {
        attemptedKey = null
        releaseAudio()
        safely("strong_vibrate_cancel") { vibration?.cancel() }
        vibration = null
    }

    @Suppress("DEPRECATION")
    private fun requestFocus(audio: AudioManager, attributes: AudioAttributes, target: MediaPlayer, record: OrbitReminderRecord): Boolean {
        val listener = AudioManager.OnAudioFocusChangeListener { change ->
            // A late loss from the previous round must never stop its successor.
            if (target === player) {
                try {
                    when (change) {
                        AudioManager.AUDIOFOCUS_LOSS -> releaseAudio()
                        AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
                        AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> if (target.isPlaying) target.pause()
                        AudioManager.AUDIOFOCUS_GAIN -> if (!target.isPlaying && canPlay(record)) target.start()
                    }
                } catch (error: Exception) {
                    releaseAudio()
                    OrbitReminderDiagnostics.failure(this, "strong_focus_change", error = error)
                }
            }
        }
        val result = if (Build.VERSION.SDK_INT >= 26) {
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(attributes)
                .setWillPauseWhenDucked(true)
                .setOnAudioFocusChangeListener(listener, handler)
                .build()
            abandonFocus = { audio.abandonAudioFocusRequest(request) }
            audio.requestAudioFocus(request)
        } else {
            abandonFocus = { audio.abandonAudioFocus(listener) }
            audio.requestAudioFocus(listener, AudioManager.STREAM_ALARM, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
        }
        return result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    private fun audioFailure(record: OrbitReminderRecord, error: Exception) {
        releaseAudio()
        OrbitReminderDiagnostics.strongFailure(this, "audio", record.alarmId, error)
        recover(record)
    }

    private fun playbackChannel(record: OrbitReminderRecord) =
        if (record.notificationId == OrbitAttendanceNotifications.alertId && JSONObject(record.metadata).optBoolean("attendance"))
            OrbitAttendanceNotifications.alertChannel else OrbitReminderManager.channelId

    private fun canPlay(record: OrbitReminderRecord): Boolean {
        if (record.payload == OrbitExamQuietGuard.TEST) return true
        val now = System.currentTimeMillis()
        return !OrbitExamQuietGuard.read(this).overlaps(now, now)
    }

    private fun play(record: OrbitReminderRecord) {
        if (!canPlay(record)) return
        val settings = JSONObject(record.metadata).optJSONObject("strong") ?: JSONObject()
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channelId = playbackChannel(record)
        val channel = if (Build.VERSION.SDK_INT >= 26) manager.getNotificationChannel(channelId) else null
        val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        if (settings.optBoolean("soundEnabled", true) && (channel == null || channel.sound != null) &&
            audio.getStreamVolume(AudioManager.STREAM_ALARM) > 0) {
            try {
                val sound = settings.optJSONObject("sound") ?: JSONObject()
                val value = sound.optString("value")
                val default = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                val uri = if (value.isEmpty()) default
                    else if (sound.optString("kind") == "file") Uri.fromFile(java.io.File(value)) else Uri.parse(value)
                val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
                val target = MediaPlayer()
                player = target
                try {
                    target.setDataSource(this, uri)
                } catch (_: Exception) {
                    target.reset()
                    target.setDataSource(this, default)
                }
                target.setAudioAttributes(attributes)
                target.isLooping = true
                target.setOnPreparedListener {
                    if (it !== player) return@setOnPreparedListener
                    try {
                        check(requestFocus(audio, attributes, it, record)) { "Audio focus denied" }
                        if (canPlay(record)) it.start() else mute()
                    } catch (error: Exception) {
                        audioFailure(record, error)
                    }
                }
                target.setOnErrorListener { failed, _, _ ->
                    if (failed === player) audioFailure(record, IllegalStateException("Alarm playback failed"))
                    true
                }
                target.prepareAsync()
            } catch (error: Exception) {
                audioFailure(record, error)
            }
        }
        if (settings.optBoolean("vibrationEnabled", true)) safely("strong_vibrate") {
            vibration = if (Build.VERSION.SDK_INT >= 31) (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
                else @Suppress("DEPRECATION") (getSystemService(Context.VIBRATOR_SERVICE) as Vibrator)
            if (Build.VERSION.SDK_INT >= 26) vibration?.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 600, 300, 600, 700), 0))
            else @Suppress("DEPRECATION") vibration?.vibrate(longArrayOf(0, 600, 300, 600, 700), 0)
        }
    }

    private fun removeForeground() {
        safely("strong_wake_release") { wakeLock?.let { if (it.isHeld) it.release() } }
        wakeLock = null
        nextWakeRefresh = 0L
        if (foreground != null) safely("strong_foreground_remove") { stopForeground(STOP_FOREGROUND_REMOVE) }
        foreground = null
        active = false
    }

    override fun onDestroy() {
        try {
            handler.removeCallbacksAndMessages(null)
            mute()
            removeForeground()
            postFinalNotices()
        } finally {
            occurrences.clear()
            try {
                super.onDestroy()
            } finally {
                OrbitReminderDiagnostics.event("strong_destroyed")
                OrbitReminderProcess.lifecycle.serviceDestroyed()
            }
        }
    }
}
