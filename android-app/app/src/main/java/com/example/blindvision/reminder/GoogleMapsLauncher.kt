package com.example.blindvision.reminder

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.Toast

object GoogleMapsLauncher {

    fun openWalkingDirections(context: Context, destination: String): Boolean {
        val cleanDestination = destination.trim()
        if (cleanDestination.isEmpty()) return false

        val encoded = Uri.encode(cleanDestination)
        val navIntent = Intent(
            Intent.ACTION_VIEW,
            Uri.parse("google.navigation:q=$encoded&mode=w")
        ).apply {
            setPackage("com.google.android.apps.maps")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        if (navIntent.resolveActivity(context.packageManager) != null) {
            return try {
                context.startActivity(navIntent)
                true
            } catch (_: Exception) {
                false
            }
        }

        val fallbackIntent = Intent(
            Intent.ACTION_VIEW,
            Uri.parse("https://www.google.com/maps/dir/?api=1&destination=$encoded&travelmode=walking")
        ).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        return try {
            context.startActivity(fallbackIntent)
            true
        } catch (_: Exception) {
            Toast.makeText(
                context,
                "Harita uygulaması bulunamadı.",
                Toast.LENGTH_SHORT
            ).show()
            false
        }
    }
}
