package com.danilo.musify

import android.app.Application
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Bundle
import android.support.v4.media.session.PlaybackStateCompat
import androidx.media.utils.MediaConstants
import com.ryanheise.audioservice.MusifyMediaHost
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel

// The media engine may start before any Activity, and outlive all of them.
class MusifyApplication : Application(), MusifyMediaHost {
  private var radio: MethodChannel? = null

  override fun attachMediaEngine(engine: FlutterEngine) {
    engine.plugins.add(MediaChannels())
  }

  private inner class MediaChannels : FlutterPlugin {
    private lateinit var local: LocalAudioMediaStoreChannel
    private lateinit var channel: MethodChannel

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
      local = LocalAudioMediaStoreChannel(binding.applicationContext, binding.binaryMessenger)
      channel = MethodChannel(binding.binaryMessenger, "com.danilo.musify/car_radio")
      radio = channel
      channel.setMethodCallHandler { call, result ->
        if (call.method == "network") {
          result.success(networkStatus())
        } else {
          result.notImplemented()
        }
      }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
      if (radio === channel) radio = null
      channel.setMethodCallHandler(null)
      local.dispose()
    }
  }

  private fun networkStatus(): String {
    val manager = getSystemService(ConnectivityManager::class.java) ?: return "unknown"
    return try {
      val network = manager.activeNetwork ?: return "absent"
      val caps = manager.getNetworkCapabilities(network) ?: return "unknown"
      when {
        !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) -> "absent"
        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) -> "validated"
        else -> "unvalidated" // Cellular handover may still succeed.
      }
    } catch (_: SecurityException) {
      "unknown"
    }
  }

  override fun decorateMediaState(builder: PlaybackStateCompat.Builder) {
    val state = builder.build()
    val ticket = state.errorCode
    // Reserved by audio_service_car_radio.dart. Never expose a private code
    // to the host. Retain the current media ID, position and transport actions.
    if (ticket < 0x40000000 || state.errorMessage == null) return
    val intent = Intent(this, RadioRetryReceiver::class.java).putExtra("ticket", ticket)
    val retry = PendingIntent.getBroadcast(
      this, ticket, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT,
    )
    val extras = state.extras?.let { Bundle(it) } ?: Bundle()
    extras.putParcelable(MediaConstants.PLAYBACK_STATE_EXTRAS_KEY_ERROR_RESOLUTION_ACTION_INTENT, retry)
    extras.putString(MediaConstants.PLAYBACK_STATE_EXTRAS_KEY_ERROR_RESOLUTION_ACTION_LABEL,
      if (resources.configuration.locales[0].language == "it") "Riprova" else "Retry")
    builder.setExtras(extras)
    builder.setErrorMessage(PlaybackStateCompat.ERROR_CODE_APP_ERROR, state.errorMessage)
    // Non-fatal when a track is already playing or paused.
    if (state.state == PlaybackStateCompat.STATE_NONE || state.state == PlaybackStateCompat.STATE_STOPPED) {
      builder.setState(PlaybackStateCompat.STATE_ERROR, state.position, state.playbackSpeed)
    }
  }

  fun retry(ticket: Int) {
    radio?.invokeMethod("retry", ticket)
  }
}

class RadioRetryReceiver : BroadcastReceiver() {
  override fun onReceive(context: Context, intent: Intent) {
    (context.applicationContext as? MusifyApplication)?.retry(intent.getIntExtra("ticket", -1))
  }
}
