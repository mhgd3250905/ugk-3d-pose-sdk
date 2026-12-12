// Ported from HipLab@99fcc83 android/app/src/main/kotlin/com/ugk/hiplab/TrainingSessionService.kt.
// Changes: package com.ugk.trainer (ugk_trainer plugin); notification channel,
// title, text and small icon come from the app over the channel ([Notice]);
// wake-lock tag "ugk_trainer:training"; actions com.ugk.trainer.action.*.
// Guided audio owners additionally publish their real playback state through
// one framework MediaSession. Self-check holds remain generic notifications.
package com.ugk.trainer

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.drawable.Icon
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import java.util.UUID
import kotlin.math.roundToInt

/**
 * Keeps a training session (player / hip check) running while the app is in
 * the background or the screen is locked (Android voice fix, 2026-10-19).
 *
 * Without it a backgrounded HipLab is an ordinary cached process: it is put
 * in the background CPU group (little cores, low CPU share), the device may
 * suspend between two voice lines, and on Android 15+ an app that is neither
 * the top app nor running a foreground service is refused audio focus
 * (AUDIOFOCUS_REQUEST_FAILED) – every coaching line asks for it. Battery
 * whitelisting and auto-start do not change any of that.
 *
 * A `mediaPlayback` foreground service lifts the process to foreground-service
 * priority and holds a partial wake lock so the session clock and the voice
 * keep their timing. It does not play audio itself (just_audio does) and shows
 * one low-importance ongoing notification. Started from Dart over the
 * `ugk_trainer/training_session` channel when a training starts and stopped when it
 * is over (finished, stopped, left); also stopped with the task.
 *
 * PR #24 review (2026-10-19), F24-3 / F24-4: every request carries the id of
 * the training session it belongs to. [desiredSession] is the one session that
 * should be kept alive (0 = none), written on the main thread by [start] /
 * [stop] before the intent goes out. When a request is delivered the service
 * acts on that latest wish, not on the request alone: a STOP that arrives after
 * a newer START was sent (quick leave and re-enter) is ignored, so it can no
 * longer drop the new session's wake lock and foreground state; a START that
 * arrives after its session already ended does not take a lock. A real stop
 * ends with stopSelfResult(startId), which keeps the service if a newer start
 * is still on its way. The wake lock times out after the Dart side's cap
 * (planned length + margin, at most 2 h) instead of a fixed 3 h.
 */
class TrainingSessionService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var mediaSession: MediaSession? = null
    private var playbackPaused = true
    private var playbackPositionMs = 0L
    private var playbackUpdatedAt = 0L
    private var publishedPlayback: Playback? = null
    private var publishedArtwork: Bitmap? = null
    private val appArtwork by lazy { makeAppArtwork() }
    private var mediaControlId: String? = null
    private val handler = Handler(Looper.getMainLooper())
    private var expiry: Runnable? = null
    private var lastStartId = 0

    /** Session whose wake lock / foreground state this service holds now. */
    private var heldSession = 0L
    private var heldControl: ((Long, String) -> Unit)? = null

    /** Notification texts of the latest start (app-provided). */
    data class Notice(
        val channelName: String?,
        val channelDescription: String?,
        val title: String?,
        val text: String?,
        val icon: String?,
    )

    internal data class Playback(
        val revision: Long,
        val title: String,
        val text: String,
        val durationMs: Long,
        val positionMs: Long,
        val paused: Boolean,
        val previousLabel: String,
        val pauseLabel: String,
        val playLabel: String,
        val nextLabel: String,
        val artworkKey: String,
    )

    override fun onCreate() {
        super.onCreate()
        runningService = this
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStartId = startId
        val session = intent?.getLongExtra(EXTRA_SESSION, 0L) ?: 0L
        if (intent?.action == ACTION_CONTROL) {
            handleNotificationControl(session, intent)
            if (heldSession == 0L && desiredSession == 0L) stopSelfResult(startId)
            return START_NOT_STICKY
        }
        val wanted = desiredSession
        val decision = decide(intent?.action == ACTION_STOP, session, wanted)
        // Always enter the foreground first: a service started with
        // startForegroundService must call startForeground even when the
        // request that reached it is a stop.
        try {
            if (decision == Decision.HOLD) {
                if (heldSession != session || heldControl !== controlHandler) {
                    releaseMediaSession()
                    heldSession = session
                    heldControl = controlHandler
                }
                syncMediaSession()
            }
            val notification = buildNotification()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (e: Exception) {
            Log.w(TAG, "startForeground failed", e)
            if (desiredSession == intent?.getLongExtra(EXTRA_SESSION, 0L)) {
                clearDesiredSession()
            }
            finish(startId)
            return START_NOT_STICKY
        }
        when (decision) {
            Decision.HOLD -> {
                val cap = intent?.getLongExtra(EXTRA_MAX_MS, DEFAULT_CAP_MS) ?: DEFAULT_CAP_MS
                val boundedCap = cap.coerceIn(MIN_CAP_MS, MAX_CAP_MS)
                try {
                    acquireWakeLock(boundedCap)
                    armExpiry(session, boundedCap)
                } catch (e: Exception) {
                    Log.w(TAG, "could not hold training session", e)
                    if (desiredSession == session) clearDesiredSession()
                    finish(startId)
                    return START_NOT_STICKY
                }
                Log.i(TAG, "training session $session held (cap ${cap / 1000} s)")
            }
            Decision.FINISH -> {
                Log.i(TAG, "training session $session over")
                finish(startId)
            }
            Decision.IGNORE -> {
                // A newer session's START is (or will be) delivered; keep its
                // wake lock and foreground state untouched.
                Log.i(TAG, "stale request for session $session ignored (wanted $wanted, holding $heldSession)")
            }
        }
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        clearDesiredSession()
        releaseResources()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        if (desiredSession == heldSession && controlHandler === heldControl) clearDesiredSession()
        if (runningService === this) runningService = null
        releaseResources()
        Log.i(TAG, "training session service stopped")
        super.onDestroy()
    }

    /** Ends this service unless a newer start request is still pending. */
    private fun finish(startId: Int) {
        releaseResources()
        stopForeground(STOP_FOREGROUND_REMOVE) // minSdk 24
        if (!stopSelfResult(startId)) {
            Log.i(TAG, "a newer start is pending; service kept")
        }
    }

    private fun acquireWakeLock(capMs: Long) {
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        val lock = wakeLock ?: pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "ugk_trainer:training").apply {
            setReferenceCounted(false)
        }
        wakeLock = lock
        // Not reference counted: acquiring again (new session, or a renew
        // after a long pause) re-arms the timeout. Safety cap only – the
        // lock is released as soon as the training is over.
        lock.acquire(capMs)
    }

    private fun releaseWakeLock() {
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
    }

    /** A timed-out hold must drop its media token/notification too. A wake
     * lock timeout alone otherwise leaves a false active playback session. */
    private fun armExpiry(session: Long, capMs: Long) {
        expiry?.let(handler::removeCallbacks)
        val deadline = Runnable {
            // The old owner's timer must never stop a pending newer START.
            if (heldSession != session || (desiredSession != session && desiredSession != 0L)) {
                return@Runnable
            }
            if (desiredSession == session) clearDesiredSession()
            Log.i(TAG, "training session $session safety cap reached")
            finish(lastStartId)
        }
        expiry = deadline
        handler.postDelayed(deadline, capMs)
    }

    private fun releaseResources() {
        expiry?.let(handler::removeCallbacks)
        expiry = null
        try {
            releaseMediaSession()
        } finally {
            releaseWakeLock()
            heldSession = 0L
            heldControl = null
        }
    }

    private fun syncMediaSession() {
        if (!wantsMediaPlayback) {
            releaseMediaSession()
            return
        }
        val creating = mediaSession == null
        val media = mediaSession ?: createMediaSession()
        val playback = desiredPlayback
        val playbackChanged = playback?.revision != publishedPlayback?.revision
        val artwork = if (playback != null) coverBitmap ?: appArtwork else null
        val duration = (playback?.durationMs ?: durationMs).coerceAtLeast(0L)

        if (creating || playbackChanged || artwork !== publishedArtwork) {
            val title = playback?.title ?: notice.title ?: notice.channelName ?: "Training"
            val text = playback?.text ?: notice.text ?: ""
            val metadata = MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                .putString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE, text)
                .putLong(MediaMetadata.METADATA_KEY_DURATION, duration)
            if (playback != null) metadata.putString(MediaMetadata.METADATA_KEY_ARTIST, text)
            if (artwork != null) metadata.putBitmap(MediaMetadata.METADATA_KEY_ART, artwork)
            media.setMetadata(metadata.build())
        }

        if (creating || playbackChanged || (playback == null && playbackPaused != wantsPaused)) {
            publishPlayback(media, playback, duration)
        }
        publishedPlayback = playback
        publishedArtwork = artwork
        if (creating) media.isActive = true
    }

    private fun createMediaSession(): MediaSession {
        val media = MediaSession(this, "ugk_trainer:guided")
        mediaSession = media
        mediaControlId = UUID.randomUUID().toString()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            @Suppress("DEPRECATION")
            media.setFlags(MediaSession.FLAG_HANDLES_MEDIA_BUTTONS or
                MediaSession.FLAG_HANDLES_TRANSPORT_CONTROLS)
        }
        val owner = heldSession
        val callback = heldControl
        // Leave onMediaButtonEvent to the framework so headset buttons
        // use the same transport callbacks as the notification and lock screen.
        media.setCallback(object : MediaSession.Callback() {
            private fun dispatch(command: String) {
                if (mediaSession === media && owner == desiredSession &&
                    callback === controlHandler && publishedPlayback != null) {
                    callback?.invoke(owner, command)
                }
            }

            override fun onSkipToPrevious() = dispatch(PREVIOUS)
            override fun onPlay() = dispatch(RESUME)
            override fun onPause() = dispatch(PAUSE)
            override fun onSkipToNext() = dispatch(NEXT)
        }, handler)
        return media
    }

    private fun publishPlayback(media: MediaSession, playback: Playback?, duration: Long) {
        val now = SystemClock.elapsedRealtime()
        playbackPositionMs = if (playback != null) {
            playback.positionMs.coerceIn(0L, duration)
        } else {
            playbackPositionMs + if (playbackPaused) 0L else now - playbackUpdatedAt
        }
        playbackUpdatedAt = now
        playbackPaused = playback?.paused ?: wantsPaused
        media.setPlaybackState(PlaybackState.Builder()
            .setActions(if (playback != null) MEDIA_ACTIONS else 0L)
            .setState(
                if (playbackPaused) PlaybackState.STATE_PAUSED else PlaybackState.STATE_PLAYING,
                playbackPositionMs,
                if (playbackPaused) 0f else 1f,
                now,
            )
            .build())
    }

    private fun refreshMediaNotification() {
        syncMediaSession()
        getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION_ID, buildNotification())
    }

    private fun handleNotificationControl(session: Long, intent: Intent) {
        if (session != heldSession || session != desiredSession ||
            intent.getStringExtra(EXTRA_CONTROL_ID) != mediaControlId) return
        val controls = mediaSession?.controller?.transportControls ?: return
        when (intent.getStringExtra(EXTRA_CONTROL)) {
            PREVIOUS -> controls.skipToPrevious()
            RESUME -> controls.play()
            PAUSE -> controls.pause()
            NEXT -> controls.skipToNext()
        }
    }

    private fun releaseMediaSession() {
        val media = mediaSession
        mediaSession = null
        mediaControlId = null
        if (media != null) {
            try {
                media.setPlaybackState(PlaybackState.Builder()
                    .setActions(0L)
                    .setState(PlaybackState.STATE_STOPPED, playbackPositionMs, 0f)
                    .build())
                media.isActive = false
            } finally {
                media.release()
            }
        }
        playbackPaused = true
        playbackPositionMs = 0L
        playbackUpdatedAt = 0L
        publishedPlayback = null
        publishedArtwork = null
    }

    private fun buildNotification(): Notification {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val existingChannel = manager.getNotificationChannel(CHANNEL_ID)
            if (existingChannel == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    notice.channelName ?: "Training",
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = notice.channelDescription ?: ""
                    setShowBadge(false)
                }
                manager.createNotificationChannel(channel)
            } else {
                // Refresh App-localized display text on the existing channel.
                // Keep its importance, sound and all other user settings.
                notice.channelName?.let { existingChannel.name = it }
                notice.channelDescription?.let { existingChannel.description = it }
                manager.createNotificationChannel(existingChannel)
            }
        }
        val open = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pending = open?.let {
            PendingIntent.getActivity(
                this,
                0,
                it,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val playback = publishedPlayback
        return builder
            .setSmallIcon(smallIcon())
            .setContentTitle(playback?.title ?: notice.title ?: "")
            .setContentText(playback?.text ?: notice.text ?: "")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(if (mediaSession != null) Notification.CATEGORY_TRANSPORT else Notification.CATEGORY_SERVICE)
            .apply {
                if (pending != null) {
                    setContentIntent(pending)
                    mediaSession?.setSessionActivity(pending)
                }
                mediaSession?.let { media ->
                    val style = Notification.MediaStyle().setMediaSession(media.sessionToken)
                    val controlId = mediaControlId
                    if (playback != null && controlId != null) {
                        publishedArtwork?.let { setLargeIcon(it) }
                        addAction(mediaAction(
                            controlId, PREVIOUS, playback.previousLabel, android.R.drawable.ic_media_previous,
                        ))
                        if (playback.paused) {
                            addAction(mediaAction(
                                controlId, RESUME, playback.playLabel, android.R.drawable.ic_media_play,
                            ))
                        } else {
                            addAction(mediaAction(
                                controlId, PAUSE, playback.pauseLabel, android.R.drawable.ic_media_pause,
                            ))
                        }
                        addAction(mediaAction(
                            controlId, NEXT, playback.nextLabel, android.R.drawable.ic_media_next,
                        ))
                        style.setShowActionsInCompactView(0, 1, 2)
                    }
                    setStyle(style)
                }
            }
            .build()
    }

    private fun mediaAction(
        controlId: String, command: String, label: String, icon: Int,
    ): Notification.Action {
        val intent = Intent(this, TrainingSessionService::class.java)
            .setAction(ACTION_CONTROL)
            // PendingIntent identity ignores extras. Keep different commands and
            // different session lifetimes distinct even if presentation is delayed.
            .setData(Uri.parse("ugk-training://$packageName/$controlId/$command"))
            .putExtra(EXTRA_SESSION, heldSession)
            .putExtra(EXTRA_CONTROL_ID, controlId)
            .putExtra(EXTRA_CONTROL, command)
        val pending = PendingIntent.getService(this, 0, intent, PendingIntent.FLAG_IMMUTABLE)
        return Notification.Action.Builder(Icon.createWithResource(this, icon), label, pending).build()
    }

    private fun makeAppArtwork(): Bitmap {
        val icon = packageManager.getApplicationIcon(applicationInfo)
        val width = if (icon.intrinsicWidth > 0) icon.intrinsicWidth else MAX_ARTWORK_PX
        val height = if (icon.intrinsicHeight > 0) icon.intrinsicHeight else MAX_ARTWORK_PX
        val scale = minOf(1f, MAX_ARTWORK_PX.toFloat() / maxOf(width, height))
        val bitmap = Bitmap.createBitmap(
            (width * scale).roundToInt().coerceAtLeast(1),
            (height * scale).roundToInt().coerceAtLeast(1),
            Bitmap.Config.ARGB_8888,
        )
        icon.setBounds(0, 0, bitmap.width, bitmap.height)
        icon.draw(Canvas(bitmap))
        return bitmap
    }

    /** `mipmap/name` or `drawable/name` from the app, else the app icon. */
    private fun smallIcon(): Int {
        val name = notice.icon
        if (name != null) {
            val parts = name.split('/')
            val id = if (parts.size == 2) {
                resources.getIdentifier(parts[1], parts[0], packageName)
            } else {
                resources.getIdentifier(name, "drawable", packageName)
            }
            if (id != 0) return id
        }
        return applicationInfo.icon
    }

    internal enum class Decision { HOLD, FINISH, IGNORE }

    companion object {
        private const val TAG = "UgkTrainingService"
        private const val CHANNEL_ID = "training_session"
        private const val NOTIFICATION_ID = 4107
        private const val ACTION_START = "com.ugk.trainer.action.START_TRAINING_SESSION"
        private const val ACTION_STOP = "com.ugk.trainer.action.STOP_TRAINING_SESSION"
        private const val ACTION_CONTROL = "com.ugk.trainer.action.TRAINING_MEDIA_CONTROL"
        private const val EXTRA_SESSION = "session"
        private const val EXTRA_MAX_MS = "maxMs"
        private const val EXTRA_CONTROL_ID = "controlId"
        private const val EXTRA_CONTROL = "control"
        private const val PREVIOUS = "previous"
        private const val RESUME = "resume"
        private const val PAUSE = "pause"
        private const val NEXT = "next"
        private const val MAX_ARTWORK_PX = 256
        private val MEDIA_ACTIONS = PlaybackState.ACTION_SKIP_TO_PREVIOUS or
            PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SKIP_TO_NEXT
        private const val MIN_CAP_MS = 5L * 60 * 1000
        private const val MAX_CAP_MS = 2L * 60 * 60 * 1000
        private const val DEFAULT_CAP_MS = 30L * 60 * 1000

        /** Texts of the notification (set by the latest [start]). */
        @Volatile
        private var notice = Notice(null, null, null, null, null)

        /** The session that should be kept alive now; 0 = none. */
        @Volatile
        private var desiredSession = 0L
        private var wantsMediaPlayback = false
        private var wantsPaused = false
        private var durationMs = 0L
        // Service lifecycle and channel calls run on the main thread. Recording
        // the latest state also covers updates received before onStartCommand.
        private var runningService: TrainingSessionService? = null
        private var desiredPlayback: Playback? = null
        private var coverBitmap: Bitmap? = null
        private var controlHandler: ((Long, String) -> Unit)? = null

        /**
         * What a delivered request does, given the latest wish. Pure, so the
         * rule is easy to check:
         *  - START for the wanted session → hold (also re-arms the cap);
         *  - STOP when nothing is wanted → finish (stopSelfResult keeps the
         *    service if a newer START is still pending);
         *  - START whose session already ended, nothing newer → finish;
         *  - anything for another session while a newer one is wanted →
         *    ignore (that session's own START does the work).
         */
        internal fun decide(isStop: Boolean, session: Long, wanted: Long): Decision = when {
            !isStop && session != 0L && session == wanted -> Decision.HOLD
            wanted == 0L -> Decision.FINISH
            else -> Decision.IGNORE
        }

        /** True when the request reached the system. */
        internal fun start(
            context: Context,
            session: Long,
            maxMs: Long,
            notice: Notice,
            mediaPlayback: Boolean,
            paused: Boolean,
            durationMs: Long,
            playback: Playback?,
            onControl: (Long, String) -> Unit,
        ): Boolean {
            if (desiredSession != session || controlHandler !== onControl) clearDesiredSession()
            desiredSession = session
            controlHandler = onControl
            this.notice = notice
            wantsMediaPlayback = mediaPlayback
            wantsPaused = paused
            this.durationMs = durationMs
            if (mediaPlayback && playback != null) rememberPlayback(playback)
            val intent = Intent(context, TrainingSessionService::class.java)
                .setAction(ACTION_START)
                .putExtra(EXTRA_SESSION, session)
                .putExtra(EXTRA_MAX_MS, maxMs)
            return try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                true
            } catch (e: Exception) {
                // e.g. ForegroundServiceStartNotAllowedException when asked
                // from the background; the session still runs in the
                // foreground as before.
                if (desiredSession == session) {
                    clearDesiredSession()
                    // No successful newer owner exists. A pre-existing service
                    // must not retain the failed replacement's old media token.
                    context.stopService(Intent(context, TrainingSessionService::class.java))
                }
                Log.w(TAG, "could not start training session service", e)
                false
            }
        }

        // Each Flutter engine starts numbering sessions at 1. Its plugin's
        // stable callback distinguishes owners even when those ids match.
        private fun ownsSession(session: Long, owner: (Long, String) -> Unit): Boolean =
            session != 0L && session == desiredSession && owner === controlHandler

        /** State updates are scoped to the current media owner. They never
         * start a new session, acquire a lock, or reset its safety timeout. */
        internal fun setPlaybackState(
            session: Long, paused: Boolean, playback: Playback?, owner: (Long, String) -> Unit,
        ): Boolean {
            if (!ownsSession(session, owner) || !wantsMediaPlayback) return false
            if (playback != null) {
                if (!rememberPlayback(playback)) return true
            } else {
                if (desiredPlayback != null || wantsPaused == paused) return true
                wantsPaused = paused
            }
            return refreshHeldMedia()
        }

        internal fun setArtwork(
            session: Long, key: String, bytes: ByteArray, owner: (Long, String) -> Unit,
        ): Boolean {
            if (!ownsSession(session, owner) || key.isEmpty() ||
                key != desiredPlayback?.artworkKey) return false
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            if (bounds.outWidth !in 1..MAX_ARTWORK_PX || bounds.outHeight !in 1..MAX_ARTWORK_PX) return false
            coverBitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return false
            return refreshHeldMedia()
        }

        private fun rememberPlayback(playback: Playback): Boolean {
            val previous = desiredPlayback
            if (previous != null && playback.revision <= previous.revision) return false
            if (previous?.artworkKey != playback.artworkKey) coverBitmap = null
            desiredPlayback = playback
            return true
        }

        private fun refreshHeldMedia(): Boolean {
            val service = runningService ?: return true
            if (service.heldSession != desiredSession || service.heldControl !== controlHandler) return true
            return try {
                service.refreshMediaNotification()
                true
            } catch (e: Exception) {
                Log.w(TAG, "could not update training playback state", e)
                false
            }
        }

        private fun clearDesiredSession() {
            desiredSession = 0L
            desiredPlayback = null
            coverBitmap = null
            controlHandler = null
        }

        /** Detach releases only the departing engine's current session. */
        internal fun stop(
            context: Context, owner: (Long, String) -> Unit, session: Long = desiredSession,
        ) {
            if (!ownsSession(session, owner)) return
            clearDesiredSession()
            val intent = Intent(context, TrainingSessionService::class.java)
                .setAction(ACTION_STOP)
                .putExtra(EXTRA_SESSION, session)
            try {
                // Routed through onStartCommand so a service that has not
                // reached startForeground yet still does so before stopping.
                context.startService(intent)
            } catch (e: Exception) {
                // Background start of a stopped service is refused: then it
                // is not running. Only stop it outright if nothing newer was
                // asked for in the meantime (same thread, so nothing was).
                if (desiredSession == 0L) {
                    context.stopService(Intent(context, TrainingSessionService::class.java))
                }
            }
        }
    }
}
