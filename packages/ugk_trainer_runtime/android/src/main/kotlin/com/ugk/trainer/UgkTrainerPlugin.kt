// Ported from HipLab@99fcc83 android/app/src/main/kotlin/com/ugk/hiplab/MainActivity.kt
// (the method-channel handler), made a Flutter plugin so every app gets it
// by depending on ugk_trainer. Channel: ugk_trainer/training_session.
package com.ugk.trainer

import android.content.Context
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class UgkTrainerPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var context: Context? = null
    private var packedAlpha: PackedAlphaVideoHost? = null
    private val mediaControl: (Long, String) -> Unit = { session, command ->
        channel?.invokeMethod("mediaControl", mapOf("session" to session, "command" to command))
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        packedAlpha = PackedAlphaVideoHost(binding)
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "ugk_trainer/training_session").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context?.let { TrainingSessionService.stop(it, mediaControl) }
        packedAlpha?.dispose()
        packedAlpha = null
        channel?.setMethodCallHandler(null)
        channel = null
        context = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctx = context
        if (ctx == null) {
            result.success(false)
            return
        }
        val session = (call.argument<Number>("session") ?: 0).toLong()
        when (call.method) {
            "start" -> {
                val maxMs = (call.argument<Number>("maxMs") ?: 0).toLong()
                val notice = TrainingSessionService.Notice(
                    channelName = call.argument<String>("channelName"),
                    channelDescription = call.argument<String>("channelDescription"),
                    title = call.argument<String>("title"),
                    text = call.argument<String>("text"),
                    icon = call.argument<String>("icon"),
                )
                result.success(
                    session != 0L && TrainingSessionService.start(
                        ctx, session, maxMs, notice,
                        call.argument<Boolean>("mediaPlayback") == true,
                        call.argument<Boolean>("paused") == true,
                        (call.argument<Number>("durationMs") ?: 0).toLong(),
                        playback(call),
                        mediaControl,
                    ),
                )
            }
            "setPlaybackState" -> {
                result.success(TrainingSessionService.setPlaybackState(
                    session, call.argument<Boolean>("paused") == true, playback(call), mediaControl,
                ))
            }
            "setArtwork" -> {
                val key = call.argument<String>("artworkKey")
                val bytes = call.argument<ByteArray>("artwork")
                result.success(key != null && bytes != null &&
                    TrainingSessionService.setArtwork(session, key, bytes, mediaControl))
            }
            "stop" -> {
                TrainingSessionService.stop(ctx, mediaControl, session)
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun playback(call: MethodCall): TrainingSessionService.Playback? {
        val args = call.argument<Map<String, Any?>>("playback") ?: return null
        return TrainingSessionService.Playback(
            revision = (args["revision"] as? Number)?.toLong() ?: return null,
            title = args["title"] as? String ?: return null,
            text = args["text"] as? String ?: return null,
            durationMs = (args["durationMs"] as? Number)?.toLong() ?: return null,
            positionMs = (args["positionMs"] as? Number)?.toLong() ?: return null,
            paused = args["paused"] as? Boolean ?: return null,
            previousLabel = args["previousLabel"] as? String ?: return null,
            pauseLabel = args["pauseLabel"] as? String ?: return null,
            playLabel = args["playLabel"] as? String ?: return null,
            nextLabel = args["nextLabel"] as? String ?: return null,
            artworkKey = args["artworkKey"] as? String ?: "",
        )
    }
}
