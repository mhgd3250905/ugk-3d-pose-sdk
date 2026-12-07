// Merged from SmartFit@e8981ee lib/voice/session_script.dart (one timeline
// per phase; sets, rounds, the drill-pack lines; fixed calls first, flexible
// lines only where they fit whole) and HipLab@99fcc83
// lib/hip/voice/session_script.dart (rhythm counting by kit phases: the
// count with the go word, the back word, 3-2-1 inside long holds, the last
// rep in full; the kit voice script; the side-switch gap widened so its line
// ends [switchMargin] before the 3-2-1).
//
// Changes for ugk_trainer: the clips come from a [VoiceSource] by meaning
// ([VoiceCall], [DrillLine]); a line with a missing clip is never said in
// part (phrases are all-or-nothing, a fixed call keeps only what exists),
// so a voice language without clips degrades to chimes plus the on-screen
// countdown (decision B); self-paced sets get their start call only.
// Not carried over (HipLab app features, stay in the app): routine names in
// the intro, authored dose / tip strings (textKey), the tight-side extra set
// (D-01) and the hip assessment. Pure Dart.
import 'dart:math' as math;

import 'package:ugk_coach/ugk_coach.dart';

import '../engine/session.dart';
import '../rhythm/rhythm.dart';
import 'voice_cue.dart';
import 'voice_source.dart';

part 'voice_guide_script.dart';

/// Silence kept between two lines.
const lineGap = .35;

/// Extra room before the countdown (audio session activation / loading can
/// start a line a little late).
const countdownMargin = .5;

/// Room before the next rep count when a key point is spoken between two
/// counts.
const repGapAfter = .6;

class SessionScript {
  SessionScript({
    required this.source,
    this.lang = 'zh',
    this.switchSeconds = 5,
  });

  final VoiceSource source;

  /// Voice-language code.
  final String lang;

  /// Shortest side-switch gap.
  final int switchSeconds;

  /// Room kept between the end of the switch line and the 3-2-1, so the
  /// line is not still sounding when 「三」 comes (HipLab Android voice fix
  /// 2026-10-19).
  static const switchMargin = 0.4;

  /// The source has voice in [lang]; otherwise only chimes are played.
  bool get voiced => source.supports(lang);

  final Set<String> _subtitled = {};

  double len(List<String> clips) => source.total(clips, lang: lang);
  bool _has(String k) => source.has(k, lang: lang);
  bool whole(List<String> clips) => clips.isNotEmpty && clips.every(_has);
  List<String> _strip(List<String> clips) => clips.where(_has).toList();
  List<String> _phrase(List<String> p) => whole(p) ? p : const [];

  String? call(VoiceCall c) {
    final k = source.call(c);
    return k != null && _has(k) ? k : null;
  }

  /// A move's own line key, or null when it has none in [lang].
  String? own(String exerciseId, DrillLine line) {
    final packId = switch (line) {
      DrillLine.name => 'name',
      DrillLine.cue1 => 'primaryCue',
      _ => null,
    };
    final packKey = packId == null
        ? null
        : source.voiceGuideClipKey(exerciseId, packId, lang: lang);
    final k = packKey ?? source.drill(exerciseId, line);
    if (k == null || !_has(k)) return null;
    if (line != DrillLine.name && line != DrillLine.finish) _subtitled.add(k);
    return k;
  }

  KitVoice? kit(String? exerciseId) =>
      exerciseId == null ? null : source.kitVoice(exerciseId);

  List<String> cueKeys(String exerciseId) => [
    for (final l in const [DrillLine.cue1, DrillLine.cue2, DrillLine.cue3])
      ?own(exerciseId, l),
  ];

  List<String> _coach(KitVoice v) {
    final out = <String>[];
    for (final c in v.coach) {
      if (_has(c)) {
        _subtitled.add(c);
        out.add(c);
      }
    }
    return out;
  }

  String? _subtitle(List<String> clips) {
    for (final c in clips) {
      if (_subtitled.contains(c)) return source.line(c, lang: lang);
    }
    return null;
  }

  /// "3 组，每侧 12 次"; empty when any part cannot be said.
  List<String> dose(PlanItem i, {bool withSets = true}) {
    final amount = i.mode == DoseMode.reps
        ? _phrase(source.repsPhrase(i.reps ?? 10))
        : _phrase(source.secondsPhrase(i.workSeconds ?? 30));
    if (amount.isEmpty) return const [];
    final per = i.perSide ? call(VoiceCall.perSide) : null;
    if (i.perSide && per == null) return const [];
    final sets = withSets && i.sets > 1
        ? _phrase(source.setsPhrase(i.sets))
        : const <String>[];
    if (withSets && i.sets > 1 && sets.isEmpty) return const [];
    return [...sets, ?per, ...amount];
  }

  _Timeline _countInTimeline(SessionPhase phase, {bool guided = false}) =>
      _Timeline(
        this,
        limit: phase.seconds - 3 - countedGoSeconds(phase) - countdownMargin,
      )..fixAll(_countIn(phase, guided: guided));

  List<VoiceCue> _countdown(double end, {int from = 3}) => [
    for (var k = from; k >= 1; k--)
      if (end - k > 0.5)
        VoiceCue(end - k, [
          'chime.tick',
          ...source.number(k),
        ], CuePriority.count),
  ];

  List<VoiceCue> _countIn(SessionPhase phase, {bool guided = false}) {
    final end = phase.seconds;
    if (phase.repCountTiming == RepCountTiming.legacy) {
      return guided ? _guideCountdown(end) : _countdown(end);
    }
    final go = _countedGoClips(phase.exerciseId, end - 3);
    final lead = _countedGoLead(go, end - 3);
    return [
      for (var k = 3; k >= 1; k--)
        if (end >= k + lead)
          VoiceCue(
            end - lead - k,
            [
              'chime.tick',
              ..._fitBeatSpeech([_beatNumber(k, guided: guided)], 1),
            ],
            CuePriority.count,
            onBeat: true,
            speechWindow: 1,
            orderedOpening: true,
            openingDigit: k,
          ),
      if (go.isNotEmpty) _countedGoCue(go, at: end - lead, lead: lead),
    ];
  }

  List<String> _countedGoClips(String? id, double limit) {
    final voiceKit = kit(id);
    return _fitBeatSpeech([
      _guideCommon('p.go'),
      [?call(VoiceCall.go)],
      if (voiceKit != null && _has(voiceKit.go)) [voiceKit.go],
    ], limit);
  }

  double _countedGoLead(List<String> clips, double available) => clips.isEmpty
      ? 0
      : math.min(available, len(clips) + VoiceCue.onBeatStartTolerance);

  /// Time reserved immediately before counted work for the start recording.
  double countedGoSeconds(SessionPhase phase) =>
      phase.repCountTiming == RepCountTiming.beatStart
      ? _countedGoLead(
          _countedGoClips(phase.exerciseId, phase.seconds - 3),
          phase.seconds - 3,
        )
      : 0;

  VoiceCue? skippedPrepGo(SessionPhase phase) {
    if (phase.kind != PhaseKind.prep ||
        phase.repCountTiming != RepCountTiming.beatStart) {
      return null;
    }
    final clips = _countedGoClips(phase.exerciseId, double.infinity);
    return clips.isEmpty
        ? null
        : _countedGoCue(clips, lead: _countedGoLead(clips, double.infinity));
  }

  VoiceCue _countedGoCue(
    List<String> clips, {
    double at = 0,
    required double lead,
  }) => VoiceCue(
    at,
    clips,
    CuePriority.call,
    onBeat: true,
    speechWindow: lead,
    orderedOpening: true,
  );

  List<String> _beatNumber(int rep, {bool guided = false}) {
    final count = guided ? _guideCommon('n.$rep') : const <String>[];
    return count.isEmpty ? _phrase(source.number(rep)) : count;
  }

  List<String> _fitBeatSpeech(List<List<String>> candidates, double seconds) {
    for (final clips in candidates) {
      if (clips.isNotEmpty && len(clips) <= seconds + 1e-9) return clips;
    }
    return const [];
  }

  /// "下一个动作，`intro`，`dose`" with shorter fall-backs.
  List<List<String>> _preview(
    VoiceCall lead,
    String id,
    PlanItem item, {
    bool withSets = true,
  }) {
    final l = call(lead);
    final name = own(id, DrillLine.name);
    if (l == null) {
      return [
        if (name != null) [name],
      ];
    }
    final d = dose(item, withSets: withSets);
    final intro = own(id, DrillLine.intro);
    final first = item.perSide ? kit(id)?.firstSide : null;
    final side = first != null && _has(first) ? [first] : const <String>[];
    return [
      if (intro != null && d.isNotEmpty) [l, intro, ...d, ...side],
      if (name != null && d.isNotEmpty) [l, name, ...d, ...side],
      if (intro != null) [l, intro, ...side],
      if (name != null) [l, name, ...side],
      if (name != null) [name],
    ];
  }

  /// Minimum room to speak a new action's name before the opening count-in.
  double openingNameSeconds(SessionPhase phase) {
    final id = phase.exerciseId;
    if (id == null ||
        (phase.kind != PhaseKind.prep && phase.nextExerciseId == null)) {
      return phase.seconds;
    }
    final name = own(id, DrillLine.name);
    if (name == null) return phase.seconds;
    final lead = phase.repCountTiming == RepCountTiming.beatStart
        ? SessionBuilder.minimumCountedLeadInSeconds
        : 3.0;
    return math.max(
      phase.seconds,
      (lead + len([name]) + countdownMargin).ceilToDouble(),
    );
  }

  /// Written intro of a move ("名字：要点") for the fallback when it has no
  /// recorded name / key point; null when the source has no text either.
  String? introText(String id) {
    final name = source.drillText(id, DrillLine.name, lang: lang);
    final cue =
        source.drillText(id, DrillLine.cue1, lang: lang) ??
        source.drillText(id, DrillLine.intro, lang: lang);
    if (name == null && cue == null) return null;
    if (name == null || cue == null) return name ?? cue;
    return lang == 'zh' ? '$name：$cue' : '$name: $cue';
  }

  /// Before a move: its preview ("第一个 / 下一个动作，名字，剂量") then its
  /// first key point (name + primaryCue = the intro). A move without a
  /// recorded name still gets the lead call and dose, carrying its written
  /// intro as the subtitle; a recorded name without a recorded key point
  /// carries the key point's text.
  bool _placeIntro(
    _Timeline t,
    VoiceCall lead,
    String id,
    PlanItem item, {
    bool withSets = true,
  }) {
    final previews = _preview(lead, id, item, withSets: withSets);
    final cues = cueKeys(id);
    final text = introText(id);
    if (previews.isEmpty) {
      final l = call(lead);
      final d = dose(item, withSets: withSets);
      return t.place(
        [
          if (l != null && d.isNotEmpty) [l, ...d],
          ?(l == null ? null : [l]),
        ],
        CuePriority.info,
        subtitle: text,
      );
    }
    final cueText = cues.isEmpty
        ? source.drillText(id, DrillLine.cue1, lang: lang)
        : null;
    // The dose matters more than the point: never drop it to make room.
    final withDose = previews.where((pv) => pv.length > 2).toList();
    final placed =
        cues.isNotEmpty &&
        t.placeGroup([
          for (final pv in withDose.isEmpty ? previews : withDose)
            [
              (pv, CuePriority.info),
              ([cues.first], CuePriority.coach),
            ],
        ]);
    if (placed) return true;
    final previewPlaced = t.place(
      previews,
      CuePriority.info,
      subtitle: cueText,
    );
    // An available key point is part of the full intro. If it could not fit,
    // let rest try again with a shorter opener.
    return cues.isEmpty && previewPlaced;
  }

  /// Seconds the prep phase before [item] ([id]) needs so the welcome, the
  /// intro (name + primary key point) and 准备 all fit before the 3-2-1;
  /// never less than [minimum]. Lines a prepared source will have count.
  double prepSecondsFor(
    PlanItem item,
    String id, {
    required double minimum,
    required double planSeconds,
  }) {
    double l(List<String> k) =>
        k.every((c) => source.expected(c, lang: lang)) ? len(k) + lineGap : 0;
    String? key(VoiceCall c) {
      final k = source.call(c);
      return k != null && source.expected(k, lang: lang) ? k : null;
    }

    String? line(DrillLine d) {
      final k = source.drill(id, d);
      return k != null && source.expected(k, lang: lang) ? k : null;
    }

    final welcome = key(VoiceCall.welcome);
    final total = key(VoiceCall.total);
    final m = source.minutesPhrase((planSeconds / 60).round().clamp(1, 600));
    final w = welcome == null
        ? 0.0
        : total != null && m.isNotEmpty && l([welcome, total, ...m]) > 0
        ? l([welcome, total, ...m])
        : l([welcome]);
    final lead = key(VoiceCall.first);
    final name = line(DrillLine.intro) ?? line(DrillLine.name);
    final d = dose(item);
    final pv = lead == null
        ? 0.0
        : name == null
        ? l([lead, ...d])
        : l([lead, name, ...d]);
    final cue = line(DrillLine.cue1);
    final c = cue == null ? 0.0 : l([cue]);
    final ready = key(VoiceCall.ready);
    final r = ready == null ? 0.0 : l([ready]) + .2;
    final before = source.voiceGuide(id)?.before ?? const <String>[];
    final guideIntro = [for (final common in before) ..._guideCommon(common)];
    final spoken = w + pv + c + r + (guideIntro.isEmpty ? 0 : l(guideIntro));
    if (spoken <= 0) return minimum;
    final go = item.mode == DoseMode.reps
        ? _countedGoLead(_countedGoClips(id, double.infinity), double.infinity)
        : 0;
    final need = spoken + 3 + go + countdownMargin + .4;
    return need > minimum ? need.ceilToDouble() : minimum;
  }

  // ── side switch ───────────────────────────────────────────────────────

  /// What is said when the side switches: 慢慢还原 after a hold (kit), then
  /// 换左边 / 换右边.
  List<String> switchClips(PlanItem item, Rhythm rhythm, Side side) {
    final k = kit(item.exerciseId);
    return _strip([
      'chime.end',
      if (k != null && !rhythm.counted) k.end,
      ?call(side == Side.left ? VoiceCall.switchLeft : VoiceCall.switchRight),
    ]);
  }

  /// The side-switch gap: [switchSeconds], longer when the switch line
  /// would not end [switchMargin] before the 3-2-1. Whole seconds. Pass it
  /// to [SessionBuilder.switchSecondsFor].
  double switchSecondsFor(PlanItem item, Rhythm rhythm, Side side) {
    final need =
        (len(switchClips(item, rhythm, side)) + switchMargin).ceil() + 3;
    return math.max(switchSeconds, need).toDouble();
  }

  // ── cues ──────────────────────────────────────────────────────────────

  /// Cues for [p] (times relative to the phase start). [planSeconds]: the
  /// session length for the intro; [bySkip]: entered with 跳过 (no praise
  /// for the move that was skipped).
  List<VoiceCue> cues(
    SessionPhase p, {
    required double planSeconds,
    bool bySkip = false,
  }) {
    switch (p.kind) {
      case PhaseKind.prep:
        return _prep(p, planSeconds);
      case PhaseKind.work:
        return _guidedWork(p) ?? _work(p);
      case PhaseKind.switchSide:
        if (p.afterGuidedSet && !bySkip) {
          return _queuedGuideCues(_countInTimeline(p, guided: true).cues);
        }
        final guided =
            p.exerciseId != null && source.voiceGuide(p.exerciseId!) != null;
        final item = p.item == null
            ? null
            : p.segment?.toPlanItem(p.item!) ?? p.item;
        final clips = item == null
            ? _strip([
                'chime.end',
                ?call(
                  p.side == Side.left
                      ? VoiceCall.switchLeft
                      : VoiceCall.switchRight,
                ),
              ])
            : switchClips(
                item,
                p.rhythm ?? _rhythmOfSwitch(p),
                p.side ?? Side.left,
              );
        if (p.repCountTiming == RepCountTiming.beatStart) {
          final t = _countInTimeline(p, guided: guided);
          t.place([
            clips,
            ['chime.end'],
          ], CuePriority.call);
          return guided ? _queuedGuideCues(t.cues) : t.cues;
        }
        return [
          if (clips.isNotEmpty) VoiceCue(0, clips, CuePriority.call),
          ...(guided ? _guideCountdown(p.seconds) : _fixedCountdown(p.seconds)),
        ];
      case PhaseKind.rest:
      case PhaseKind.roundRest:
        if (p.afterGuidedSet && !bySkip) {
          final t = _countInTimeline(p, guided: true);
          final next = p.exerciseId;
          final item = p.item;
          if (p.nextExerciseId != null && next != null && item != null) {
            _placeIntro(
              t,
              VoiceCall.next,
              next,
              p.segment?.toPlanItem(item) ?? item,
            );
            _placeGuideBefore(
              t,
              next,
              counted: p.repCountTiming == RepCountTiming.beatStart,
            );
          } else if (p.set > 1 && p.sets > 1) {
            final opener = _guidedRestOpenerSeconds(p);
            final openerEnd = opener > 0 ? opener + lineGap : 0.0;
            final from = math.max(1.5, openerEnd);
            final prompts = _setPromptAlternatives(p, guided: true);
            if (prompts.isNotEmpty) {
              final onBeat = p.repCountTiming == RepCountTiming.beatStart;
              final placed = t.place(
                prompts,
                CuePriority.info,
                from: from,
                onBeat: onBeat,
              );
              if (!placed && openerEnd < 1.5) {
                t.place(
                  prompts,
                  CuePriority.info,
                  from: openerEnd,
                  onBeat: onBeat,
                );
              }
            }
          }
          return _queuedGuideCues(t.cues);
        }
        return _rest(p, bySkip);
      case PhaseKind.done:
        if (p.afterGuidedSet && !bySkip) {
          return const [
            VoiceCue(0, ['chime.finish'], CuePriority.call),
          ];
        }
        final clips = _strip(['chime.finish', ?call(VoiceCall.finish)]);
        return [if (clips.isNotEmpty) VoiceCue(0, clips, CuePriority.call)];
    }
  }

  /// Candidate lines announcing the upcoming set during inter-set rest:
  /// prefers the explicit ordinal ("第 2 组") / "最后一组", falling back to
  /// "再来一组" (`p.again` / kit `nextSet`) when ordinal clips are not packed.
  List<List<String>> _setPromptAlternatives(
    SessionPhase p, {
    required bool guided,
  }) {
    final ordinal = _phrase(source.ordinalSet(p.set, lang: lang));
    final last = guided
        ? _guideCommon('p.last_set')
        : [?call(VoiceCall.lastSet)];
    final kitNext = kit(p.exerciseId)?.nextSet;
    final again = guided
        ? _guideCommon('p.again')
        : [
            ?call(VoiceCall.again),
            if (call(VoiceCall.again) == null &&
                kitNext != null &&
                _has(kitNext))
              kitNext,
          ];
    return [
      if (p.set == p.sets) ...[
        if (ordinal.isNotEmpty && last.isNotEmpty) [...ordinal, ...last],
        if (ordinal.isNotEmpty) ordinal,
        if (last.isNotEmpty) last,
        if (again.isNotEmpty) again,
      ] else ...[
        if (ordinal.isNotEmpty) ordinal,
        if (again.isNotEmpty) again,
      ],
    ];
  }

  /// The switch phase carries no rhythm; a hold is any time dose here.
  Rhythm _rhythmOfSwitch(SessionPhase p) =>
      p.item?.mode == DoseMode.time ? Rhythm.timedHold : Rhythm.selfPacedReps;

  List<VoiceCue> _fixedCountdown(double end, {int from = 3}) => [
    for (final c in _countdown(end, from: from))
      if (_strip(c.clips).isNotEmpty)
        VoiceCue(c.at, _strip(c.clips), c.priority),
  ];

  List<VoiceCue> _prep(SessionPhase p, double planSeconds) {
    final id = p.exerciseId;
    final guided = id != null && source.voiceGuide(id) != null;
    final t = _countInTimeline(p, guided: guided);
    final ready = guided ? _guideCommon('p.ready') : [?call(VoiceCall.ready)];
    if (ready.isNotEmpty) {
      final at = p.seconds - 3 - countedGoSeconds(p) - len(ready) - .2;
      if (at >= 0) t.fix(VoiceCue(at, ready, CuePriority.call));
    }
    final minutes = (planSeconds / 60).round().clamp(1, 600);
    final welcome = call(VoiceCall.welcome);
    final total = call(VoiceCall.total);
    final m = _phrase(source.minutesPhrase(minutes));
    t.place([
      if (welcome != null && total != null && m.isNotEmpty)
        [welcome, total, ...m],
      ?(welcome == null ? null : [welcome]),
    ], CuePriority.info);
    if (id != null && p.item != null) {
      _placeIntro(
        t,
        VoiceCall.first,
        id,
        p.segment?.toPlanItem(p.item!) ?? p.item!,
      );
      _placeGuideBefore(
        t,
        id,
        counted: p.repCountTiming == RepCountTiming.beatStart,
      );
    }
    return guided ? _queuedGuideCues(t.cues) : t.cues;
  }

  List<VoiceCue> _rest(SessionPhase p, bool bySkip) {
    final id = p.exerciseId;
    final next = p.nextExerciseId != null && id != null && p.item != null;
    if (!next) return _restWith(p, bySkip, 0).$1;
    // Before a new move its intro (name + primary key point) comes first:
    // when it does not fit after the full "做得好，休息 15 秒", say a
    // shorter opener (the screen still shows the rest time).
    final first = _restWith(p, bySkip, 0);
    if (first.$2) return first.$1;
    for (var skip = 1; skip < first.$3; skip++) {
      final r = _restWith(p, bySkip, skip);
      if (r.$2) return r.$1;
    }
    return first.$1;
  }

  /// Rest cues with the first [skipOpeners] opener alternatives left out;
  /// also whether the next move's intro was placed whole, and how many
  /// opener alternatives there are.
  (List<VoiceCue>, bool, int) _restWith(
    SessionPhase p,
    bool bySkip,
    int skipOpeners,
  ) {
    final rest = p.seconds.round();
    final id = p.exerciseId;
    final next = p.nextExerciseId != null && id != null && p.item != null;
    final guideNext = id != null && source.voiceGuide(id) != null;
    final t = _countInTimeline(p, guided: guideNext);
    final r = call(VoiceCall.rest);
    final secs = _phrase(source.secondsPhrase(rest));
    final tails = <List<String>>[
      if (r != null && secs.isNotEmpty) [r, ...secs],
      ?(r == null ? null : [r]),
    ];
    final doneId = p.doneExerciseId;
    String? doneLine;
    if (doneId != null && !bySkip) {
      doneLine = own(doneId, DrillLine.finish);
      final end = kit(doneId)?.end;
      if (doneLine == null && end != null && _has(end)) doneLine = end;
    }
    final nice = bySkip ? null : call(VoiceCall.nice);
    final heads = <List<String>>[
      if (p.kind == PhaseKind.roundRest) ...[
        ?(call(VoiceCall.roundDone) == null
            ? null
            : ['chime.end', call(VoiceCall.roundDone)!]),
      ] else ...[
        ?(doneLine == null ? null : ['chime.end', doneLine]),
        ?(nice == null ? null : ['chime.end', nice]),
      ],
      ['chime.end'],
    ];
    final openers = [
      for (final h in heads)
        for (final tail in tails) [...h, ...tail],
      ['chime.end'],
    ];
    t.place(
      openers.sublist(skipOpeners.clamp(0, openers.length - 1)),
      CuePriority.call,
    );
    var introduced = true;
    if (p.kind == PhaseKind.roundRest && p.round > 0) {
      t.place([
        _phrase(source.ordinalRound(p.round, lang: lang)),
      ], CuePriority.info);
    }
    if (next) {
      // Before a new move: what it is, how much, then its first key point.
      final placed = _placeIntro(
        t,
        VoiceCall.next,
        id,
        p.segment?.toPlanItem(p.item!) ?? p.item!,
        withSets: p.rounds == 0 || p.sets > 1,
      );
      introduced = placed;
      _placeGuideBefore(
        t,
        id,
        counted: p.repCountTiming == RepCountTiming.beatStart,
      );
      final cues = cueKeys(id);
      if (placed && cues.length > 1) {
        t.place([
          [cues[1]],
        ], CuePriority.coach);
      }
    } else if (id != null) {
      // Between sets of the same move: which set, then the move's rest tip.
      if (p.set > 1 && p.sets > 1) {
        final prompts = _setPromptAlternatives(p, guided: guideNext);
        if (prompts.isNotEmpty) {
          t.place(
            prompts,
            CuePriority.info,
            onBeat:
                p.repCountTiming == RepCountTiming.beatStart && p.set == p.sets,
          );
        }
      }
      final tip = own(id, DrillLine.rest);
      final cues = cueKeys(id);
      for (final line in [
        ?(tip == null ? null : [tip]),
        if (cues.isNotEmpty) [cues.last],
      ]) {
        if (t.place(
          [line],
          CuePriority.coach,
          from: t.limit - len(line) - 1.5,
        )) {
          break;
        }
      }
    }
    return (
      guideNext ? _queuedGuideCues(t.cues) : t.cues,
      introduced,
      openers.length,
    );
  }

  /// Key points for this side: on the second side the move's own
  /// side_switch line takes the place of the primary point.
  List<String> _sideLines(SessionPhase p, String id) {
    final c = cueKeys(id);
    final sw = p.side == Side.left ? own(id, DrillLine.sideSwitch) : null;
    if (sw == null) return c;
    return [sw, ...c.skip(1)];
  }

  List<VoiceCue> _work(SessionPhase p) {
    final out = _workCues(p);
    final id = p.exerciseId;
    // No recorded key point anywhere: the start call carries the written one
    // so the move is still coached on screen while the counts play.
    if (id == null || out.isEmpty || kit(id) != null) return out;
    if (cueKeys(id).isNotEmpty || out.any((c) => c.subtitle != null)) {
      return out;
    }
    final text = source.drillText(id, DrillLine.cue1, lang: lang);
    if (text == null) return out;
    final first = out.first;
    return [
      VoiceCue(
        first.at,
        first.clips,
        first.priority,
        subtitle: text,
        onBeat: first.onBeat,
        speechWindow: first.speechWindow,
        orderedOpening: first.orderedOpening,
        openingDigit: first.openingDigit,
      ),
      ...out.skip(1),
    ];
  }

  List<VoiceCue> _workCues(SessionPhase p) {
    if (p.startsRepsOnBeat) return _beatStartWork(p);
    final id = p.exerciseId;
    final rhythm = p.rhythm ?? Rhythm.timedHold;
    final v = kit(id);
    final firstSide = p.side == Side.right;
    final segmentName = p.segment == null || id == null
        ? null
        : own(id, DrillLine.name);
    final goKey =
        segmentName ??
        (v != null && _has(v.go)
            ? v.go
            : call(firstSide ? VoiceCall.goRight : VoiceCall.go) ??
                  call(VoiceCall.go));
    if (p.selfPaced) return _selfPaced(p, id, goKey);
    if (rhythm.counted && !rhythm.derived) {
      return _rhythmCues(p, rhythm, v, startClip: segmentName);
    }
    if (rhythm.counted) return _derivedCues(p, id, goKey);
    return _hold(p, id, goKey, v);
  }

  List<VoiceCue> _beatStartWork(SessionPhase p, {PoseHubVoiceGuide? guide}) {
    final count = p.reps!;
    final beat = p.repBeatSeconds;
    final id = p.exerciseId;
    final voiceKit = kit(id);
    final t = _Timeline(this, limit: p.seconds);
    for (var rep = 1; rep <= count; rep++) {
      final number = p.repCountOffset + rep;
      final kitCount = voiceKit?.countClip(number);
      final guidedCount = guide?.countKey == null
          ? const <String>[]
          : _guideCommon(guide!.countKey!.replaceAll('{rep}', '$number'));
      final clips = _fitBeatSpeech([
        guidedCount,
        if (kitCount != null && _has(kitCount)) [kitCount],
        _beatNumber(number),
      ], beat);
      t.fix(
        VoiceCue(
          (rep - 1) * beat,
          [
            if (number == 1) 'chime.start' else if (clips.isEmpty) 'chime.tick',
            ...clips,
          ],
          CuePriority.count,
          onBeat: true,
          speechWindow: beat,
          orderedOpening: number == 1,
        ),
      );
      final beforeFinal =
          (p.endsCountedSet && rep == count - 1) ||
          (p.precedesFinalCountedRep && rep == count);
      if (beforeFinal) {
        _fixLastRepReminder(
          t,
          beatStart: (rep - 1) * beat,
          beat: beat,
          countClips: clips,
          voiceKit: voiceKit,
        );
      }
    }

    if (guide != null && id != null) {
      _placeGuidedBeatCoaching(t, p, id, guide);
      return _queuedGuideCues(t.cues);
    }

    final phases = p.rhythm!.phasesFor(hold: p.holdSeconds);
    for (var rep = 1; rep <= count; rep++) {
      var at = (rep - 1) * beat;
      for (final (i, part) in phases.indexed) {
        final side = part.side;
        final sideStarts =
            side != null && (i == 0 || phases[i - 1].side != side);
        final clips = _strip([
          if (sideStarts) ?source.sideWord(side),
          ?part.cueFor(rep),
        ]);
        if (clips.isNotEmpty) {
          t.place(
            [clips],
            CuePriority.coach,
            from: at + part.cueAt,
            until: rep * beat,
            gapAfter: repGapAfter,
          );
        }
        at += part.seconds;
      }
    }
    final lines = voiceKit != null
        ? _coach(voiceKit)
        : id == null
        ? const <String>[]
        : _sideLines(p, id);
    if (lines.isNotEmpty) {
      final pick = p.side == Side.left ? 0 : p.set.clamp(0, 99) % lines.length;
      // Find room between the fixed numbers without displacing a beat.
      t.place(
        [
          [lines[pick]],
          for (final (i, line) in lines.indexed)
            if (i != pick) [line],
        ],
        CuePriority.coach,
        gapAfter: repGapAfter,
      );
    }
    return t.cues;
  }

  void _fixLastRepReminder(
    _Timeline timeline, {
    required double beatStart,
    required double beat,
    required List<String> countClips,
    required KitVoice? voiceKit,
  }) {
    const margin = VoiceCue.onBeatStartTolerance;
    final free = beat - len(countClips) - 2 * margin;
    final clips = _fitBeatSpeech([
      _guideCommon('p.last_rep'),
      [?call(VoiceCall.lastRep)],
      if (voiceKit != null && _has(voiceKit.lastRep)) [voiceKit.lastRep],
    ], free);
    if (clips.isEmpty) return;
    final window = len(clips) + margin;
    timeline.fix(
      VoiceCue(
        beatStart + beat - window,
        clips,
        CuePriority.call,
        onBeat: true,
        speechWindow: window,
      ),
    );
  }

  /// Self-paced set (完成本组): the start call and one key point; no count
  /// and no countdown – the user decides when the set is done.
  List<VoiceCue> _selfPaced(SessionPhase p, String? id, String? go) {
    final t = _Timeline(this, limit: p.seconds)
      ..fix(VoiceCue(0, ['chime.start', ?go], CuePriority.call));
    if (id != null) {
      final lines = _sideLines(p, id);
      if (lines.isNotEmpty) {
        final pick = p.side == Side.left
            ? lines.first
            : lines[p.set.clamp(0, 99) % lines.length];
        t.place([
          [pick],
        ], CuePriority.coach);
      }
    }
    return t.cues;
  }

  /// SmartFit repSeconds rhythm: each rep counted on its beat end.
  List<VoiceCue> _derivedCues(SessionPhase p, String? id, String? go) {
    final w = p.seconds;
    final reps = p.reps ?? 0;
    final rep = p.repSeconds ?? 3;
    final defaults = p.rhythm?.source == RhythmSource.dose;
    // The clock owns every default-paced rep. A long App segment name or
    // start phrase must yield to the first count, never suppress it.
    if (defaults && go != null && len([go]) + .3 > rep - .45) {
      go = null;
    }
    final t = _Timeline(this, limit: w)
      ..fix(VoiceCue(0, ['chime.start', ?go], CuePriority.call));
    final goLen = go == null ? 0.0 : len([go]);
    if (rep >= 1.6 || defaults) {
      for (var k = 1; k <= reps; k++) {
        final n = source.number(k);
        final clips = whole(n) && (!defaults || len(n) + .05 <= rep)
            ? n
            : _strip(['chime.tick']);
        if (clips.isEmpty) continue;
        final end = (w - len(clips) - .05).clamp(0.0, w);
        final at = (k * rep - (defaults ? .45.clamp(0.0, rep / 2) : .45)).clamp(
          0.0,
          end,
        );
        if ((!defaults || go != null) && at < goLen + .3 || at >= w) continue;
        t.fix(VoiceCue(at, clips, CuePriority.count));
      }
    } else if (reps >= 6) {
      final slow = call(VoiceCall.slow);
      if (slow != null) {
        t.place([
          [slow],
        ], CuePriority.coach);
      }
    }
    if (id != null) {
      final lines = _sideLines(p, id);
      if (lines.isNotEmpty) {
        // The preview before the move already said the first point, so set
        // 1 takes the second one… (second side: side_switch).
        final pick = p.side == Side.left
            ? lines.first
            : lines[p.set.clamp(0, 99) % lines.length];
        final others = [...lines]
          ..remove(pick)
          ..sort((a, b) => len([a]).compareTo(len([b])));
        t.place(
          [
            [pick],
            for (final o in others) [o],
          ],
          CuePriority.coach,
          gapAfter: repGapAfter,
        );
      }
    }
    return t.cues;
  }

  /// Kit / catalog rhythm (HipLab _repCues): "开始", then on every rep the
  /// count with the go word ("一，起"), the back word at the return
  /// ("落"), 3-2-1 inside holds of 6 s or more; rep k starts on a fixed
  /// beat and the last rep ends exactly when the phase ends.
  List<VoiceCue> _rhythmCues(
    SessionPhase p,
    Rhythm rhythm,
    KitVoice? v, {
    String? startClip,
  }) {
    final plan = rhythm.repPlan(
      reps: p.reps,
      hold: p.holdSeconds,
      seconds: p.seconds,
    );
    if (plan.reps == 0) return const [];
    final go = v != null && _has(v.go) ? v.go : call(VoiceCall.go);
    final lastRep = v != null && _has(v.lastRep)
        ? v.lastRep
        : call(VoiceCall.lastRep);
    // Any count the source has recorded is said (a custom 15 says 11…15
    // too); a count the source lacks falls back to the tick chime.
    String? count(int k) {
      final c = v?.countClip(k);
      if (c != null && _has(c)) return c;
      final n = source.number(k);
      return n.length == 1 && _has(n.single) ? n.single : null;
    }

    final raw = <VoiceCue>[
      VoiceCue(0, [
        'chime.start',
        if (startClip == null) ?go,
      ], CuePriority.call),
    ];
    for (var k = 1; k <= plan.reps; k++) {
      var t = plan.repStart(0, k);
      final last = k == plan.reps && plan.reps >= 3 && lastRep != null;
      for (final (i, ph) in plan.phases.indexed) {
        final word = ph.cueFor(k);
        // Alternating pair: the side word (右 → 左) as each side starts,
        // inside the one count.
        final sideStart =
            ph.side != null && (i == 0 || plan.phases[i - 1].side != ph.side);
        final sw = sideStart ? source.sideWord(ph.side!) : null;
        final side = sw != null && _has(sw) ? sw : null;
        if (i == 0) {
          raw.add(
            VoiceCue(t, [
              // A segment name and its first count are one utterance, so
              // the count cannot preempt the name at the same timestamp.
              if (k == 1) ?startClip,
              ?(last ? lastRep : count(k)),
              if ((last ? lastRep : count(k)) == null &&
                  side == null &&
                  (word == null || !_has(word)))
                'chime.tick',
              ?side,
              ?word,
            ], CuePriority.count),
          );
        } else if (side != null) {
          raw.add(VoiceCue(t, [side, ?word], CuePriority.count));
        } else if (word != null) {
          raw.add(VoiceCue(t + ph.cueAt, [word], CuePriority.count));
        }
        if (ph.id == 'hold' && ph.seconds >= 6) {
          for (var n = 3; n >= 1; n--) {
            raw.add(
              VoiceCue(t + ph.seconds - n, source.number(n), CuePriority.count),
            );
          }
        }
        t += ph.seconds;
      }
    }
    final out = [
      for (final c in raw)
        if (_strip(c.clips).isNotEmpty)
          VoiceCue(c.at, _strip(c.clips), c.priority),
    ]..sort((a, b) => a.at.compareTo(b.at));
    // Key points in the gaps between the counts, as a timed hold gets them:
    // a counted move is coached too, not only counted. The counts stay
    // fixed; a line that does not fit whole between two counts is skipped.
    // An alternating pair is one work phase, so this never repeats per side;
    // a per-side set's second side gets the side_switch line (_sideLines).
    final id = p.exerciseId;
    final lines = v != null
        ? [
            ...?(_coach(v).isEmpty ? null : [_coach(v).first]),
            if (p.seconds >= 40 && _coach(v).length > 1) _coach(v)[1],
          ]
        : id == null
        ? const <String>[]
        : _sideLines(p, id);
    if (lines.isEmpty) return out;
    final t = _Timeline(this, limit: p.seconds)..fixAll(out);
    final first = out.isEmpty ? 0.0 : out.first.at + len(out.first.clips);
    final span = (p.seconds - first).clamp(0, 1e9);
    var placed = false;
    for (var k = 0; k < lines.length; k++) {
      placed |= t.place(
        [
          [lines[k]],
        ],
        CuePriority.coach,
        from: first + span * k / lines.length,
        gapAfter: repGapAfter,
      );
    }
    if (placed) return t.cues;
    // A kit already speaks its go/back words on every rep (HipLab): keep
    // its counts. Otherwise fast reps (≈2 s) leave no gap a key point fits in: say the first one
    // right after the first count and let the counts it covers keep their
    // beat as a tick (the chime has its own channel), so the move is still
    // coached and no count is moved.
    if (v != null) return t.cues;
    final line = lines.first;
    final at = first + lineGap;
    final end = at + len([line]);
    if (end > p.seconds) return out;
    return [
      for (final c in out)
        if (c.at < end + repGapAfter && c.at + len(c.clips) > at - lineGap) ...[
          if (_strip(['chime.tick']).isNotEmpty)
            VoiceCue(c.at, _strip(['chime.tick']), c.priority),
        ] else
          c,
      VoiceCue(at, [line], CuePriority.coach, subtitle: _subtitle([line])),
    ]..sort((a, b) => a.at.compareTo(b.at));
  }

  /// Timed hold: start, halfway, ten seconds left, the countdown (5-4-3-2-1
  /// with a kit, else 3-2-1), key points spread over the gaps.
  List<VoiceCue> _hold(SessionPhase p, String? id, String? go, KitVoice? v) {
    final w = p.seconds;
    final from = v != null && w >= 8 ? v.countdown : 3;
    final t = _Timeline(this, limit: w - from - countdownMargin)
      ..fix(VoiceCue(0, ['chime.start', ?go], CuePriority.call))
      ..fixAll(_countdown(w, from: from));
    if (v != null) {
      final half = v.half, last10 = v.last10;
      if (w >= 30 && half != null) {
        t.fix(VoiceCue(w / 2, [half], CuePriority.info));
      }
      if (w >= 20 && last10 != null) {
        t.fix(VoiceCue(w - 10, [last10], CuePriority.call));
      }
    } else {
      final half = call(VoiceCall.half), ten = call(VoiceCall.tenLeft);
      if (w >= 40 && half != null) {
        t.fix(VoiceCue(w / 2, [half], CuePriority.info));
      }
      if (w >= 25 && ten != null) {
        t.fix(VoiceCue(w - 10, [ten], CuePriority.call));
      }
    }
    final lines = v != null
        ? [
            ...?(_coach(v).isEmpty ? null : [_coach(v).first]),
            if (w >= 40 && _coach(v).length > 1) _coach(v)[1],
          ]
        : id == null
        ? const <String>[]
        : _sideLines(p, id);
    // Spread the key points over the hold instead of back to back.
    final start = (go == null ? 0 : len([go])) + lineGap;
    final span = (t.limit - start).clamp(0, 1e9);
    for (var k = 0; k < lines.length; k++) {
      t.place(
        [
          [lines[k]],
        ],
        CuePriority.coach,
        from: start + span * k / lines.length,
      );
    }
    return t.cues;
  }
}

/// One phase's lines with their real lengths; nothing ever overlaps.
class _Timeline {
  _Timeline(this.script, {required this.limit});

  final SessionScript script;

  /// Flexible lines must end by this time (phase-local seconds).
  final double limit;
  final _taken = <(double, double)>[];
  final _cues = <VoiceCue>[];

  /// Where the next flexible line may start (keeps spoken order).
  double _cursor = 0;

  List<VoiceCue> get cues => [..._cues]..sort((a, b) => a.at.compareTo(b.at));

  /// A fixed call at its time; clips the source lacks are dropped (a
  /// count without its number still ticks).
  void fix(VoiceCue c) {
    final clips = script._strip(c.clips);
    if (clips.isEmpty && !c.onBeat) return;
    final cue = VoiceCue(
      c.at,
      clips,
      c.priority,
      subtitle: c.subtitle,
      queueWithoutCutting: c.queueWithoutCutting,
      atWorkEnd: c.atWorkEnd,
      onBeat: c.onBeat,
      speechWindow: c.speechWindow,
      orderedOpening: c.orderedOpening,
      openingDigit: c.openingDigit,
    );
    _cues.add(cue);
    _taken.add((cue.at, cue.at + script.len(clips)));
  }

  void fixAll(Iterable<VoiceCue> cs) => cs.forEach(fix);

  bool _free(double a, double b, double before, double after) {
    for (final (s, e) in _taken) {
      if (a < e + before && b + after > s) return false;
    }
    return true;
  }

  /// Place the first alternative that exists whole and fits whole at or
  /// after [from], with [gap] of silence before it and [gapAfter] (default
  /// [gap]) before whatever follows; returns false when none fits.
  bool place(
    List<List<String>> alternatives,
    CuePriority priority, {
    double from = 0,
    double gap = lineGap,
    double? gapAfter,
    double? until,
    String? subtitle,
    bool onBeat = false,
  }) {
    final after = gapAfter ?? gap;
    final deadline = until == null ? limit : math.min(until, limit);
    for (final clips in alternatives) {
      if (!script.whole(clips)) continue;
      final l = script.len(clips);
      final earliest = from > _cursor ? from : _cursor;
      final starts = <double>[
        earliest,
        for (final (_, e) in _taken)
          if (e + gap > earliest) e + gap,
      ]..sort();
      for (final s in starts) {
        if (s + l > deadline) break;
        if (_free(s, s + l, gap, after)) {
          _cues.add(
            VoiceCue(
              s,
              clips,
              priority,
              subtitle: subtitle ?? script._subtitle(clips),
              onBeat: onBeat,
              speechWindow: onBeat ? deadline - s : null,
            ),
          );
          _taken.add((s, s + l));
          _cursor = s + l + lineGap;
          return true;
        }
      }
    }
    return false;
  }

  /// Try each option (lines said one after another); keep the first option
  /// whose lines all fit, otherwise change nothing.
  bool placeGroup(List<List<(List<String>, CuePriority)>> options) {
    for (final option in options) {
      final taken = [..._taken], cues = [..._cues], cursor = _cursor;
      if (option.every((line) => place([line.$1], line.$2))) return true;
      _taken
        ..clear()
        ..addAll(taken);
      _cues
        ..clear()
        ..addAll(cues);
      _cursor = cursor;
    }
    return false;
  }
}
