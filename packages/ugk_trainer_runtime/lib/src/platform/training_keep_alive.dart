// Ported from HipLab@99fcc83 lib/core/platform/training_service.dart
// (TrainingService / TrainingHold → TrainingKeepAlive / TrainingHold).
// Changes: the service is this package's Android plugin (android/,
// com.ugk.trainer.TrainingSessionService) on channel
// `ugk_trainer/training_session`; the notification texts come from the app
// ([TrainingNotice]). iOS uses the same channel for Now Playing while
// JustAudioVoiceOutput owns audio playback and the silent loop.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The ongoing notification shown while the Android service runs.
class TrainingNotice {
  const TrainingNotice({
    required this.channelName,
    required this.channelDescription,
    required this.title,
    required this.text,
    this.icon,
  });

  /// Android notification channel (Settings → Notifications).
  final String channelName;
  final String channelDescription;
  final String title;
  final String text;

  /// Small icon resource name (`mipmap/ic_launcher_monochrome`,
  /// `drawable/ic_stat_training`); null: the app icon.
  final String? icon;

  Map<String, Object> toArgs() => {
    'channelName': channelName,
    'channelDescription': channelDescription,
    'title': title,
    'text': text,
    'icon': ?icon,
  };
}

enum TrainingMediaControl { previous, pause, resume, next }

/// Data for the current guided training segment in system media controls.
/// [segmentId] stays stable while the segment's clock is running.
class TrainingPlaybackNotice {
  const TrainingPlaybackNotice({
    required this.segmentId,
    required this.title,
    required this.text,
    required this.duration,
    required this.position,
    required this.paused,
    required this.previousLabel,
    required this.pauseLabel,
    required this.playLabel,
    required this.nextLabel,
    this.artworkKey = '',
  });

  final Object segmentId;
  final String title;
  final String text;
  final Duration duration;
  final Duration position;
  final bool paused;
  final String previousLabel;
  final String pauseLabel;
  final String playLabel;
  final String nextLabel;
  final String artworkKey;

  Map<String, Object> _toArgs(int revision) => {
    'revision': revision,
    'title': title,
    'text': text,
    'durationMs': duration.inMilliseconds,
    'positionMs': position.inMilliseconds,
    'paused': paused,
    'previousLabel': previousLabel,
    'pauseLabel': pauseLabel,
    'playLabel': playLabel,
    'nextLabel': nextLabel,
    'artworkKey': artworkKey,
  };
}

/// Shared channel to Android’s foreground service and iOS Now Playing.
/// Pages use it through [TrainingHold].
///
/// Android voice fix (2026-10-19): with the app in the background the
/// process was an ordinary cached process – background CPU group, free to
/// suspend between voice lines, and on Android 15+ refused audio focus for
/// every line. The service (type `mediaPlayback`, partial wake lock, one
/// quiet notification) keeps the session clock and the voice on time.
///
/// PR #24 review (2026-10-19): every START / STOP carries the id of the
/// training session it belongs to. Only the newest session is current; a
/// STOP for an older one is not sent here and is ignored by the service, so
/// leaving a page and quickly opening the next never ends the new session's
/// keep-alive (F24-4).
///
/// If the native service is absent or refuses the start, training still runs.
class TrainingKeepAlive {
  TrainingKeepAlive._();

  static const channel = MethodChannel('ugk_trainer/training_session');

  /// Test hook: the platform this runs on.
  @visibleForTesting
  static bool Function() isAndroid = () =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool get supportsIOSMediaControls =>
      !kIsWeb &&
      (debugDefaultTargetPlatformOverride == null
          ? Platform.isIOS
          : debugDefaultTargetPlatformOverride == TargetPlatform.iOS);

  static bool get supportsMediaControls =>
      supportsIOSMediaControls ||
      (!kIsWeb &&
          (debugDefaultTargetPlatformOverride == null
              ? Platform.isAndroid
              : debugDefaultTargetPlatformOverride == TargetPlatform.android));

  static bool get _hasNativeSession => isAndroid() || supportsIOSMediaControls;

  static int _sequence = 0;
  static TrainingHold? _current;

  /// The session the service should be running for, if any.
  @visibleForTesting
  static int? get currentSession => _current?.session;

  static void _setCurrent(TrainingHold? hold) {
    final wasListening = _current?._onControl != null;
    _current = hold;
    if (hold?._onControl != null && _hasNativeSession) {
      channel.setMethodCallHandler(_handleControl);
    } else if (wasListening) {
      channel.setMethodCallHandler(null);
    }
  }

  static Future<void> _handleControl(MethodCall call) async {
    final hold = _current;
    final args = call.arguments;
    if (call.method != 'mediaControl' ||
        hold == null ||
        !hold.active ||
        args is! Map<Object?, Object?> ||
        args['session'] != hold.session) {
      return;
    }
    final control = switch (args['command']) {
      'previous' => TrainingMediaControl.previous,
      'pause' => TrainingMediaControl.pause,
      'resume' => TrainingMediaControl.resume,
      'toggle' =>
        hold._paused ? TrainingMediaControl.resume : TrainingMediaControl.pause,
      'next' => TrainingMediaControl.next,
      _ => null,
    };
    if (control != null) hold._onControl?.call(control);
  }

  static void _invoke(
    String method,
    Map<String, Object> args, {
    void Function(bool? ok)? then,
  }) {
    if (!_hasNativeSession) return;
    try {
      unawaited(
        channel
            .invokeMethod<bool>(method, args)
            .then((ok) => then?.call(ok), onError: (Object _) {}),
      );
    } catch (_) {
      // No engine / channel (unit tests): nothing to keep alive.
    }
  }
}

/// One training session’s hold on the Android foreground service or iOS
/// Now Playing: taken when the training starts, released when
/// it is over – finished on its own (also in the background), stopped for
/// pain, left, or the page disposed – whichever comes first (PR #24 review
/// F24-3). Releasing twice is harmless.
class TrainingHold {
  TrainingHold._(
    this.session,
    this.notice,
    this.mediaPlayback,
    this._duration,
    this._playback,
    this._onControl,
  ) : _paused = _playback?.paused ?? false;

  final int session;
  final TrainingNotice? notice;

  /// True only for a guided audio playback session. Self-checks keep the
  /// service hold without advertising a media playback session.
  final bool mediaPlayback;
  final Duration _duration;
  final void Function(TrainingMediaControl)? _onControl;
  TrainingPlaybackNotice? _playback;
  int _playbackRevision = 0;
  bool _paused;
  bool _released = false;
  Timer? _later;

  /// Margin on top of the planned length for the CPU wake-lock timeout, and
  /// its bounds. The lock is a safety net – the hold releases it as soon as
  /// the training is over – so it must never outlive a forgotten session by
  /// hours (before: 3 h from opening the page).
  static const margin = Duration(minutes: 15);
  static const minCap = Duration(minutes: 20);
  static const maxCap = Duration(hours: 2);

  static Duration capFor(Duration expected) {
    final cap = expected + margin;
    if (cap < minCap) return minCap;
    if (cap > maxCap) return maxCap;
    return cap;
  }

  /// Starts the keep-alive for a new session expected to last [expected].
  /// A previous session's hold stops counting (its release sends nothing).
  static TrainingHold begin(
    Duration expected, {
    TrainingNotice? notice,
    bool mediaPlayback = false,
    TrainingPlaybackNotice? playback,
    void Function(TrainingMediaControl)? onControl,
  }) {
    final useControls = mediaPlayback && TrainingKeepAlive._hasNativeSession;
    final hold = TrainingHold._(
      ++TrainingKeepAlive._sequence,
      notice,
      mediaPlayback,
      expected,
      useControls ? playback : null,
      useControls ? onControl : null,
    );
    TrainingKeepAlive._setCurrent(hold);
    hold._start(expected);
    return hold;
  }

  /// This hold still owns the keep-alive.
  bool get active => !_released && TrainingKeepAlive._current == this;

  void _start(Duration expected) {
    TrainingKeepAlive._invoke(
      'start',
      {
        'session': session,
        'maxMs': capFor(expected).inMilliseconds,
        'mediaPlayback': mediaPlayback,
        'paused': _paused,
        'durationMs': _duration.inMilliseconds,
        'playback': ?_playback?._toArgs(_playbackRevision),
        ...?notice?.toArgs(),
      },
      then: (ok) {
        // Refused (e.g. started from the background): nothing to stop.
        if (ok == false && active) {
          TrainingKeepAlive._setCurrent(null);
        }
      },
    );
  }

  /// Re-arms the wake-lock timeout after a pause: [remaining] is what is
  /// left of the training.
  void renew(Duration remaining) {
    if (active && TrainingKeepAlive.isAndroid()) _start(remaining);
  }

  /// Reports the real player state; a paused training never claims to be
  /// playing. It does not start a new owner or extend the timeout.
  void setPlaybackState({required bool paused}) {
    if (!active || !mediaPlayback || _paused == paused) return;
    _paused = paused;
    TrainingKeepAlive._invoke('setPlaybackState', {
      'session': session,
      'paused': paused,
    });
  }

  /// Sends a new clock anchor only when the segment changes, playback pauses
  /// or resumes, or a jump changes its position within the same segment.
  void updatePlayback(
    TrainingPlaybackNotice playback, {
    bool discontinuity = false,
  }) {
    if (!active || !mediaPlayback || !TrainingKeepAlive._hasNativeSession) {
      return;
    }
    final previous = _playback;
    if (!discontinuity &&
        previous?.segmentId == playback.segmentId &&
        _paused == playback.paused) {
      return;
    }
    _playback = playback;
    _paused = playback.paused;
    TrainingKeepAlive._invoke('setPlaybackState', {
      'session': session,
      'paused': _paused,
      'playback': playback._toArgs(++_playbackRevision),
    });
  }

  /// Ignores a cover that finished loading after its segment was replaced.
  void updateArtwork(String artworkKey, Uint8List bytes) {
    if (!active ||
        artworkKey.isEmpty ||
        _playback?.artworkKey != artworkKey ||
        bytes.isEmpty) {
      return;
    }
    TrainingKeepAlive._invoke('setArtwork', {
      'session': session,
      'artworkKey': artworkKey,
      'artwork': bytes,
    });
  }

  /// Ends the hold. With [after], once that much time has passed – the
  /// closing line («训练完成») still plays with the screen locked; an
  /// immediate release (dispose) cuts the wait short.
  void release({Duration after = Duration.zero}) {
    if (_released) return;
    if (after > Duration.zero) {
      _later ??= Timer(after, release);
      return;
    }
    _released = true;
    _later?.cancel();
    _later = null;
    if (TrainingKeepAlive._current != this) return;
    TrainingKeepAlive._setCurrent(null);
    TrainingKeepAlive._invoke('stop', {'session': session});
  }
}
