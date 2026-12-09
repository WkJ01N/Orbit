package com.must.orbit.orbit

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri

class OrbitWidgetPinReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_PIN_CONFIRMED) return
        val parts = intent.data?.pathSegments ?: return
        if (parts.size != 2) return
        val (kind, requestId) = parts
        // Keep recent confirmations so an older callback cannot overwrite a newer one.
        val recent = sequenceOf(requestId).plus(receipts(context, kind))
            .distinct()
            .take(16)
            .joinToString("\n")
        preferences(context).edit().putString(kind, recent).apply()
    }

    internal companion object {
        private const val ACTION_PIN_CONFIRMED = "com.must.orbit.orbit.ACTION_WIDGET_PIN_CONFIRMED"

        fun pendingIntent(context: Context, kind: String, requestId: String): PendingIntent {
            require(requestId.length in 1..128 && '\n' !in requestId && '\r' !in requestId)
            val intent = Intent(context, OrbitWidgetPinReceiver::class.java).apply {
                action = ACTION_PIN_CONFIRMED
                // Intent data gives every request its own PendingIntent identity.
                data = Uri.Builder()
                    .scheme("orbit")
                    .authority("widget-pin")
                    .appendPath(kind)
                    .appendPath(requestId)
                    .build()
            }
            return PendingIntent.getBroadcast(
                context,
                0,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE or
                    PendingIntent.FLAG_ONE_SHOT,
            )
        }

        fun isConfirmed(context: Context, kind: String?, requestId: String?): Boolean =
            kind != null && !requestId.isNullOrEmpty() && requestId in receipts(context, kind)

        private fun preferences(context: Context) =
            context.getSharedPreferences("orbit_widget_pin_confirmations", Context.MODE_PRIVATE)

        private fun receipts(context: Context, kind: String): Sequence<String> =
            preferences(context).getString(kind, null).orEmpty().lineSequence()
    }
}
