package com.must.orbit.orbit

import android.content.Context
import android.content.ComponentName
import android.content.Intent
import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.net.Uri
import android.os.PowerManager
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private var handMotion: OrbitHandMotion? = null
    private var exportResult: MethodChannel.Result? = null
    private var exportSource: java.io.File? = null
    private var ringtoneResult: MethodChannel.Result? = null
    private val preview = ReminderPreview()
    private var reminderChannel: MethodChannel? = null
    private var pendingNotificationPayload: String? = null
    private var dartHasConsumedLaunchPayload = false
    private val reminderStatusExecutor = Executors.newSingleThreadExecutor()

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        openStrongSession()
        super.onCreate(savedInstanceState)
    }
    override fun onResume() {
        super.onResume()
        handMotion?.resume()
        try { OrbitDeadlineStrongSession.visibility(this,true) } catch(e: Exception) { OrbitReminderDiagnostics.failure(this,"deadline_open",error=e) }
        openStrongSession()
    }
    override fun onPause() {
        handMotion?.pause()
        try { OrbitDeadlineStrongSession.visibility(this,false) } catch(e: Exception) { OrbitReminderDiagnostics.failure(this,"deadline_visibility",error=e) }
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        openStrongSession()
        super.onNewIntent(intent)
        setIntent(intent)
        captureNotificationPayload(intent, notifyDart = true)
    }

    private fun openStrongSession(): org.json.JSONObject? {
        val state=OrbitStrongSession.open(this)
        if (OrbitStrongSession.isActive(state)) {
            state?.optJSONArray("records")?.optJSONObject(0)?.let { raw ->
                try {
                    OrbitStrongReminderService.start(this, OrbitReminderRecord.fromJson(raw), opened = true)
                } catch (error: Exception) {
                    OrbitReminderDiagnostics.failure(this, "strong_open", error = error)
                }
            }
        }
        return state
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        handMotion = OrbitHandMotion(this, flutterEngine.dartExecutor.binaryMessenger)
        OrbitComponents.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        OrbitWemustLauncher.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        OrbitAttendanceScheduler.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        OrbitWidgets.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.must.orbit.orbit/files").setMethodCallHandler { call, result ->
            if (call.method != "exportFile") { result.notImplemented() }
            else if (exportResult != null) { result.error("busy", "Export already in progress", null) }
            else {
                try {
                    val source = java.io.File(call.argument<String>("path") ?: "").canonicalFile
                    require(source.isFile && (source.path.startsWith(cacheDir.canonicalPath + java.io.File.separator) || source.path.startsWith(filesDir.canonicalPath + java.io.File.separator))) { "Invalid export source" }
                    exportResult = result
                    exportSource = source
                    @Suppress("DEPRECATION")
                    startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "application/zip"
                        putExtra(Intent.EXTRA_TITLE, call.argument<String>("name")?.takeIf { it.matches(Regex("[A-Za-z0-9_.-]+")) } ?: "orbit-backup.orbit")
                    }, 6202)
                } catch (e: Exception) { exportResult = null; exportSource = null; result.error("export", e.message, null) }
            }
        }
        OrbitReminderDiagnostics.attach(this)
        captureNotificationPayload(intent, notifyDart = false)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            BATTERY_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isIgnoringBatteryOptimizations" -> {
                    val powerManager =
                        getSystemService(Context.POWER_SERVICE) as PowerManager
                    result.success(
                        powerManager.isIgnoringBatteryOptimizations(packageName),
                    )
                }
                else -> result.notImplemented()
            }
        }

        reminderChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            REMINDER_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "supportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())
                    "runtimeStatus" -> {
                        val config = OrbitReminderStore.metadata(this)
                        result.success(config["schedule_failure"] ?: config["strong_degraded"])
                    }
                    "reminderReliabilityStatus" -> loadReminderReliabilityStatus(result)
                    "enhancedReminderMode" ->
                        result.success(OrbitReminderKeepAliveService.isEnabled(this))
                    "setEnhancedReminderMode" -> {
                        OrbitReminderKeepAliveService.setEnabled(
                            this,
                            call.argument<Boolean>("enabled") == true,
                            mapOf(
                                "channel" to call.argument<String>("channel"),
                                "title" to call.argument<String>("title"),
                                "body" to call.argument<String>("body"),
                                "disable" to call.argument<String>("disable"),
                            ),
                        )
                        result.success(null)
                    }
                    "openAutostartSettings" -> result.success(openAutostartSettings())
                    "configureDatabase" -> {
                        val values = mutableMapOf<String, String?>(
                            "schedule_failure" to null,
                            "database_path" to call.argument<String>("path"),
                        )
                        for (key in listOf("catchup_label","catchup_notice","original_label","delivered_label","channel_name","channel_description"))
                            values[key] = call.argument<String>(key)
                        OrbitReminderStore.updateMetadata(this, values)
                        OrbitReminderDiagnostics.event("configure_database")
                        result.success(null)
                    }
                    "chooseRingtone" -> {
                        if (ringtoneResult != null) { result.error("busy", "Picker already open", null) }
                        else {
                            ringtoneResult = result
                            val picker = Intent(android.media.RingtoneManager.ACTION_RINGTONE_PICKER)
                                .putExtra(android.media.RingtoneManager.EXTRA_RINGTONE_TYPE, android.media.RingtoneManager.TYPE_ALARM)
                                .putExtra(android.media.RingtoneManager.EXTRA_RINGTONE_SHOW_SILENT, false)
                            @Suppress("DEPRECATION")
                            startActivityForResult(picker, 6201)
                        }
                    }
                    "previewSound" -> {
                        val value = call.argument<String>("value").orEmpty()
                        val uri = when {
                            value.isEmpty() -> RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                            call.argument<String>("kind") == "file" -> Uri.fromFile(java.io.File(value))
                            else -> Uri.parse(value)
                        }
                        preview.play(this, uri, result)
                    }
                    "validateAudio" -> {
                        val retriever=android.media.MediaMetadataRetriever()
                        try {
                            retriever.setDataSource(call.argument<String>("path"))
                            val duration=retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0
                            val hasAudio=retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO)
                            if(duration<=0 || hasAudio!="yes")result.error("audio_type","Invalid audio",null) else result.success(null)
                        }catch(e: Exception){result.error("audio_type",e.message,null)}
                        finally { retriever.release() }
                    }
                    "resolveReminderSound" -> {
                        try {
                            val name=call.argument<String>("name") ?: ""
                            val manager=android.media.RingtoneManager(this).apply { setType(android.media.RingtoneManager.TYPE_ALARM) }
                            val matches=mutableListOf<android.net.Uri>()
                            manager.cursor.use { cursor ->
                                while(cursor.moveToNext()) {
                                    val uri=manager.getRingtoneUri(cursor.position)
                                    if(android.media.RingtoneManager.getRingtone(this,uri)?.getTitle(this)==name) matches.add(uri)
                                }
                            }
                            result.success(if(matches.size==1) mapOf("kind" to "system", "value" to matches[0].toString(), "name" to name) else null)
                        } catch(e: Exception) { result.success(null) }
                    }
                    "updateDirectory" -> result.success(java.io.File(getExternalFilesDir(null), "updates").absolutePath)
                    "inspectUpdate" -> {
                        try {
                            result.success(OrbitUpdateInspector.inspect(this,call.argument<String>("path") ?: ""))
                        } catch (e: Exception) { result.error("update_inspection",e.message,null) }
                    }
                    "installUpdate" -> {
                        try {
                            val directory=java.io.File(getExternalFilesDir(null),"updates").canonicalFile
                            val file=java.io.File(call.argument<String>("path") ?: "").canonicalFile
                            require(file.parentFile==directory && file.extension=="apk" && file.isFile) { "Invalid update package" }
                            val info = OrbitUpdateInspector.inspect(this,file.path)
                            require((info["versionCode"] as Long) >= (info["installedVersionCode"] as Long)) { "Downgrade requires backup and manual reinstall" }
                            if(Build.VERSION.SDK_INT>=26 && !packageManager.canRequestPackageInstalls()) {
                                startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                                result.error("install_permission", "Allow Orbit to install apps, then return and tap Install again.", null)
                            } else {
                                val uri=androidx.core.content.FileProvider.getUriForFile(this,"$packageName.updates",file)
                                startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri,"application/vnd.android.package-archive").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
                                result.success(null)
                            }
                        } catch(e: Exception) { result.error("install_update",e.message,null) }
                    }
                    "deadlineStrongOpen" -> {
                        try { result.success(if (OrbitDeadlineStrongSession.foreground(this)) OrbitDeadlineStrongSession.open(this).toString() else null) }
                        catch(e: Exception) { result.error("deadline_open",e.message,null) }
                    }
                    "deadlineStrongEventsHandled" -> {
                        try { result.success(OrbitDeadlineStrongSession.eventsHandled(this,(call.argument<List<String>>("ids") ?: emptyList()).toSet()).toString()) }
                        catch(e: Exception) { result.error("deadline_events",e.message,null) }
                    }
                    "strongExamWindows" -> {
                        try {
                            OrbitReminderStore.replaceExamWindows(this, call.arguments as String)
                            result.success(null)
                        } catch (e: Exception) { result.error("exam_windows", e.message, null) }
                    }
                    "deadlineStrongReconcile" -> {
                        try {
                            val array=org.json.JSONArray(call.arguments as String)
                            OrbitDeadlineStrongSession.reconcile(this,(0 until array.length()).map { array.getString(it) }.toSet())
                            result.success(null)
                        } catch(e: Exception) { result.error("deadline_reconcile",e.message,null) }
                    }
                    "strongLeave" -> result.success(OrbitStrongSession.leave(this)?.toString())
                    "strongState" -> result.success(OrbitStrongSession.state(this)?.toString())
                    "strongOpen" -> result.success(openStrongSession()?.toString())
                    "strongBegin", "strongAnswer", "strongEmergency" -> {
                        val args = call.arguments as? Map<*, *>
                        val id = args?.get("sessionId")
                        if ((call.arguments != null && args == null) || (id != null && id !is String)) {
                            result.error("strong_arguments", "Invalid challenge arguments", null)
                        } else {
                            val sessionId = id as? String
                            val input = OrbitStrongTasks.parseAnswer(args?.get("answer"))
                            when {
                                call.method == "strongBegin" -> result.success(OrbitStrongSession.begin(this, sessionId)?.toString())
                                call.method == "strongEmergency" -> result.success(OrbitStrongSession.emergency(this, sessionId)?.toString())
                                input != null -> result.success(OrbitStrongSession.answer(this, input, sessionId)?.toString())
                                else -> result.error("strong_arguments", "Invalid challenge answer", null)
                            }
                        }
                    }
                    "stopPreview" -> {
                        preview.stop()
                        result.success(null)
                    }
                    "initialize", "ensureMaintenanceAlarm" -> {
                        OrbitReminderManager.ensureMaintenanceAlarm(this)
                        result.success(null)
                    }
                    "showStrongTest" -> {
                        try {
                            val record = OrbitReminderRecord.fromJson(org.json.JSONObject(call.arguments as Map<*, *>))
                            result.success(OrbitReminderManager.postNotification(this, record))
                        } catch (error: Exception) { result.error("strong_test", error.message, null) }
                    }
                    "stopStrongTests" -> {
                        OrbitStrongReminderService.stopTests(this)
                        result.success(null)
                    }
                    "scheduleReminder" -> scheduleReminderAsync(call.arguments, result)
                    "scheduleRemindersBatch" -> scheduleRemindersBatchAsync(call.arguments, result)
                    "cancelReminder" -> {
                        val alarmId = call.argument<Int>("alarmId") ?: -1
                        reminderStatusExecutor.execute {
                            try {
                                OrbitReminderManager.cancel(this, alarmId)
                                runOnUiThread { result.success(null) }
                            } catch (error: Exception) {
                                runOnUiThread { result.error("cancel_failed", error.message, null) }
                            }
                        }
                    }
                    "cancelCourseReminders" -> {
                        reminderStatusExecutor.execute {
                            try {
                                OrbitReminderManager.cancelCourseReminders(this)
                                runOnUiThread { result.success(null) }
                            } catch (error: Exception) {
                                runOnUiThread { result.error("cancel_failed", error.message, null) }
                            }
                        }
                    }
                    "pendingCourseReminderCount" -> {
                        reminderStatusExecutor.execute {
                            try {
                                val count = OrbitReminderManager.pendingCourseReminderCount(this)
                                runOnUiThread { result.success(count) }
                            } catch (error: Exception) {
                                runOnUiThread { result.error("pending_failed", error.message, null) }
                            }
                        }
                    }
                    "containsReminder" -> {
                        val alarmId = call.argument<Int>("alarmId") ?: -1
                        reminderStatusExecutor.execute {
                            try {
                                val contains = OrbitReminderManager.contains(this, alarmId)
                                runOnUiThread { result.success(contains) }
                            } catch (error: Exception) {
                                runOnUiThread { result.error("contains_failed", error.message, null) }
                            }
                        }
                    }
                    "consumeLaunchPayload" -> {
                        dartHasConsumedLaunchPayload = true
                        result.success(pendingNotificationPayload)
                        pendingNotificationPayload = null
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun parseReminderRecord(values: Map<*, *>): OrbitReminderRecord =
        OrbitReminderRecord(
            alarmId = (values["alarmId"] as Number).toInt(),
            notificationId = (values["notificationId"] as Number).toInt(),
            fireAtMillis = (values["fireAtMillis"] as Number).toLong(),
            title = values["title"] as String,
            body = values["body"] as String,
            bigText = values["bigText"] as String?,
            payload = values["payload"] as String,
            channelName = values["channelName"] as String,
            channelDescription = values["channelDescription"] as String,
            restoreOnReboot = values["restoreOnReboot"] as? Boolean ?: true,
            metadata = values["metadata"] as? String ?: "{}",
        )

    private fun scheduleReminderAsync(arguments: Any?, result: MethodChannel.Result) {
        val values = arguments as? Map<*, *> ?: run {
            result.error("invalid_arguments", "Reminder arguments are missing", null)
            return
        }
        reminderStatusExecutor.execute {
            try {
                val record = parseReminderRecord(values)
                val scheduleResult = OrbitReminderManager.schedule(
                    this,
                    record,
                    exactPreferred = values["exactPreferred"] as? Boolean ?: true,
                    allowInexactFallback = values["allowInexactFallback"] as? Boolean ?: true,
                )
                runOnUiThread {
                    result.success(
                        mapOf(
                            "scheduled" to scheduleResult.scheduled,
                            "usedInexactFallback" to scheduleResult.usedInexactFallback,
                        ),
                    )
                }
            } catch (error: Exception) {
                runOnUiThread { result.error("schedule_failed", error.message, null) }
            }
        }
    }

    private fun scheduleRemindersBatchAsync(arguments: Any?, result: MethodChannel.Result) {
        val values = arguments as? Map<*, *> ?: run {
            result.error("invalid_arguments", "Reminder batch arguments are missing", null)
            return
        }
        val rawItems = values["items"] as? List<*> ?: run {
            result.error("invalid_arguments", "Reminder batch items are missing", null)
            return
        }
        val exactPreferred = values["exactPreferred"] as? Boolean ?: true
        val allowInexactFallback = values["allowInexactFallback"] as? Boolean ?: true
        reminderStatusExecutor.execute {
            try {
                val records = rawItems.map { item ->
                    parseReminderRecord(
                        item as? Map<*, *>
                            ?: throw IllegalArgumentException("Invalid reminder item"),
                    )
                }
                val batch = OrbitReminderManager.scheduleBatch(
                    this,
                    records,
                    exactPreferred = exactPreferred,
                    allowInexactFallback = allowInexactFallback,
                )
                runOnUiThread {
                    result.success(
                        mapOf(
                            "scheduled" to batch.scheduled,
                            "armed" to batch.armed,
                            "failed" to batch.failed,
                            "usedInexactFallback" to batch.usedInexactFallback,
                            "scheduledNotificationIds" to batch.scheduledNotificationIds,
                        ),
                    )
                }
            } catch (error: Exception) {
                runOnUiThread { result.error("schedule_batch_failed", error.message, null) }
            }
        }
    }

    private fun loadReminderReliabilityStatus(result: MethodChannel.Result) {
        reminderStatusExecutor.execute {
            try {
                val status = reminderReliabilityStatus()
                runOnUiThread { result.success(status) }
            } catch (error: Exception) {
                runOnUiThread {
                    result.error(
                        "reliability_status_failed",
                        error.message ?: error.javaClass.simpleName,
                        null,
                    )
                }
            }
        }
    }

    private fun reminderReliabilityStatus(): Map<String, Any?> {
        OrbitReminderManager.pruneExpiredRecords(this)
        val now = System.currentTimeMillis()
        val records = OrbitReminderStore.load(this).values
        val futureRecords = records.filter { it.fireAtMillis > now }
        val registered = futureRecords.count {
            OrbitReminderManager.hasPendingAlarm(this, it.alarmId)
        }
        val exit = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val manager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            manager.getHistoricalProcessExitReasons(packageName, 0, 8).firstOrNull()
        } else null
        val description = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            exit?.description?.toString()
        } else null
        val forcedStop = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            exit?.reason == ApplicationExitInfo.REASON_USER_REQUESTED &&
                (description?.contains("force stop", ignoreCase = true) == true ||
                    description?.contains("single-cleaner", ignoreCase = true) == true ||
                    description?.contains("stop ", ignoreCase = true) == true)
        } else false
        return mapOf(
            "enhancedMode" to OrbitReminderKeepAliveService.isEnabled(this),
            "storedReminderCount" to futureRecords.size,
            "registeredReminderCount" to registered,
            "forcedStopDetected" to forcedStop,
            "exitTimestamp" to if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) exit?.timestamp else null,
            "exitReason" to if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) exit?.reason else null,
            "exitDescription" to description?.take(160),
            "events" to OrbitReminderStore.diagnostics(this),
        )
    }

    override fun onDestroy() {
        preview.stop()
        handMotion?.dispose()
        handMotion = null
        reminderStatusExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun openAutostartSettings(): Boolean {
        val candidates = listOf(
            ComponentName(
                "com.vivo.permissionmanager",
                "com.vivo.permissionmanager.activity.BgStartUpManagerActivity",
            ),
            ComponentName(
                "com.iqoo.secure",
                "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager",
            ),
            ComponentName(
                "com.vivo.permissionmanager",
                "com.vivo.permissionmanager.activity.PurviewTabActivity",
            ),
        )
        for (component in candidates) {
            try {
                startActivity(Intent().setComponent(component))
                return true
            } catch (_: Exception) { }
        }
        return try {
            startActivity(
                Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:$packageName"),
                ),
            )
            false
        } catch (_: Exception) {
            false
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == 6202) {
            val result = exportResult
            val source = exportSource
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null || source == null) {
                exportResult = null; exportSource = null
                result?.success(false)
            } else {
                Thread {
                    try {
                        source.inputStream().use { input ->
                            (contentResolver.openOutputStream(uri, "w") ?: throw java.io.IOException("Cannot open document")).use { output -> input.copyTo(output, 64 * 1024) }
                        }
                        require(uri.authority != "$packageName.updates") { "Choose a persistent document location" }
                        val expected = java.security.MessageDigest.getInstance("SHA-256")
                        source.inputStream().use { input -> val buffer = ByteArray(65536); while (true) { val n = input.read(buffer); if (n < 0) break; expected.update(buffer,0,n) } }
                        val actual = java.security.MessageDigest.getInstance("SHA-256")
                        (contentResolver.openInputStream(uri) ?: throw java.io.IOException("Cannot verify document")).use { input -> val buffer = ByteArray(65536); while (true) { val n = input.read(buffer); if (n < 0) break; actual.update(buffer,0,n) } }
                        require(expected.digest().contentEquals(actual.digest())) { "Export verification failed" }
                        runOnUiThread { exportResult = null; exportSource = null; result?.success(true) }
                    } catch (e: Exception) {
                        try { contentResolver.delete(uri, null, null) } catch (_: Exception) { }
                        runOnUiThread { exportResult = null; exportSource = null; result?.error("export", e.message, null) }
                    }
                }.start()
            }
        }
        if (requestCode == 6201) {
            @Suppress("DEPRECATION")
            val uri = data?.getParcelableExtra<android.net.Uri>(android.media.RingtoneManager.EXTRA_RINGTONE_PICKED_URI)
            ringtoneResult?.success(if (resultCode == RESULT_OK && uri != null)
                mapOf("kind" to "system", "value" to uri.toString(), "name" to android.media.RingtoneManager.getRingtone(this, uri)?.getTitle(this)) else null)
            ringtoneResult = null
        }
    }

    private fun captureNotificationPayload(intent: Intent?, notifyDart: Boolean) {
        val payload = intent?.getStringExtra(OrbitReminderManager.payloadExtra) ?: return
        intent.removeExtra(OrbitReminderManager.payloadExtra)
        // Until Dart attaches, keep the latest launch intent for its startup
        // read. After the handoff, a tap goes only to the live listener.
        if (notifyDart && dartHasConsumedLaunchPayload) {
            reminderChannel?.invokeMethod("notificationTap", payload)
        } else {
            pendingNotificationPayload = payload
        }
    }

    companion object {
        private const val BATTERY_CHANNEL = "com.must.orbit.orbit/battery"
        private const val REMINDER_CHANNEL = "com.must.orbit.orbit/reminders"
    }
}

// The channel and MediaPlayer callbacks run on the main looper. Keep the play
// reply until playback ends so Flutter can still issue a separate stop.
internal class ReminderPreview {
    private var generation = 0L
    private var player: MediaPlayer? = null
    private var reply: MethodChannel.Result? = null

    fun play(context: Context, uri: Uri, result: MethodChannel.Result) {
        stop()
        val current = generation
        reply = result
        try {
            val next = MediaPlayer()
            player = next
            next.setOnPreparedListener {
                if (generation == current && player === it) {
                    try {
                        it.start()
                    } catch (_: Exception) {
                        finish(current, failed = true)
                    }
                }
            }
            next.setOnCompletionListener { finish(current) }
            next.setOnErrorListener { _, _, _ ->
                finish(current, failed = true)
                true
            }
            next.setAudioAttributes(
                AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build(),
            )
            next.setDataSource(context, uri)
            next.prepareAsync()
        } catch (_: Exception) {
            finish(current, failed = true)
        }
    }

    fun stop() = finish(generation)

    private fun finish(current: Long, failed: Boolean = false) {
        if (current != generation) return
        generation++
        val previous = player
        val result = reply
        player = null
        reply = null
        try {
            previous?.release()
        } finally {
            if (failed) result?.error("preview", "Audio preview failed", null)
            else result?.success(null)
        }
    }
}
