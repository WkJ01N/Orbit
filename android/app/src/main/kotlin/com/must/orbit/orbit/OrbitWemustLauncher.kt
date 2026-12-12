package com.must.orbit.orbit

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Package-scoped public intents only; launching does not attest page arrival. */
object OrbitWemustLauncher {
    private const val targetPackage = "cn.doocom.wemustcampus"
    // WeMust Student 1.13.1 opens the timetable and resumes it after login.
    private const val timetableUri = "wmstud://must.edu.mo/services/S-WM-CLASS-TIMETABLE-APP"

    fun attach(activity: Activity, messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.must.orbit.orbit/wemust").setMethodCallHandler { call, result ->
            if (call.method == "version") {
                try {
                    @Suppress("DEPRECATION")
                    val info = activity.packageManager.getPackageInfo(targetPackage, 0)
                    result.success(info.versionName)
                } catch (_: android.content.pm.PackageManager.NameNotFoundException) {
                    result.success(null)
                }
                return@setMethodCallHandler
            }
            if (call.method != "open") { result.notImplemented(); return@setMethodCallHandler }
            // The live banner and session action also acknowledge an alert
            // when Orbit was already in front and there is no resume event.
            val checkIn = call.argument<Boolean>("fallbackToApp") == true
            if (checkIn) runCatching { OrbitAttendanceNotifications.withdraw(activity) }
            result.success(open(
                activity,
                timetable = call.argument<Boolean>("timetable") != false,
                fallbackToApp = checkIn,
            ))
        }
    }

    internal fun open(activity: Activity, timetable: Boolean = true, fallbackToApp: Boolean = false): String {
        val packages = activity.packageManager
        try {
            @Suppress("DEPRECATION")
            packages.getPackageInfo(targetPackage, 0)
        } catch (_: android.content.pm.PackageManager.NameNotFoundException) {
            return "notInstalled"
        }
        if (timetable) {
            val link = Intent(Intent.ACTION_VIEW, Uri.parse(timetableUri))
                .setPackage(targetPackage)
                .addCategory(Intent.CATEGORY_BROWSABLE)
            try {
                activity.startActivity(link)
                return "linkLaunched"
            } catch (_: ActivityNotFoundException) {
                // Older WeMust releases may not expose the service deep link.
            } catch (_: SecurityException) {
                // Only use the public launcher if the link is protected.
            }
        }
        return try {
            val launcher = packages.getLaunchIntentForPackage(targetPackage) ?: return "failed"
            if (timetable && !fallbackToApp) return "timetableUnavailable"
            activity.startActivity(launcher)
            "appLaunched"
        } catch (_: Exception) {
            "failed"
        }
    }
}
