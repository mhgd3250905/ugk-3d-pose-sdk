part of 'session_script.dart';

extension _VoiceGuideScript on SessionScript {
  List<VoiceCue> _queuedGuideCues(List<VoiceCue> cues) => [
    for (final cue in cues)
      VoiceCue(
        cue.at,
        cue.clips,
        cue.priority,
        subtitle: cue.subtitle,
        queueWithoutCutting: !cue.onBeat,
        atWorkEnd: cue.atWorkEnd,
        onBeat: cue.onBeat,
        speechWindow: cue.speechWindow,
        orderedOpening: cue.orderedOpening,
        openingDigit: cue.openingDigit,
      ),
  ];

  void _placeGuideBefore(
    _Timeline timeline,
    String exerciseId, {
    bool counted = false,
  }) {
    final before = source.voiceGuide(exerciseId)?.before;
    if (before == null || before.isEmpty) return;
    final clips = [
      for (final key in before)
        if (key != 'p.last_rep' && (!counted || key != 'p.go'))
          ..._guideCommon(key),
    ];
    if (clips.isNotEmpty) timeline.place([clips], CuePriority.call);
  }

  List<String> _guideCommon(String key) =>
      source.voiceGuideCommonKeys(key, lang: lang);

  List<VoiceCue> _guideCountdown(double end) => [
    for (var k = 3; k >= 1; k--)
      if (end > k)
        VoiceCue(end - k, [
          'chime.tick',
          ..._guideCommon('n.$k'),
        ], CuePriority.count),
  ];

  List<String> _guideLine(String exerciseId, PoseHubVoiceGuideCue cue) {
    if (cue.key case final key?) return _guideCommon(key);
    final clipId = cue.clipId;
    return [
      if (clipId != null)
        ?source.voiceGuideClipKey(exerciseId, clipId, lang: lang),
    ];
  }

  void _placeGuidedBeatCoaching(
    _Timeline timeline,
    SessionPhase phase,
    String id,
    PoseHubVoiceGuide guide,
  ) {
    final beat = phase.repBeatSeconds;
    final count = phase.reps!;
    void line(PoseHubVoiceGuideCue cue, double at, double end) {
      if (cue.key == 'p.go' ||
          cue.key == 'p.last_rep' ||
          cue.key == 'p.last_set' ||
          cue.clipId == 'p.last_rep' ||
          cue.clipId == 'p.last_set') {
        return;
      }
      final clips = _guideLine(id, cue);
      if (clips.isEmpty) return;
      timeline.place(
        [clips],
        CuePriority.coach,
        from: at,
        until: end,
        gapAfter: repGapAfter,
        subtitle: cue.key == null
            ? source.line(clips.first, lang: lang) ??
                  (lang == 'zh' ? cue.zh : cue.en)
            : null,
      );
    }

    for (var rep = 1; rep <= count; rep++) {
      final start = (rep - 1) * beat;
      final end = rep * beat;
      if (rep > 1) {
        // The main beat now owns the final-repetition announcement.
        for (final cue in guide.reminders) {
          if (cue.afterRep == rep - 1 && cue.key != 'p.last_rep') {
            line(cue, start, end);
          }
        }
      }
      if (guide.phaseCues == PoseHubVoiceGuidePhaseCues.steps) {
        for (final cue in guide.steps) {
          line(cue, start + cue.at!, end);
        }
      } else if (rep <= 2) {
        var at = start;
        for (final part in phase.rhythm!.phasesFor(hold: phase.holdSeconds)) {
          final clipId = part.guideCue ?? part.cueFor(rep);
          if (clipId != null && clipId.startsWith('phase.')) {
            final clip = source.voiceGuideClipKey(id, clipId, lang: lang);
            if (clip != null) {
              timeline.place(
                [
                  [clip],
                ],
                CuePriority.coach,
                from: at + part.cueAt,
                until: end,
                gapAfter: repGapAfter,
              );
            }
          }
          at += part.seconds;
        }
      }
    }
  }

  List<VoiceCue>? _guidedWork(SessionPhase phase) {
    final id = phase.exerciseId;
    if (id == null || phase.selfPaced) return null;
    final guide = source.voiceGuide(id);
    if (guide == null) return null;
    final counting = guide.mode == PoseHubVoiceGuideMode.reps;
    if (counting != phase.countedOnClock) return null;
    final cues = <VoiceCue>[];
    void add(
      double at,
      List<String> clips,
      CuePriority priority, {
      bool boundary = false,
      String? subtitle,
      bool onBeat = false,
      double? speechWindow,
    }) {
      if (clips.isEmpty) return;
      cues.add(
        VoiceCue(
          at,
          clips,
          priority,
          subtitle: subtitle,
          queueWithoutCutting: !onBeat,
          atWorkEnd: boundary,
          onBeat: onBeat,
          speechWindow: speechWindow,
        ),
      );
    }

    void line(double at, PoseHubVoiceGuideCue cue, double deadline) {
      final clips = _guideLine(id, cue);
      if (clips.isEmpty || at + len(clips) > deadline + 1e-9) return;
      add(
        at,
        clips,
        CuePriority.coach,
        subtitle: cue.key == null
            ? source.line(clips.first, lang: lang) ??
                  (lang == 'zh' ? cue.zh : cue.en)
            : null,
      );
    }

    if (!counting) {
      for (final cue in guide.set) {
        final at = cue.at!;
        final key = cue.key;
        if (key == 'n.3' || key == 'n.2' || key == 'n.1') continue;
        if (at == 0 && key == 'p.go') {
          add(0, ['chime.start', ..._guideCommon('p.go')], CuePriority.call);
        } else {
          line(at, cue, phase.seconds - 4);
        }
      }
      for (var k = 3; k >= 1; k--) {
        final at = phase.seconds - k;
        if (at > 0) {
          add(at, ['chime.tick', ..._guideCommon('n.$k')], CuePriority.count);
        }
      }
    } else if (phase.startsRepsOnBeat) {
      cues.addAll(_beatStartWork(phase, guide: guide));
    } else {
      final rhythm = phase.rhythm!;
      final plan = rhythm.repPlan(
        reps: phase.reps,
        hold: phase.holdSeconds,
        seconds: phase.seconds,
      );
      final steps = guide.phaseCues == PoseHubVoiceGuidePhaseCues.steps;
      add(0, ['chime.start', ..._guideCommon('p.go')], CuePriority.call);
      for (var rep = 1; rep <= plan.reps; rep++) {
        final start = plan.repStart(0, rep);
        final finalRep = rep == plan.reps;
        final end = finalRep ? phase.seconds : start + plan.cycle;
        if (steps) {
          for (final step in guide.steps) {
            line(start + step.at!, step, end - .8);
          }
        } else if (rep <= 2) {
          var at = start;
          for (final part in plan.phases) {
            final clipId = part.guideCue ?? part.cueFor(rep);
            if (clipId != null && clipId.startsWith('phase.')) {
              final key = source.voiceGuideClipKey(id, clipId, lang: lang);
              add(at + part.cueAt, [?key], CuePriority.call);
            }
            at += part.seconds;
          }
        }
        final count = _guideCommon(guide.countKey!.replaceAll('{rep}', '$rep'));
        add(
          end,
          count.isEmpty ? ['chime.tick'] : count,
          CuePriority.count,
          boundary: finalRep,
        );
        if (finalRep) continue;
        final remindersAt = end + len(count) + (count.isEmpty ? 0 : .06);
        for (final reminder in guide.reminders) {
          final last = reminder.key == 'p.last_rep';
          if (last ? rep == plan.reps - 1 : rep == reminder.afterRep) {
            // If a shorter dose moves the final reminder onto an existing
            // coaching reminder, keep the final-rep announcement first.
            if (!last &&
                rep == plan.reps - 1 &&
                guide.reminders.any((cue) => cue.key == 'p.last_rep')) {
              continue;
            }
            line(remindersAt, reminder, end + plan.cycle);
          }
        }
      }
    }

    final afterClips = _guidedAfterSetClips(
      phase,
      guide,
      phase.voiceGuideSetExit,
      beatStart: phase.startsRepsOnBeat,
      completedSet: phase.set,
    );
    add(
      phase.seconds,
      afterClips,
      CuePriority.call,
      boundary: true,
      onBeat: phase.startsRepsOnBeat,
      speechWindow: phase.startsRepsOnBeat
          ? len(afterClips) + VoiceCue.onBeatStartTolerance
          : null,
    );
    // Preserve insertion order for coincident events. The queue can put a
    // count first without cutting the line already on the audio channel.
    return [
      for (final entry
          in (cues.indexed.toList()..sort((a, b) {
            final at = a.$2.at.compareTo(b.$2.at);
            return at == 0 ? a.$1.compareTo(b.$1) : at;
          })))
        entry.$2,
    ];
  }

  List<String> _guidedAfterSetClips(
    SessionPhase phase,
    PoseHubVoiceGuide guide,
    VoiceGuideSetExit? exit, {
    required bool beatStart,
    required int completedSet,
  }) {
    final authoredRest = phase.item?.restSeconds;
    List<String> restFallback() => [
      'p.rest',
      if (authoredRest != null && authoredRest > 0) 'sec.$authoredRest',
    ];
    final after = switch (exit) {
      VoiceGuideSetExit.moreSets =>
        guide.afterSet.moreSets.isNotEmpty
            ? guide.afterSet.moreSets
            : guide.afterSet.moreSetsSameSide.isNotEmpty
            ? guide.afterSet.moreSetsSameSide
            : restFallback(),
      VoiceGuideSetExit.moreSetsSameSide =>
        guide.afterSet.moreSetsSameSide.isNotEmpty
            ? guide.afterSet.moreSetsSameSide
            : guide.afterSet.moreSets.isNotEmpty
            ? guide.afterSet.moreSets
            : restFallback(),
      VoiceGuideSetExit.sideDone =>
        guide.afterSet.sideDone.isNotEmpty
            ? guide.afterSet.sideDone
            : [phase.side == Side.left ? 'p.switch_right' : 'p.switch_left'],
      VoiceGuideSetExit.allDone => guide.afterSet.allDone,
      null => const <String>[],
    };
    final rest = authoredRest == null || !beatStart
        ? authoredRest
        : math.max(
            authoredRest,
            SessionBuilder.minimumCountedLeadInSeconds.toInt() +
                (completedSet + 1 == phase.sets && after.contains('p.last_set')
                    ? 3
                    : 0),
          );
    final sameExerciseRest =
        exit == VoiceGuideSetExit.moreSets ||
        exit == VoiceGuideSetExit.moreSetsSameSide;
    return [
      for (final key in after)
        if (!beatStart ||
            (key != 'p.go' && key != 'p.last_rep' && key != 'p.last_set'))
          ..._guideCommon(
            sameExerciseRest && key.startsWith('sec.') && rest != null
                ? 'sec.$rest'
                : key == 'p.switch_left' || key == 'p.switch_right'
                ? (phase.side == Side.left ? 'p.switch_right' : 'p.switch_left')
                : key,
          ),
    ];
  }

  double _guidedRestOpenerSeconds(SessionPhase restPhase) {
    final id = restPhase.exerciseId;
    if (id == null) return 0;
    final guide = source.voiceGuide(id);
    if (guide == null) return 0;
    final exit =
        restPhase.side != null && guide.sides?.eachSideSeparately == true
        ? VoiceGuideSetExit.moreSetsSameSide
        : VoiceGuideSetExit.moreSets;
    final clips = _guidedAfterSetClips(
      restPhase,
      guide,
      exit,
      beatStart: restPhase.repCountTiming == RepCountTiming.beatStart,
      completedSet: restPhase.set - 1,
    );
    return len(clips);
  }
}
