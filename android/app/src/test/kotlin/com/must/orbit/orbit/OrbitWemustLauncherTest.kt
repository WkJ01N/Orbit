package com.must.orbit.orbit

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Intent
import android.content.IntentFilter
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class OrbitWemustLauncherTest {
    class Host : Activity() {
        val attempts = mutableListOf<Intent>()
        var linkError: RuntimeException? = null

        override fun startActivity(intent: Intent) {
            attempts.add(intent)
            if (intent.action == Intent.ACTION_VIEW) linkError?.let { throw it }
        }
    }

    private val main = ComponentName("cn.doocom.wemustcampus", "student.Home")
    private val host = Robolectric.buildActivity(Host::class.java).setup().get()

    private fun installApp() {
        val packages = shadowOf(host.packageManager)
        packages.addActivityIfNotPresent(main).exported = true
        packages.addIntentFilterForActivity(main, IntentFilter(Intent.ACTION_MAIN).apply {
            addCategory(Intent.CATEGORY_LAUNCHER)
        })
    }

    @Test fun missingAppDoesNotLaunchAnotherHandler() {
        assertEquals("notInstalled", OrbitWemustLauncher.open(host, fallbackToApp = true))
        assertTrue(host.attempts.isEmpty())
    }

    @Test fun triesOnlyTheOfficialTimetableWhenAvailable() {
        installApp()
        assertEquals("linkLaunched", OrbitWemustLauncher.open(host, fallbackToApp = true))
        val link = host.attempts.single()
        assertEquals(Intent.ACTION_VIEW, link.action)
        assertEquals(main.packageName, link.`package`)
        assertTrue(link.hasCategory(Intent.CATEGORY_BROWSABLE))
        assertEquals("wmstud://must.edu.mo/services/S-WM-CLASS-TIMETABLE-APP", link.dataString)
    }

    @Test fun unavailableLinkOnlyFallsBackWhenRequested() {
        installApp()
        host.linkError = ActivityNotFoundException()
        assertEquals("timetableUnavailable", OrbitWemustLauncher.open(host))
        assertEquals(Intent.ACTION_VIEW, host.attempts.single().action)
        host.attempts.clear()
        assertEquals("appLaunched", OrbitWemustLauncher.open(host, fallbackToApp = true))
        assertEquals(listOf(Intent.ACTION_VIEW, Intent.ACTION_MAIN), host.attempts.map { it.action })
        assertEquals(main, host.attempts.last().component)
    }

    @Test fun protectedLinkFallsBackToPublicLauncher() {
        installApp()
        host.linkError = SecurityException()
        assertEquals("appLaunched", OrbitWemustLauncher.open(host, fallbackToApp = true))
        assertEquals(main, host.attempts.last().component)
    }
}
