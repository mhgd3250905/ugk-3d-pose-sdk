// Counted moves are coached like timed holds (2026-11-06): their key points
// are spoken in the gaps between the counts, not only the numbers. Before
// this, SessionScript._rhythmCues (catalog rep_* rhythms) said only
// "开始, 1, 2, 3…" while _hold spread cue1/cue2 over the hold; on the
// SmartFit test pack every rep_cycle / rep_alternate / rep_updown /
// rep_hold move trained without any guidance.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ugk_coach/ugk_coach.dart' show PoseHubAppTestCatalog;
import 'package:ugk_trainer/engine.dart';
import 'package:ugk_trainer/ugk_trainer.dart' show PoseHubActionLibrary;

import 'support.dart';

const _catalog =
    'assets/pose_hub/app-pack-${PoseHubActionLibrary.packVersion}/catalog.json';

/// Fixed r2-era executions of 坐姿猫牛式 / 坐椅雨刷 (inline; they no longer
/// mirror the bundled pack and are not meant to).
const catCow = {
  'kind': 'rep_cycle',
  'leadSeconds': 1,
  'phases': 'go=3.8s@phase.start; back=3.6s@phase.end; rest=0.6s',
  'reps': 6,
};
const wiper = {
  'kind': 'rep_alternate',
  'leadSeconds': 1,
  'phases':
      'go=0.8s@phase.start; hold=1.4s@phase.peak; back=0.7s@phase.end; '
      'rest=1.1s',
  'reps': 6,
  'perSide': 'alternate',
  'repUnit': 'left+right',
  'startingSide': 'right',
};

/// Every own line a move can have, so the sweep tests the script and not
/// which moves happen to have recorded clips.
Map<String, dynamic> _packFor(String id) => {
  'id': id,
  'voice': {
    'lines': [
      for (final (line, ms) in const [
        ('name', 1200),
        ('intro', 2600),
        ('cue1', 2200),
        ('cue2', 2400),
        ('cue3', 2000),
        ('side_switch', 1800),
        ('rest', 2000),
        ('finish', 1500),
      ])
        {
          'id': line,
          'role': line,
          'text': {'zh': '$id $line'},
          'ms': {'zh': ms},
        },
    ],
  },
};

void main() {
  final common = loadJson('smartfit/packs/_common/pack.json');

  bool own(String id, VoiceCue c) => c.clips.any((k) => k.startsWith('$id/'));
  bool keyPoint(String id, VoiceCue c) => c.clips.any(
    (k) =>
        const ['cue1', 'cue2', 'cue3', 'side_switch'].any((l) => k == '$id/$l'),
  );

  void noOverlap(String where, VoiceSource s, List<VoiceCue> cues) {
    final sorted = [...cues]..sort((a, b) => a.at.compareTo(b.at));
    for (var i = 1; i < sorted.length; i++) {
      final prevEnd =
          sorted[i - 1].at + s.total(sorted[i - 1].clips, lang: 'zh');
      expect(
        sorted[i].at,
        greaterThanOrEqualTo(prevEnd - 1e-9),
        reason: '$where: ${sorted[i - 1]} overlaps ${sorted[i]}',
      );
    }
  }

  group('rep_cycle and rep_alternate are coached during the set', () {
    final source = smartSource();
    final script = SessionScript(source: source);

    for (final (name, json, perSide) in [
      ('rep_cycle', catCow, false),
      ('rep_alternate', wiper, true),
    ]) {
      test(name, () {
        final rhythm = Rhythm.fromJson(Map<String, dynamic>.from(json));
        expect(rhythm.counted, isTrue);
        expect(rhythm.derived, isFalse);
        final plan = planOf([reps('h-squat', 6, sets: 2, perSide: perSide)]);
        final b = SessionBuilder(
          rhythms: {'h-squat': rhythm},
          switchSecondsFor: script.switchSecondsFor,
        );
        final phases = b.phases(plan);
        final works = phases.where((p) => p.isWork).toList();
        // An alternating pair is one phase per set (no side switch).
        expect(works, hasLength(2), reason: '$works');
        final spoken = <String>[];
        for (final w in works) {
          final cues = script.cues(w, planSeconds: b.planSeconds(plan));
          noOverlap('$name $w', source, cues);
          // Every count is still said, and still on its beat.
          final last = source.call(VoiceCall.lastRep);
          for (var k = 1; k <= 6; k++) {
            final key = k == 1
                ? source.call(VoiceCall.go)!
                : k == 6
                ? (last != null && source.has(last, lang: 'zh')
                      ? last
                      : 'chime.tick')
                : 'n.$k';
            expect(
              cues.where((c) => c.clips.contains(key)),
              hasLength(1),
              reason: '$name set ${w.set}: count $k',
            );
          }
          final points = cues.where((c) => keyPoint('h-squat', c)).toList();
          expect(points, isNotEmpty, reason: '$name set ${w.set}: $cues');
          for (final c in points) {
            expect(c.priority, CuePriority.coach);
            expect(
              c.at + source.total(c.clips, lang: 'zh'),
              lessThanOrEqualTo(w.seconds),
            );
          }
          spoken.addAll([for (final c in points) ...c.clips]);
        }
        // The whole introduction is not repeated inside the set.
        expect(spoken.where((k) => k == 'h-squat/intro'), isEmpty);

        // And it reaches the output: the queue speaks a key point.
        final output = RecordingOutput();
        final queue = VoiceQueue(
          output: output,
          lib: source,
          settings: const VoiceSettings(),
        );
        final work = works.first;
        final cues = script.cues(work, planSeconds: b.planSeconds(plan));
        for (var t = 0.0; t <= work.seconds; t += .05) {
          for (final c in cues) {
            if (c.at <= t && c.at > t - .05) queue.submit(c, t);
          }
        }
        final assets = output.spoken.expand((s) => s).toList();
        expect(
          assets.any((a) => a.contains('/h-squat/voice/zh/cue')),
          isTrue,
          reason: '$assets',
        );
      });
    }
  });

  test('all built-in trainable actions introduce the first set and guide it '
      'when a full key point fits', () {
    final catalog =
        jsonDecode(File(_catalog).readAsStringSync()) as Map<String, dynamic>;
    final parsed = PoseHubAppTestCatalog.fromJson(catalog);
    expect(parsed.allActions, hasLength(catalog['totalCount'] as int));
    final actions = parsed.allActions.where((a) => a.availableForTraining);
    expect(actions, isNotEmpty);
    final source = DrillPackVoiceSource.fromPacks(
      common: common,
      packs: {for (final action in actions) action.id: _packFor(action.id)},
    );
    final script = SessionScript(source: source);
    final kinds = <String, int>{};
    final failures = <String>[];
    for (final action in actions) {
      final id = action.id;
      final execution = action.executionRhythm!;
      final kind = execution['kind'] as String;
      kinds[kind] = (kinds[kind] ?? 0) + 1;
      final rhythm = Rhythm.fromJson(
        execution,
        startingSide: execution['startingSide'] as String?,
      );
      final dose = action.raw['defaultDose']! as Map<String, Object?>;
      final perSide = action.raw['unilateral'] == true;
      final item = dose['mode'] == 'reps'
          ? reps(id, dose['reps'] as int, perSide: perSide)
          : timed(
              id,
              (dose['seconds'] ?? dose['workSeconds']) as int,
              perSide: perSide,
            );
      final plan = planOf([item]);
      final b = SessionBuilder(
        rhythms: {id: rhythm},
        switchSecondsFor: script.switchSecondsFor,
      );
      final phases = b.phases(plan);
      final prep = phases.firstWhere((p) => p.kind == PhaseKind.prep);
      final work = phases.firstWhere((p) => p.isWork);
      final total = b.planSeconds(plan);
      final prepCues = script.cues(prep, planSeconds: total);
      final workCues = script.cues(work, planSeconds: total);
      final intro = [...prepCues, ...workCues].any(
        (c) => c.clips.contains('$id/name') || c.clips.contains('$id/intro'),
      );
      final guided = workCues.any((c) => keyPoint(id, c));
      var needsWorkCue = true;
      if (work.startsRepsOnBeat) {
        final counts = workCues.where(
          (c) => c.onBeat && c.priority == CuePriority.count,
        );
        expect(counts.map((c) => c.at), [
          for (var k = 0; k < work.reps!; k++) k * work.repBeatSeconds,
        ], reason: id);
        needsWorkCue = hasRoomForBeatCoaching(script, work, workCues);
        noOverlap(id, source, workCues);
      } else if (kind == 'hold' && !guided) {
        // Short holds may only have room for the start call and countdown.
        final start = workCues.firstWhere(
          (c) => c.clips.contains('chime.start'),
        );
        final countdown = workCues.firstWhere((c) => c.clips.contains('n.3'));
        final available =
            countdown.at -
            countdownMargin -
            (start.at + source.total(start.clips, lang: 'zh') + lineGap);
        final lines = [
          work.side == Side.left ? 'side_switch' : 'cue1',
          'cue2',
          'cue3',
        ];
        needsWorkCue = lines.any(
          (line) => source.total(['$id/$line'], lang: 'zh') <= available,
        );
        if (!needsWorkCue) noOverlap('$id short hold', source, workCues);
      }
      if (!intro || (needsWorkCue && !guided)) {
        failures.add(
          '$id ($kind, ${dose['mode']}): intro=$intro '
          'keyPoint=$guided required=$needsWorkCue '
          'prep=${prepCues.where((c) => own(id, c)).toList()} '
          'work=${workCues.map((c) => c.clips.join('+')).toList()}',
        );
      }
    }
    // Structure only: the per-kind split follows the bundled pack's content
    // (V4 moved rep_hold/rep_updown), so it is not pinned here.
    expect(
      kinds.keys,
      everyElement(
        isIn(const [
          'hold',
          'rep_hold',
          'rep_updown',
          'rep_alternate',
          'rep_cycle',
        ]),
      ),
    );
    expect(kinds.values.fold(0, (a, b) => a + b), actions.length);
    expect(failures, isEmpty, reason: failures.join('\n'));
  });
}
