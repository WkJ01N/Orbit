package com.must.orbit.orbit

import android.content.ComponentName
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class OrbitWidgetPinReceiverTest {
    @Test
    fun confirmsSpecificRequestsEvenWhenCallbacksArriveOutOfOrder() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val older = OrbitWidgetPinReceiver.pendingIntent(context, "nextClass", "older")
        val newer = OrbitWidgetPinReceiver.pendingIntent(context, "nextClass", "newer")
        val otherKind = OrbitWidgetPinReceiver.pendingIntent(context, "todaySchedule", "newer")

        assertTrue(newer.isImmutable)
        assertNotEquals(older, newer)
        assertNotEquals(newer, otherKind)
        assertFalse(OrbitWidgetPinReceiver.isConfirmed(context, "nextClass", "newer"))
        val component = ComponentName(context, OrbitWidgetPinReceiver::class.java)
        assertEquals(component, shadowOf(newer).savedIntent.component)
        assertFalse(context.packageManager.getReceiverInfo(component, 0).exported)
        val receiver = OrbitWidgetPinReceiver()

        receiver.onReceive(context, shadowOf(newer).savedIntent)
        assertTrue(OrbitWidgetPinReceiver.isConfirmed(context, "nextClass", "newer"))
        assertFalse(OrbitWidgetPinReceiver.isConfirmed(context, "nextClass", "older"))
        assertFalse(OrbitWidgetPinReceiver.isConfirmed(context, "todaySchedule", "newer"))

        receiver.onReceive(context, shadowOf(older).savedIntent)
        assertTrue(OrbitWidgetPinReceiver.isConfirmed(context, "nextClass", "older"))
        assertTrue(OrbitWidgetPinReceiver.isConfirmed(context, "nextClass", "newer"))

        receiver.onReceive(context, shadowOf(otherKind).savedIntent)
        assertTrue(OrbitWidgetPinReceiver.isConfirmed(context, "todaySchedule", "newer"))
    }
}
