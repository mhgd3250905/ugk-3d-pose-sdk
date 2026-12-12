// Ported from SmartFit@e8981ee lib/domain/session.dart (SessionPhase,
// SessionBuilder, SessionEngine), itself after HipLab@99fcc83
// lib/hip/voice/session_engine.dart. Changes for ugk_trainer:
// * input is ugk_coach's TrainingPlan v1 plus one [Rhythm] per action;
// * a counted dose runs reps × cycle (with rep_hold's holdSeconds applied);
//   legacy callers can retain the older lead and duration;
// * self-paced work (decision A): the clock never ends it, [SessionEngine.
//   completeSet] does (完成本组);
// * the side-switch gap can be widened by the voice script (HipLab
//   switchMargin, see SessionScript.switchSecondsFor);
// * every phase visit is logged ([PhaseVisit]) for the SessionResult;
// * [SessionEngine.restartWith] swaps the phases from the current exercise
//   on (substitute after 不舒服).
// Pure Dart.
import 'package:ugk_coach/ugk_coach.dart';

import '../rhythm/rhythm.dart';

enum PhaseKind { prep, work, switchSide, rest, roundRest, done }

enum Side { right, left }

enum VoiceGuideSetExit { moreSets, moreSetsSameSide, sideDone, allDone }

/// Timing of the rep numbers for a counting dose.
enum RepCountTiming { beatStart, legacy }

class SessionPhase {
  const SessionPhase({
    required this.kind,
    required this.seconds,
    this.exerciseId,
    this.item,
    this.itemIndex = -1,
    this.blockIndex = -1,
    this.itemInBlock = -1,
    this.set = 0,
    this.sets = 0,
    this.round = 0,
    this.rounds = 0,
    this.side,
    this.blockName = '',
    this.reps,
    this.repSeconds,
    this.rhythm,
    this.selfPaced = false,
    this.holdSeconds,
    this.nextExerciseId,
    this.nextItem,
    this.doneExerciseId,
    this.segmentId,
    this.segment,
    this.voiceGuideSetExit,
    this.afterGuidedSet = false,
    this.repCountTiming = RepCountTiming.legacy,
    this.repCountOffset = 0,
    this.countedSetReps,
    this.endsCountedSet = true,
    this.precedesFinalCountedRep = false,
  });

  final PhaseKind kind;

  /// Fixed length. A self-paced work phase has no end of its own: this is
  /// only its estimate (reps × 3 s) for totals and the keep-alive cap.
  final double seconds;

  /// The exercise on screen: the one being done, or the upcoming one during
  /// prep / rest.
  final String? exerciseId;
  final PlanItem? item;

  /// Stable segment identity within [item]; null for legacy single-part items.
  final String? segmentId;
  final PlanSegment? segment;

  SessionPhase withSeconds(double value) => _copy(value);

  SessionPhase _copy(
    double value, {
    int? repOffset,
    int? setReps,
    bool? endOfCountedSet,
    bool? beforeFinalRep,
  }) => SessionPhase(
    kind: kind,
    seconds: value,
    exerciseId: exerciseId,
    item: item,
    itemIndex: itemIndex,
    blockIndex: blockIndex,
    itemInBlock: itemInBlock,
    set: set,
    sets: sets,
    round: round,
    rounds: rounds,
    side: side,
    blockName: blockName,
    reps: reps,
    repSeconds: repSeconds,
    rhythm: rhythm,
    selfPaced: selfPaced,
    holdSeconds: holdSeconds,
    nextExerciseId: nextExerciseId,
    nextItem: nextItem,
    doneExerciseId: doneExerciseId,
    segmentId: segmentId,
    segment: segment,
    voiceGuideSetExit: voiceGuideSetExit,
    afterGuidedSet: afterGuidedSet,
    repCountTiming: repCountTiming,
    repCountOffset: repOffset ?? repCountOffset,
    countedSetReps: setReps ?? countedSetReps,
    endsCountedSet: endOfCountedSet ?? endsCountedSet,
    precedesFinalCountedRep: beforeFinalRep ?? precedesFinalCountedRep,
  );

  /// Index of the exercise occurrence in play order (for progress / skip).
  final int itemIndex;

  /// Where [item] sits in the plan (for the result).
  final int blockIndex;
  final int itemInBlock;

  /// 1-based set number and total sets of this item (work / rest phases).
  final int set;
  final int sets;

  /// 1-based block round and total rounds (0 for a single round).
  final int round;
  final int rounds;
  final Side? side;
  final String blockName;

  /// Reps to count in a work phase (reps dose, or a counted rhythm).
  final int? reps;

  /// Seconds of one rep at the rhythm's pace (null for holds and
  /// self-paced sets).
  final double? repSeconds;

  /// The effective rhythm of the work (and side-switch) phase.
  final Rhythm? rhythm;
  final bool selfPaced;

  /// rep_hold: seconds held at the top of each rep.
  final int? holdSeconds;

  /// During rest: what comes next (null when the next set is the same item).
  final String? nextExerciseId;
  final PlanItem? nextItem;

  /// During the rest after an exercise: the one just finished (for "X，完成").
  final String? doneExerciseId;
  final VoiceGuideSetExit? voiceGuideSetExit;
  final bool afterGuidedSet;

  /// For work, the timing of its own reps. For prep/rest/switch, the timing
  /// of the upcoming work so its countdown can hand off on the beat.
  final RepCountTiming repCountTiming;

  /// Earlier repetitions in adjacent segments of this same set and side.
  final int repCountOffset;

  /// Display target across contiguous counted segments. [reps] remains the
  /// local dose used for this phase's clock and recorded repetitions.
  final int? countedSetReps;

  /// False if another counted segment continues this same set and side.
  final bool endsCountedSet;

  /// A following contiguous segment contains the set's final repetition.
  final bool precedesFinalCountedRep;

  bool get isWork => kind == PhaseKind.work;

  /// Counted on the clock (the ring shows the rep, not seconds).
  bool get countedOnClock => isWork && !selfPaced && reps != null;

  bool get startsRepsOnBeat =>
      countedOnClock && repCountTiming == RepCountTiming.beatStart;

  /// The shared beat duration for work that starts counting immediately.
  double get repBeatSeconds => seconds / reps!;

  /// The rep shown at [elapsed] seconds into a counted work phase.
  int? repAt(double elapsed) {
    final n = reps;
    final r = rhythm;
    if (!countedOnClock || n == null || r == null) return null;
    if (startsRepsOnBeat) {
      final k =
          ((elapsed + SessionEngine.phaseEndTolerance) / repBeatSeconds)
              .floor() +
          1;
      return repCountOffset + k.clamp(1, n);
    }
    if (r.derived) {
      final rep = repSeconds ?? 3;
      return ((elapsed / rep).floor() + 1).clamp(1, n);
    }
    final plan = r.repPlan(reps: n, hold: holdSeconds, seconds: seconds);
    if (plan.reps == 0) return 1;
    final k = ((elapsed - plan.lead) / plan.cycle).floor() + 1;
    return k.clamp(1, plan.reps);
  }

  @override
  String toString() =>
      '${kind.name}${selfPaced ? '(self)' : ''} $exerciseId s$set/$sets '
      'r$round/$rounds ${side?.name ?? ''} ${seconds.toStringAsFixed(1)}s';
}

/// One occurrence of an item in play order (block rounds repeat items).
class _Occurrence {
  _Occurrence(
    this.block,
    this.blockIndex,
    this.itemInBlock,
    this.item,
    this.round,
    this.rounds,
    this.sets,
  );
  final PlanBlock block;
  final int blockIndex;
  final int itemInBlock;
  final PlanItem item;
  final int round;
  final int rounds;
  final int sets;
}

/// Widens the side-switch gap for [item] switching to [side] (the voice
/// script makes room for its line before the 3-2-1).
typedef SwitchSeconds =
    double Function(PlanItem item, Rhythm rhythm, Side side);

/// Lengthens the prep phase before the first move [item] ([exerciseId]) so
/// its intro fits (the voice script measures its lines); [minimum] is
/// [SessionBuilder.prepSeconds], [planSeconds] the played plan length.
typedef PrepSeconds =
    double Function(
      PlanItem item,
      String exerciseId, {
      required double minimum,
      required double planSeconds,
    });

class SessionBuilder {
  SessionBuilder({
    this.rhythms = const {},
    this.known,
    this.prepSeconds = 10,
    this.switchSideSeconds = 5,
    this.transitionSeconds = 15,
    this.selfPacedRepEstimate = 3.0,
    this.switchSecondsFor,
    this.prepSecondsFor,
    this.rhythmDefaults = const RhythmDefaults(),
    this.sideSwitchMarginSeconds = 0,
    this.voiceGuideFor,
    this.guideSideSwitchSecondsFor,
    this.repCountTiming = RepCountTiming.beatStart,
  });

  /// A typical estimate allowance for repositioning between sides
  /// (getting up, turning round, re-gripping). Hosts opt in by passing it
  /// as [sideSwitchMarginSeconds].
  static const recommendedSideSwitchMarginSeconds = 3.0;

  /// Three countdown beats followed by room for the spoken start.
  static const minimumCountedLeadInSeconds = 4.0;

  /// Rhythm by exercise id; missing ids fall back to [Rhythm.forDose].
  final Map<String, Rhythm> rhythms;

  /// Exercises the app can play; others are left out. Null: all.
  final bool Function(String exerciseId)? known;
  final int prepSeconds;
  final int switchSideSeconds;

  /// Rest before a new exercise (and the floor of a round rest), as
  /// ugk_coach PlanDuration.
  final int transitionSeconds;
  final double selfPacedRepEstimate;
  final SwitchSeconds? switchSecondsFor;
  final PrepSeconds? prepSecondsFor;
  final RhythmDefaults rhythmDefaults;
  final PoseHubVoiceGuide? Function(String exerciseId)? voiceGuideFor;
  final int? Function(String exerciseId)? guideSideSwitchSecondsFor;

  /// Select [RepCountTiming.legacy] to keep the previous work and voice clock.
  final RepCountTiming repCountTiming;

  /// Extra seconds [planSeconds] adds for every side switch of a unilateral
  /// (perSide) action, on top of the played switch phase. Estimates only:
  /// the phases the player runs are unchanged. Default 0 keeps estimates
  /// equal to the played timeline (and to ugk_coach PlanDuration).
  final double sideSwitchMarginSeconds;

  Rhythm rhythmOf(PlanItem item) =>
      (rhythms[item.exerciseId] ??
              Rhythm.forDose(item.mode, defaults: rhythmDefaults))
          .effectiveFor(item, defaults: rhythmDefaults);

  Rhythm _segmentRhythm(PlanSegment segment, PlanItem dose) {
    var rhythm = segment.rhythm != null
        ? Rhythm.fromJson(segment.rhythm!)
        : rhythms[dose.exerciseId] ??
              Rhythm.forDose(
                dose.mode,
                defaults: rhythmDefaults,
                holdSeconds: segment.holdSeconds?.toDouble(),
              );
    final hold = segment.holdSeconds;
    if (hold != null) {
      // A derived go-only fallback has no hold phase for withHold to alter.
      // An explicit segment hold supplies rep duration until authored phases exist.
      rhythm = rhythm.derived && !rhythm.phases.any((p) => p.id == 'hold')
          ? Rhythm.forDose(
              dose.mode,
              defaults: rhythmDefaults,
              holdSeconds: hold.toDouble(),
            ).withHold(hold)
          : rhythm.withHold(hold);
    }
    return rhythm.effectiveFor(dose, defaults: rhythmDefaults);
  }

  int _countTarget(PlanItem item, Rhythm rhythm) =>
      item.reps ?? rhythm.defaultReps ?? (rhythm.derived ? 10 : 1);

  RepCountTiming _timingFor(PlanItem item, Rhythm rhythm) =>
      item.mode == DoseMode.reps &&
          rhythm.counted &&
          !rhythm.selfPaced &&
          _countTarget(item, rhythm) > 0
      ? repCountTiming
      : RepCountTiming.legacy;

  RepCountTiming _firstTiming(PlanItem item) {
    final segment = item.segments.firstOrNull;
    if (segment == null) return _timingFor(item, rhythmOf(item));
    final dose = segment.toPlanItem(item);
    return _timingFor(dose, _segmentRhythm(segment, dose));
  }

  double _countInGap(double seconds, RepCountTiming timing) =>
      timing == RepCountTiming.beatStart &&
          seconds < minimumCountedLeadInSeconds
      ? minimumCountedLeadInSeconds
      : seconds;

  double _betweenSets(
    int seconds,
    RepCountTiming timing, {
    required bool intoLastSet,
    required List<String>? guideExit,
  }) {
    // A guide can ask for a spoken last-set call. Leave it a slot before
    // the countdown even when the authored rest is zero or very short.
    const lastSetLeadIn = minimumCountedLeadInSeconds + 3;
    if (timing == RepCountTiming.beatStart &&
        intoLastSet &&
        seconds < lastSetLeadIn &&
        guideExit?.contains('p.last_set') == true) {
      return lastSetLeadIn;
    }
    return _countInGap(seconds.toDouble(), timing);
  }

  /// Seconds of one side of one set of [item] (both sides of an
  /// alternating pair).
  double workSeconds(PlanItem item, [Rhythm? rhythm]) {
    final r = rhythm ?? rhythmOf(item);
    if (r.selfPaced) return (item.reps ?? 10) * selfPacedRepEstimate;
    if (!r.counted) return (item.workSeconds ?? 30).toDouble();
    if (_timingFor(item, r) == RepCountTiming.beatStart) {
      return _countTarget(item, r) * r.cycleFor();
    }
    if (r.derived) return (item.reps ?? 10) * r.cycleFor();
    if (item.mode == DoseMode.reps) {
      return r.sideSeconds(reps: item.reps, budget: 0).toDouble();
    }
    return r.sideSeconds(budget: item.workSeconds ?? 30).toDouble();
  }

  List<_Occurrence> _occurrences(TrainingPlan plan) {
    final out = <_Occurrence>[];
    for (final (bi, b) in plan.blocks.indexed) {
      final circuit = b.type == BlockType.circuit && b.rounds > 1;
      final repeated = b.rounds > 1;
      final rounds = repeated ? b.rounds : 1;
      for (var r = 1; r <= rounds; r++) {
        for (final (ii, item) in b.items.indexed) {
          final segmentIds = <String>{};
          for (final segment in item.segments) {
            if (segment.id.trim().isEmpty || !segmentIds.add(segment.id)) {
              throw ArgumentError(
                'Segment ids must be nonempty and unique within an item',
              );
            }
            if (segment.rhythm?['kind'] == 'self_paced') {
              throw ArgumentError(
                'self_paced must be supplied by the exercise catalog, not a plan segment',
              );
            }
          }
          if (known != null &&
              (item.segments.isEmpty
                  ? !known!(item.exerciseId)
                  : item.segments.any((s) => !known!(s.exerciseId)))) {
            continue;
          }
          out.add(
            _Occurrence(
              b,
              bi,
              ii,
              item,
              repeated ? r : 0,
              repeated ? rounds : 0,
              circuit ? 1 : item.sets,
            ),
          );
        }
      }
    }
    return out;
  }

  /// Recompute rep positions after an app changes the generated phases,
  /// especially when it inserts a side switch between counted segments.
  static List<SessionPhase> reconcileCountedSets(Iterable<SessionPhase> input) {
    final phases = input.toList();
    bool sameCountedSet(SessionPhase a, SessionPhase b) =>
        a.startsRepsOnBeat &&
        b.startsRepsOnBeat &&
        a.segmentId != null &&
        b.segmentId != null &&
        a.itemIndex == b.itemIndex &&
        a.set == b.set &&
        a.side == b.side;

    for (var start = 0; start < phases.length;) {
      final first = phases[start];
      if (!first.startsRepsOnBeat || first.segmentId == null) {
        start++;
        continue;
      }
      var end = start + 1;
      var total = first.reps!;
      while (end < phases.length && sameCountedSet(first, phases[end])) {
        total += phases[end].reps!;
        end++;
      }
      var offset = 0;
      for (var i = start; i < end; i++) {
        final phase = phases[i];
        phases[i] = phase._copy(
          phase.seconds,
          repOffset: offset,
          setReps: total,
          endOfCountedSet: i == end - 1,
          beforeFinalRep: i == end - 2 && phases[end - 1].reps == 1,
        );
        offset += phase.reps!;
      }
      start = end;
    }
    return phases;
  }

  List<SessionPhase> phases(TrainingPlan plan) => _phases(plan, sizePrep: true);

  List<SessionPhase> _phases(TrainingPlan plan, {required bool sizePrep}) {
    final occ = _occurrences(plan);
    final out = <SessionPhase>[];
    if (occ.isEmpty) {
      return [const SessionPhase(kind: PhaseKind.done, seconds: 0)];
    }
    final f = occ.first;
    final firstId =
        f.item.segments.firstOrNull?.exerciseId ?? f.item.exerciseId;
    final firstDose = f.item.segments.firstOrNull?.toPlanItem(f.item) ?? f.item;
    final prep = !sizePrep || prepSeconds <= 0 || prepSecondsFor == null
        ? prepSeconds.toDouble()
        : prepSecondsFor!(
            firstDose,
            firstId,
            minimum: prepSeconds.toDouble(),
            planSeconds: _planSeconds(plan, forPrep: true),
          );
    out.add(
      SessionPhase(
        kind: PhaseKind.prep,
        seconds: prep == 0 ? prep : _countInGap(prep, _firstTiming(f.item)),
        exerciseId:
            f.item.segments.firstOrNull?.exerciseId ?? f.item.exerciseId,
        segment: f.item.segments.firstOrNull,
        segmentId: f.item.segments.firstOrNull?.id,
        item: f.item,
        itemIndex: 0,
        blockIndex: f.blockIndex,
        itemInBlock: f.itemInBlock,
        sets: f.sets,
        set: 1,
        round: f.round,
        rounds: f.rounds,
        blockName: f.block.name,
        repCountTiming: _firstTiming(f.item),
      ),
    );
    for (var i = 0; i < occ.length; i++) {
      final o = occ[i];
      final item = o.item;
      final wholeRhythm = rhythmOf(item);
      final authoredGuide = item.segments.isEmpty
          ? voiceGuideFor?.call(item.exerciseId)
          : null;
      final guide =
          wholeRhythm.selfPaced ||
              (authoredGuide?.mode == PoseHubVoiceGuideMode.reps) !=
                  wholeRhythm.counted
          ? null
          : authoredGuide;
      final order = guide?.sides;
      if (order?.eachSideSeparately == true &&
          order!.order.length == 2 &&
          order.order.toSet().containsAll(['right', 'left']) &&
          !wholeRhythm.alternatePair) {
        out.addAll(
          _guidedSidePhases(
            o,
            i,
            order.order.map(Side.values.byName).toList(),
            guide!,
          ),
        );
      } else {
        for (var s = 1; s <= o.sets; s++) {
          final segments = item.segments.isEmpty
              ? <PlanSegment?>[null]
              : item.segments;
          for (final segment in segments) {
            final dose = segment?.toPlanItem(item) ?? item;
            final rhythm = segment == null
                ? wholeRhythm
                : _segmentRhythm(segment, dose);
            final work = workSeconds(dose, rhythm);
            final counted = rhythm.counted;
            final timing = _timingFor(dose, rhythm);
            final reps = rhythm.selfPaced
                ? dose.reps
                : timing == RepCountTiming.beatStart
                ? _countTarget(dose, rhythm)
                : counted
                ? (dose.mode == DoseMode.reps
                      ? dose.reps
                      : (rhythm.defaultReps ?? 1))
                : null;
            SessionPhase at(
              PhaseKind kind,
              double seconds,
              Side? side, {
              VoiceGuideSetExit? guidance,
              bool afterSet = false,
            }) => SessionPhase(
              kind: kind,
              seconds: seconds,
              exerciseId: dose.exerciseId,
              item: item,
              segmentId: segment?.id,
              segment: segment,
              itemIndex: i,
              blockIndex: o.blockIndex,
              itemInBlock: o.itemInBlock,
              set: s,
              sets: o.sets,
              round: o.round,
              rounds: o.rounds,
              side: side,
              blockName: o.block.name,
              reps: kind == PhaseKind.work ? reps : null,
              repSeconds: kind == PhaseKind.work && counted
                  ? rhythm.cycleFor()
                  : null,
              rhythm: rhythm,
              selfPaced: kind == PhaseKind.work && rhythm.selfPaced,
              holdSeconds: kind == PhaseKind.work ? rhythm.holdSeconds : null,
              afterGuidedSet: afterSet,
              voiceGuideSetExit: guidance,
              repCountTiming: timing,
            );
            // An alternating pair (one count = one left + one right) moves
            // both sides inside every count: one work phase, no side switch.
            final sides = item.perSide && !rhythm.alternatePair
                ? [Side.right, Side.left]
                : [null];
            for (var k = 0; k < sides.length; k++) {
              if (k > 0) {
                final side = sides[k]!;
                final base = switchSideSeconds.toDouble();
                final widened =
                    switchSecondsFor?.call(dose, rhythm, side) ?? base;
                out.add(
                  at(
                    PhaseKind.switchSide,
                    _countInGap(widened > base ? widened : base, timing),
                    side,
                    afterSet: out.last.voiceGuideSetExit != null,
                  ),
                );
              }
              out.add(
                at(
                  PhaseKind.work,
                  work,
                  sides[k],
                  guidance: guide == null || rhythm.selfPaced
                      ? null
                      : k < sides.length - 1
                      ? VoiceGuideSetExit.sideDone
                      : s < o.sets
                      ? VoiceGuideSetExit.moreSets
                      : VoiceGuideSetExit.allDone,
                ),
              );
            }
          }
          if (s < o.sets) {
            out.add(
              SessionPhase(
                kind: PhaseKind.rest,
                seconds: _betweenSets(
                  item.restSeconds,
                  _firstTiming(item),
                  intoLastSet: s + 1 == o.sets,
                  guideExit: guide?.afterSet.moreSets,
                ),
                exerciseId:
                    item.segments.firstOrNull?.exerciseId ?? item.exerciseId,
                segment: item.segments.firstOrNull,
                segmentId: item.segments.firstOrNull?.id,
                item: item,
                itemIndex: i,
                blockIndex: o.blockIndex,
                itemInBlock: o.itemInBlock,
                set: s + 1,
                sets: o.sets,
                round: o.round,
                rounds: o.rounds,
                blockName: o.block.name,
                afterGuidedSet: out.last.voiceGuideSetExit != null,
                repCountTiming: _firstTiming(item),
              ),
            );
          }
        }
      }
      if (i < occ.length - 1) {
        final n = occ[i + 1];
        final roundBoundary =
            n.block == o.block && n.round != o.round && o.rounds > 0;
        final restLen = roundBoundary
            ? (o.block.restBetweenRoundsSeconds > transitionSeconds
                  ? o.block.restBetweenRoundsSeconds
                  : transitionSeconds)
            : transitionSeconds;
        out.add(
          SessionPhase(
            kind: roundBoundary ? PhaseKind.roundRest : PhaseKind.rest,
            seconds: _countInGap(restLen.toDouble(), _firstTiming(n.item)),
            exerciseId:
                n.item.segments.firstOrNull?.exerciseId ?? n.item.exerciseId,
            segment: n.item.segments.firstOrNull,
            segmentId: n.item.segments.firstOrNull?.id,
            item: n.item,
            itemIndex: i + 1,
            blockIndex: n.blockIndex,
            itemInBlock: n.itemInBlock,
            set: 1,
            sets: n.sets,
            round: n.round,
            rounds: n.rounds,
            blockName: n.block.name,
            nextExerciseId: n.item.exerciseId,
            nextItem: n.item,
            doneExerciseId: o.item.exerciseId,
            afterGuidedSet: out.last.voiceGuideSetExit != null,
            repCountTiming: _firstTiming(n.item),
          ),
        );
      }
    }
    out.add(
      SessionPhase(
        kind: PhaseKind.done,
        seconds: 0,
        itemIndex: occ.length,
        afterGuidedSet: out.last.voiceGuideSetExit != null,
      ),
    );
    return reconcileCountedSets(out);
  }

  Iterable<SessionPhase> _guidedSidePhases(
    _Occurrence occurrence,
    int itemIndex,
    List<Side> sides,
    PoseHubVoiceGuide guide,
  ) sync* {
    final item = occurrence.item;
    final rhythm = rhythmOf(item);
    final work = workSeconds(item, rhythm);
    final timing = _timingFor(item, rhythm);
    for (final (sideIndex, side) in sides.indexed) {
      SessionPhase phase(
        PhaseKind kind,
        double seconds,
        int set, {
        VoiceGuideSetExit? exit,
        bool afterSet = false,
      }) => SessionPhase(
        kind: kind,
        seconds: seconds,
        exerciseId: item.exerciseId,
        item: item,
        itemIndex: itemIndex,
        blockIndex: occurrence.blockIndex,
        itemInBlock: occurrence.itemInBlock,
        round: occurrence.round,
        rounds: occurrence.rounds,
        blockName: occurrence.block.name,
        set: set,
        sets: occurrence.sets,
        side: side,
        rhythm: kind == PhaseKind.rest ? null : rhythm,
        reps: kind == PhaseKind.work && rhythm.counted
            ? timing == RepCountTiming.beatStart
                  ? _countTarget(item, rhythm)
                  : item.reps ?? rhythm.defaultReps ?? 1
            : null,
        repSeconds: kind == PhaseKind.work && rhythm.counted
            ? rhythm.cycleFor()
            : null,
        holdSeconds: kind == PhaseKind.work ? rhythm.holdSeconds : null,
        voiceGuideSetExit: exit,
        afterGuidedSet: afterSet,
        repCountTiming: timing,
      );
      if (sideIndex > 0) {
        final authored = guideSideSwitchSecondsFor?.call(item.exerciseId);
        final base = switchSideSeconds.toDouble();
        final widened = switchSecondsFor?.call(item, rhythm, side) ?? base;
        yield phase(
          PhaseKind.switchSide,
          _countInGap(
            authored?.toDouble() ?? (widened > base ? widened : base),
            timing,
          ),
          1,
          afterSet: true,
        );
      }
      for (var set = 1; set <= occurrence.sets; set++) {
        final more = set < occurrence.sets;
        yield phase(
          PhaseKind.work,
          work,
          set,
          exit: more
              ? VoiceGuideSetExit.moreSetsSameSide
              : sideIndex < sides.length - 1
              ? VoiceGuideSetExit.sideDone
              : VoiceGuideSetExit.allDone,
        );
        if (more) {
          yield phase(
            PhaseKind.rest,
            _betweenSets(
              item.restSeconds,
              timing,
              intoLastSet: set + 1 == occurrence.sets,
              guideExit: guide.afterSet.moreSetsSameSide.isEmpty
                  ? guide.afterSet.moreSets
                  : guide.afterSet.moreSetsSameSide,
            ),
            set + 1,
            afterSet: true,
          );
        }
      }
    }
  }

  /// Total seconds of the plan excluding the lead-in (self-paced sets at
  /// their estimate).
  /// Each side switch also adds [sideSwitchMarginSeconds] (or
  /// [sideSwitchMargin] when given for this call).
  double planSeconds(TrainingPlan plan, {double? sideSwitchMargin}) =>
      _planSeconds(plan, sideSwitchMargin: sideSwitchMargin);

  double _planSeconds(
    TrainingPlan plan, {
    double? sideSwitchMargin,
    bool forPrep = false,
  }) {
    var total = 0.0, switches = 0;
    for (final p in _phases(plan, sizePrep: false)) {
      if (p.kind == PhaseKind.prep) continue;
      // Preserve the prep sizing input even when work loses
      // its lead-in. The added count-in silence comes from the same prep.
      final rhythm = p.rhythm;
      total +=
          forPrep && p.startsRepsOnBeat && rhythm != null && !rhythm.derived
          ? rhythm.sideSeconds(reps: p.reps, hold: p.holdSeconds, budget: 0)
          : p.seconds;
      if (p.kind == PhaseKind.switchSide) switches++;
    }
    final margin = sideSwitchMargin ?? sideSwitchMarginSeconds;
    return margin > 0 ? total + switches * margin : total;
  }

  /// Side switches the plan plays (one per set of each perSide item).
  int sideSwitchCount(TrainingPlan plan) =>
      phases(plan).where((p) => p.kind == PhaseKind.switchSide).length;

  int occurrenceCount(TrainingPlan plan) => _occurrences(plan).length;
}

/// How a phase was left.
enum PhaseExit {
  /// Its time ran out.
  natural,

  /// User completion of a self-paced set or a timed work phase.
  completed,

  /// 跳过.
  skipped,

  /// 上一个.
  back,

  /// Ended early (结束 / 不适 → end / closing the player).
  ended,

  /// Replaced (substitute).
  replaced,
}

/// One stretch of active time spent in one phase.
class PhaseVisit {
  const PhaseVisit(this.phase, this.start, this.end, this.exit);
  final SessionPhase phase;
  final double start;
  final double end;
  final PhaseExit exit;
  double get seconds => end - start;
}

/// The training clock: absolute active time (pauses excluded) decides the
/// phase, so dropped frames, a throttled timer or a stretch in the
/// background never drift the count.
class SessionEngine {
  /// Only absorbs floating-point arithmetic error, never a visible timer tick.
  static const phaseEndTolerance = 1e-9;
  SessionEngine(List<SessionPhase> phases)
    : _phases = List.unmodifiable(phases),
      initialWorkPhases = List.unmodifiable(phases.where((p) => p.isWork)) {
    for (final phase in phases.where((p) => p.isWork)) {
      _requiredWork.putIfAbsent(phase.itemIndex, () => {}).add((
        phase.set,
        phase.side,
        phase.segmentId,
      ));
    }
  }

  List<SessionPhase> _phases;

  /// Original work arrangement, before substitutions/direction filtering.
  final List<SessionPhase> initialWorkPhases;
  int _index = 0;
  double _phaseStart = 0;
  bool _enteredBySkip = false;
  (SessionPhase, int)? _skippedCountIn;
  int? _completedOnEarlyEnd;
  final List<PhaseVisit> _visits = [];
  final Map<int, Set<(int, Side?, String?)>> _requiredWork = {};

  /// Bumped every time the phase changes (for listeners).
  int generation = 0;

  List<SessionPhase> get phases => _phases;
  SessionPhase get phase => _skippedCountIn?.$1 ?? _phases[_index];
  bool get inSkippedCountIn => _skippedCountIn != null;
  int get index => _index;
  bool get done => phase.kind == PhaseKind.done;
  bool get endedEarly => _completedOnEarlyEnd != null;
  double get phaseStart => _phaseStart;
  bool get enteredBySkip => _enteredBySkip;

  /// Waiting for 完成本组.
  bool get awaitingCompletion => !done && phase.selfPaced;

  /// Every phase left so far, in order.
  List<PhaseVisit> get visits => List.unmodifiable(_visits);

  double elapsedIn(double t) {
    final e = t - _phaseStart;
    if (e < 0) return 0;
    if (phase.selfPaced) return e;
    return e > phase.seconds ? phase.seconds : e;
  }

  double remainingIn(double t) =>
      phase.selfPaced ? 0 : phase.seconds - elapsedIn(t);
  int secondsLeft(double t) => remainingIn(t).ceil();

  /// Exercise occurrences fully passed (prep 0; a transition rest already
  /// points at the next one, so its index equals the count done).
  int get completedExercises =>
      _completedOnEarlyEnd ?? phase.itemIndex.clamp(0, 1 << 30);

  /// Exercises whose originally required sets/sides/segments actually finished.
  /// [completedExercises] is a navigation position and includes skipped items.
  int get fullyCompletedExercises {
    final finished = <int, Set<(int, Side?, String?)>>{};
    for (final v in _visits) {
      if (v.phase.isWork &&
          (v.exit == PhaseExit.natural || v.exit == PhaseExit.completed)) {
        finished.putIfAbsent(v.phase.itemIndex, () => {}).add((
          v.phase.set,
          v.phase.side,
          v.phase.segmentId,
        ));
      }
    }
    return _requiredWork.entries
        .where(
          (entry) => finished[entry.key]?.containsAll(entry.value) ?? false,
        )
        .length;
  }

  void _leave(double at, PhaseExit exit) {
    if (done) return;
    _visits.add(PhaseVisit(phase, _phaseStart, at, exit));
    _skippedCountIn = null;
  }

  /// Advance to active time [t]; returns true when the phase changed. A
  /// self-paced set holds the clock until [completeSet].
  bool update(double t, {bool waitForGuideSpeech = false}) {
    var changed = false;
    while (!done &&
        !phase.selfPaced &&
        t + phaseEndTolerance >= _phaseStart + phase.seconds) {
      final waiting =
          phase.kind == PhaseKind.switchSide &&
          phase.afterGuidedSet &&
          phase.repCountTiming == RepCountTiming.legacy;
      if (waiting && waitForGuideSpeech) {
        _guideDelayedSwitch = phase;
        break;
      }
      final end = identical(_guideDelayedSwitch, phase)
          ? t
          : _phaseStart + phase.seconds;
      _guideDelayedSwitch = null;
      final next = _skippedCountIn?.$2 ?? _index + 1;
      _leave(end, PhaseExit.natural);
      _phaseStart = end;
      _index = next;
      _enteredBySkip = false;
      changed = true;
    }
    if (changed) generation++;
    return changed;
  }

  SessionPhase? _guideDelayedSwitch;

  /// 完成本组: ends a self-paced set at [t]; false when not in one.
  bool completeSet(double t) {
    update(t);
    if (!awaitingCompletion) return false;
    _leave(t, PhaseExit.completed);
    _index++;
    _phaseStart = t;
    _enteredBySkip = false;
    generation++;
    return true;
  }

  /// Finish the current timed work phase early. Counted reps and explicit
  /// self-paced work keep their own completion rules.
  bool completeTimedPhase(double t) {
    // A click arriving at the boundary belongs to the phase just shown;
    // never complete the newly entered work phase as well.
    if (update(t)) return false;
    if (!phase.isWork || phase.selfPaced || phase.countedOnClock) return false;
    _leave(t, PhaseExit.completed);
    _index++;
    _phaseStart = t;
    _enteredBySkip = false;
    generation++;
    return true;
  }

  /// Add active seconds to the current rest without restarting its clock.
  bool extendRest(double t, {double seconds = 15}) {
    if (!seconds.isFinite || seconds <= 0) {
      throw ArgumentError.value(
        seconds,
        'seconds',
        'must be finite and positive',
      );
    }
    if (update(t)) return false;
    if (phase.kind != PhaseKind.rest && phase.kind != PhaseKind.roundRest) {
      return false;
    }
    final updated = _phases.toList();
    updated[_index] = phase.withSeconds(phase.seconds + seconds);
    _phases = List.unmodifiable(updated);
    generation++;
    return true;
  }

  /// Skip the remaining sides of this segment, retaining the other segments
  /// and sets. A legacy item without segments is unaffected.
  bool skipSegment(double t) {
    if (update(t)) return false;
    if (done ||
        phase.segmentId == null ||
        (!phase.isWork && phase.kind != PhaseKind.switchSide)) {
      return false;
    }
    final current = phase;
    var target = _index + 1;
    while (target < _phases.length - 1 &&
        _phases[target].itemIndex == current.itemIndex &&
        _phases[target].set == current.set &&
        _phases[target].segmentId == current.segmentId) {
      target++;
    }
    _jump(target, t, PhaseExit.skipped);
    return true;
  }

  void _jump(int index, double t, PhaseExit exit) {
    _leave(t, exit);
    _completedOnEarlyEnd = null;
    _index = index.clamp(0, _phases.length - 1);
    _phaseStart = t;
    _enteredBySkip = true;
    generation++;
  }

  /// 跳过: from prep / rest straight into the next work; from work (any
  /// set or side) to the rest before the next exercise.
  void skip(double t, {double countedGoSeconds = 0}) {
    if (inSkippedCountIn) return;
    // The tap applies to the phase on screen. If the clock already left it,
    // do not skip a second phase (or an entire exercise) on the same tap.
    if (update(t) || done) return;
    final countedPrep =
        phase.kind == PhaseKind.prep &&
        phase.repCountTiming == RepCountTiming.beatStart;
    var target = _index + 1;
    if (phase.kind == PhaseKind.work || phase.kind == PhaseKind.switchSide) {
      final cur = phase.itemIndex;
      while (target < _phases.length - 1 && _phases[target].itemIndex <= cur) {
        target++;
      }
    } else {
      while (target < _phases.length - 1 && !_phases[target].isWork) {
        target++;
      }
    }
    if (countedPrep &&
        countedGoSeconds > 0 &&
        _phases[target].startsRepsOnBeat) {
      final prep = phase.withSeconds(countedGoSeconds);
      _jump(_index, t, PhaseExit.skipped);
      _skippedCountIn = (prep, target);
    } else {
      _jump(target, t, PhaseExit.skipped);
    }
  }

  /// 上一个: back to the start of the previous exercise occurrence.
  /// When [restartFirstSegment] is set, the first exercise rewinds its
  /// current segment, including the current set or side.
  void previous(double t, {bool restartFirstSegment = false}) {
    update(t);
    if (done && restartFirstSegment) return;
    final cur = phase.itemIndex;
    if (cur == 0 && restartFirstSegment) {
      _jump(_index, t, PhaseExit.back);
      return;
    }
    var target = _phases.indexWhere(
      (p) => p.itemIndex == (cur - 1).clamp(0, 1 << 30) && p.isWork,
    );
    if (target < 0) target = 0;
    _jump(target, t, PhaseExit.back);
  }

  /// End now, preserving progress instead of counting unvisited exercises.
  void finish(double t) {
    update(t);
    if (done) return;
    final completed = completedExercises;
    _jump(_phases.length - 1, t, PhaseExit.ended);
    _completedOnEarlyEnd = completed;
  }

  /// Replace the phases from the current exercise occurrence on with
  /// [phases] (a rebuilt plan with the same occurrences, e.g. a substitute)
  /// and restart at its first work phase.
  void restartWith(
    List<SessionPhase> phases,
    double t, {
    int? fromItemIndex,
    bool withRest = false,
  }) {
    update(t);
    if (done) return;
    final cur = fromItemIndex ?? phase.itemIndex;
    final head = _phases.sublist(0, _index);
    var tailStart = phases.indexWhere(
      (p) =>
          p.itemIndex >= cur &&
          (p.isWork ||
              (withRest &&
                  (p.kind == PhaseKind.rest || p.kind == PhaseKind.roundRest))),
    );
    // Direction filters may remove the current item and every later item.
    // Still enter done so saving and keep-alive release follow the usual path.
    if (tailStart < 0) {
      tailStart = phases.indexWhere((p) => p.kind == PhaseKind.done);
    }
    if (tailStart < 0) {
      throw ArgumentError('Replacement phases need a done phase');
    }
    _leave(t, PhaseExit.replaced);
    _phases = List.unmodifiable([...head, ...phases.sublist(tailStart)]);
    _index = head.length;
    _phaseStart = t;
    _enteredBySkip = true;
    generation++;
  }
}
