// Ported from SmartFit@e8981ee lib/voice/session_runner.dart ([SessionEngine]
// + [SessionScript]; stale cues dropped with HipLab's tolerances). Added:
// completeSet (完成本组) and restartWith (substitute). Pure Dart.
import '../engine/session.dart';
import 'session_script.dart';
import 'voice_cue.dart';

/// Something the session wants said now.
class FiredCue {
  const FiredCue(this.time, this.cue);

  /// Active session time when it was due.
  final double time;
  final VoiceCue cue;
  @override
  String toString() => '${time.toStringAsFixed(2)} ${cue.clips.join('+')}';
}

/// Advances the clock and returns the cues that fell due. Cues already
/// stale when the clock gets there (after a long background stretch) are
/// dropped instead of read out late.
class SessionRunner {
  SessionRunner(this.engine, this.script, {this.bundledCountIn = false})
    : planSeconds = engine.phases
          .where((p) => p.kind != PhaseKind.prep)
          .fold(0.0, (s, p) => s + p.seconds) {
    _load();
  }

  final SessionEngine engine;
  final SessionScript script;
  final double planSeconds;
  final bool bundledCountIn;
  List<VoiceCue> _cues = const [];
  List<FiredCue> _pendingEnd = const [];
  final Set<int> _fired = {};
  int _gen = -1;
  VoiceCue? _skippedPrepGo;

  static double tolerance(VoiceCue c, {bool bundledCountIn = false}) =>
      c.onBeat &&
          c.speechWindow != null &&
          !(bundledCountIn && c.orderedOpening)
      ? VoiceCue.onBeatStartTolerance
      : switch (c.priority) {
          CuePriority.count => .6,
          CuePriority.call => 1.5,
          CuePriority.info => 2.5,
          CuePriority.coach => 2.0,
        };

  double _tolerance(VoiceCue cue) => tolerance(
    cue,
    bundledCountIn:
        bundledCountIn && (script.lang == 'zh' || script.lang == 'en'),
  );

  /// Cues of the phase on now.
  List<VoiceCue> get cues => _cues;

  void _load() {
    _pendingEnd = const [];
    _gen = engine.generation;
    _cues = engine.endedEarly
        ? const []
        : engine.inSkippedCountIn && _skippedPrepGo != null
        ? [_skippedPrepGo!]
        : script.cues(
            engine.phase,
            planSeconds: planSeconds,
            bySkip: engine.enteredBySkip,
          );
    _fired.clear();
  }

  List<FiredCue> update(double t, {bool waitForGuideSpeech = false}) {
    _advance(t, waitForGuideSpeech: waitForGuideSpeech);
    final nextCues = _due(t);
    if (_pendingEnd.isEmpty) return nextCues;
    final exitCues = _pendingEnd;
    _pendingEnd = const [];
    final countdownStarted = nextCues.any(
      (fired) => fired.cue.onBeat && fired.time <= exitCues.first.time + 1e-9,
    );
    return [
      for (final fired in exitCues)
        if (t - fired.time <= _tolerance(fired.cue) &&
            (!countdownStarted || !fired.cue.onBeat))
          fired,
      ...nextCues,
    ];
  }

  // A timer tick and a late tap can both observe a natural phase change.
  // Keep the endpoint until the next cue delivery, then apply freshness
  // and countdown precedence at the actual delivery time.
  bool _advance(double t, {bool waitForGuideSpeech = false}) {
    final previousCues = _gen == engine.generation && engine.phase.isWork
        ? _cues
        : const <VoiceCue>[];
    final workSeconds = engine.phase.seconds;
    final workEnd = engine.phaseStart + workSeconds;
    if (!engine.update(t, waitForGuideSpeech: waitForGuideSpeech)) return false;
    var exits = const <FiredCue>[];
    if (previousCues.isNotEmpty &&
        (engine.phaseStart - workEnd).abs() <=
            SessionEngine.phaseEndTolerance) {
      exits = [
        for (final (i, cue) in previousCues.indexed)
          if (cue.atWorkEnd &&
              !_fired.contains(i) &&
              (cue.at - workSeconds).abs() <= SessionEngine.phaseEndTolerance)
            FiredCue(workEnd, cue),
      ];
    }
    _load();
    _pendingEnd = exits;
    return true;
  }

  List<FiredCue> _due(double t) {
    final out = <FiredCue>[];
    // Several phases may have passed (background): only the current one speaks.
    if (engine.generation != _gen) _load();
    final local = t - engine.phaseStart;
    for (var i = 0; i < _cues.length; i++) {
      final c = _cues[i];
      if (c.atWorkEnd || _fired.contains(i) || c.at > local + 1e-9) continue;
      _fired.add(i);
      if (local - c.at <= _tolerance(c)) {
        out.add(FiredCue(engine.phaseStart + c.at, c));
      }
    }
    return out;
  }

  void skip(double t, {bool playCountedGo = true}) {
    if (engine.inSkippedCountIn || engine.done || _advance(t)) return;
    final go = playCountedGo ? script.skippedPrepGo(engine.phase) : null;
    engine.skip(t, countedGoSeconds: go?.speechWindow ?? 0);
    _skippedPrepGo = engine.inSkippedCountIn ? go : null;
    _load();
  }

  void previous(double t, {bool restartFirstSegment = false}) {
    engine.previous(t, restartFirstSegment: restartFirstSegment);
    _load();
  }

  bool skipSegment(double t) {
    if (!engine.skipSegment(t)) return false;
    _load();
    return true;
  }

  bool completeTimedPhase(double t) {
    if (!engine.completeTimedPhase(t)) return false;
    _load();
    return true;
  }

  /// Move the remaining countdown without replaying the rest introduction
  /// or a countdown tick already passed at the moment of extension.
  bool extendRest(double t, {double seconds = 15}) {
    if (!engine.extendRest(t, seconds: seconds)) return false;
    _load();
    final local = t - engine.phaseStart;
    for (var i = 0; i < _cues.length; i++) {
      if (_cues[i].at <= local + 1e-9) _fired.add(i);
    }
    return true;
  }

  void finish(double t) {
    engine.finish(t);
    _load();
  }

  /// The voice source gained clips (a catalogue prefetch finished): rebuild
  /// the current phase's cues; those already due by [t] stay spent, so
  /// nothing past is read out late. A source ready before the first tick must
  /// leave this generation's unconsumed zero-second introduction pending.
  void refreshVoice(double t) {
    if (engine.done) return;
    final local = t - engine.phaseStart;
    final pendingStart =
        engine.generation == _gen && _fired.isEmpty && local.abs() <= 1e-9;
    _load();
    if (pendingStart) return;
    for (var i = 0; i < _cues.length; i++) {
      if (_cues[i].at <= local + 1e-9) _fired.add(i);
    }
  }

  /// 完成本组; returns the cues of the phase it leads into.
  List<FiredCue> completeSet(double t) {
    if (!engine.completeSet(t)) return const [];
    return _due(t);
  }

  void restartWith(
    List<SessionPhase> phases,
    double t, {
    int? fromItemIndex,
    bool withRest = false,
  }) {
    engine.restartWith(
      phases,
      t,
      fromItemIndex: fromItemIndex,
      withRest: withRest,
    );
    _load();
  }
}
