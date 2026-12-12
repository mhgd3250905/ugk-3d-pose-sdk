import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ugk_coach/ugk_coach.dart';
import 'package:ugk_trainer/ugk_trainer.dart';

import 'support.dart';

const _move = 'rep-move';
const _prep = 10.0;
const _cycle = 3.25;
const _reps = 3;
const _goLead = .4 + VoiceCue.onBeatStartTolerance;
const _lastLead = .8 + VoiceCue.onBeatStartTolerance;

void _expectCountIn(SessionRunner runner, double start) {
  final goAt = start - _goLead;
  for (var number = 3; number >= 1; number--) {
    final at = goAt - number;
    expect(_beats(runner.update(at)), [(at, 'n.$number')]);
  }
  expect(_beats(runner.update(goAt)), [(goAt, 'p.go')]);
}

final _rhythm = Rhythm.fromJson({
  'kind': 'rep_updown',
  'leadSeconds': 1.25,
  'phases': [
    {'id': 'go', 'seconds': 1.5},
    {'id': 'back', 'seconds': 1.75},
  ],
});

PoseHubVoiceGuide _guide({bool eachSide = false, bool lastSet = false}) =>
    PoseHubVoiceGuide.tryParse({
      'format': 'pose-hub-voice-guide@1',
      'status': 'ready',
      'mode': 'reps',
      'repSeconds': _cycle,
      'phaseCues': 'steps',
      'count': {'key': 'n.{rep}', 'at': 'rep-end'},
      'before': ['guide.long_intro'],
      'steps': [
        {'at': 0, 'clipId': 'guide.step', 'zh': '稳住', 'en': 'Steady'},
        {'at': 1, 'key': 'p.last_rep'},
      ],
      'reminders': [
        {'afterRep': 2, 'key': 'p.last_rep'},
      ],
      'afterSet': {
        if (lastSet) 'moreSets': ['p.rest', 'p.last_set'],
        'sideDone': ['p.switch_left'],
        'allDone': ['p.nice'],
      },
      if (eachSide)
        'sides': {
          'order': ['right', 'left'],
          'perSide': 'each-side-separately',
        },
    })!;

class _Voice extends ManifestVoiceSource {
  _Voice([this.guide, Map<String, int>? override])
    : super(
        {
          for (final lang in ['zh', 'en']) lang: override ?? _clips,
        },
        const {'start': 100, 'tick': 100, 'end': 100},
        const {},
        const {},
      );

  static final _clips = {
    for (var i = 1; i <= 20; i++) 'n.$i': 400,
    'p.go': 400,
    'p.last_rep': 800,
    'p.last_set': 650,
    'p.ready': 400,
    'p.rest': 400,
    'p.nice': 400,
    'p.switch_left': 400,
    'p.welcome': 400,
    'p.paused': 400,
    'p.resume': 400,
    'guide.step': 500,
    'guide.long_intro': 12000,
  };

  final PoseHubVoiceGuide? guide;

  @override
  PoseHubVoiceGuide? voiceGuide(String exerciseId) =>
      exerciseId == _move ? guide : null;

  @override
  String? voiceGuideClipKey(
    String exerciseId,
    String clipId, {
    required String lang,
  }) => exerciseId == _move && has(clipId, lang: lang) ? clipId : null;

  @override
  String asset(String key, {required String lang}) => key;
}

List<(double, String)> _numbers(Iterable<FiredCue> cues) => [
  for (final fired in cues)
    for (final key in fired.cue.voiceClips)
      if (key.startsWith('n.')) (fired.time, key),
];

List<(double, String)> _beats(Iterable<FiredCue> cues) => [
  for (final fired in cues.where((entry) => entry.cue.onBeat))
    for (final key in fired.cue.voiceClips) (fired.time, key),
];

SessionRunner _runner(
  List<PlanItem> items, {
  required _Voice voice,
  Map<String, Rhythm>? rhythms,
  RepCountTiming timing = RepCountTiming.beatStart,
  String lang = 'zh',
  int prepSeconds = 10,
}) {
  final builder = SessionBuilder(
    rhythms: rhythms ?? {_move: _rhythm},
    voiceGuideFor: voice.voiceGuide,
    repCountTiming: timing,
    prepSeconds: prepSeconds,
  );
  return SessionRunner(
    SessionEngine(builder.phases(planOf(items))),
    SessionScript(source: voice, lang: lang),
  );
}

void main() {
  for (final guided in [false, true]) {
    test(
      '${guided ? 'guided' : 'unguided'} counts start on the beat and enter rest at NC',
      () {
        final voice = _Voice(guided ? _guide() : null);
        // Leave the timing argument out here to also cover the builder default.
        final phases = SessionBuilder(
          rhythms: {_move: _rhythm},
          voiceGuideFor: voice.voiceGuide,
        ).phases(planOf([reps(_move, _reps, sets: 2, rest: 5)]));
        final script = SessionScript(source: voice);
        final runner = SessionRunner(SessionEngine(phases), script);
        final engine = runner.engine;
        expect(engine.phase.seconds, _prep);
        expect(engine.phases[1].repCountTiming, RepCountTiming.beatStart);

        final prepSpeech = runner.cues.where(
          (cue) => cue.voiceClips.isNotEmpty && !cue.onBeat,
        );
        expect(prepSpeech, isNotEmpty);
        expect(
          prepSpeech.every(
            (cue) => cue.at + script.len(cue.clips) <= _prep - 3,
          ),
          isTrue,
        );
        expect(
          runner.cues.expand((cue) => cue.clips),
          isNot(contains('guide.long_intro')),
        );
        _expectCountIn(runner, _prep);

        for (var i = 0; i < _reps; i++) {
          final at = _prep + i * _cycle;
          final number = 'n.${i + 1}';
          final fired = runner.update(at);
          expect(_beats(fired), [(at, number)]);
          expect(engine.phase.repAt(engine.elapsedIn(at)), i + 1);
          if (i == _reps - 2) {
            final reminder = at + _cycle - _lastLead;
            expect(_beats(runner.update(reminder)), [(reminder, 'p.last_rep')]);
          }
          expect(_beats(runner.update(at + _cycle - .001)), isEmpty);
          expect(
            engine.phase.repAt(engine.elapsedIn(at + _cycle - .001)),
            i + 1,
          );
        }

        if (guided) {
          expect(
            runner.cues
                .where((cue) => cue.clips.contains('p.last_rep'))
                .single
                .at,
            closeTo(2 * _cycle - _lastLead, 1e-9),
          );
          final guidance = runner.cues.where(
            (c) => c.clips.contains('guide.step'),
          );
          expect(guidance, isNotEmpty);
          expect(guidance.every((cue) => cue.at % _cycle >= .4), isTrue);
        }

        final workEnd = _prep + _reps * _cycle;
        expect(_numbers(runner.update(workEnd)), isEmpty);
        expect(engine.phase.kind, PhaseKind.rest);
        expect(engine.phaseStart, workEnd);
        expect(engine.visits.last.seconds, _reps * _cycle);

        final secondStart = workEnd + 5;
        _expectCountIn(runner, secondStart);
        expect(_beats(runner.update(secondStart)), [(secondStart, 'n.1')]);
        expect(engine.phase.set, 2);
      },
    );
  }

  test('guided side switch restarts the count after a complete start cue', () {
    final runner = _runner([
      reps(_move, 2, perSide: true),
    ], voice: _Voice(_guide(eachSide: true)));
    final engine = runner.engine;
    _expectCountIn(runner, _prep);
    expect(_beats(runner.update(_prep)), [(_prep, 'n.1')]);
    expect(engine.phase.side, Side.right);
    final second = _prep + _cycle;
    expect(_beats(runner.update(second)), [(second, 'n.2')]);

    final switchStart = _prep + 2 * _cycle;
    final sideDone = runner.update(switchStart);
    expect(engine.phase.kind, PhaseKind.switchSide);
    expect(engine.phaseStart, switchStart);
    expect(sideDone.expand((f) => f.cue.clips), contains('p.switch_left'));

    final leftStart = switchStart + engine.phase.seconds;
    _expectCountIn(runner, leftStart);
    expect(_beats(runner.update(leftStart, waitForGuideSpeech: true)), [
      (leftStart, 'n.1'),
    ]);
    expect(engine.phase.side, Side.left);
    expect(engine.phaseStart, leftStart);
    expect(engine.phase.repAt(0), 1);
  });

  test('alternating sides share a single count per pair', () {
    final pair = Rhythm.fromJson({
      'kind': 'rep_alternate',
      'leadSeconds': 1,
      'repUnit': 'left+right',
      'startingSide': 'right',
      'phases': [
        {'id': 'go', 'seconds': 1.5},
        {'id': 'back', 'seconds': 1.5},
      ],
    });
    final runner = _runner(
      [reps(_move, 2, perSide: true)],
      voice: _Voice(),
      rhythms: {_move: pair},
    );
    final engine = runner.engine;
    expect(engine.phases.where((p) => p.kind == PhaseKind.switchSide), isEmpty);
    _expectCountIn(runner, _prep);
    expect(_beats(runner.update(_prep)), [(_prep, 'n.1')]);
    expect(_numbers(runner.update(_prep + 3)), isEmpty);
    expect(engine.phase.repAt(3), 1);
    final reminder = _prep + 6 - _lastLead;
    expect(_beats(runner.update(reminder)), [(reminder, 'p.last_rep')]);
    expect(_beats(runner.update(_prep + 6)), [(_prep + 6, 'n.2')]);
    expect(_numbers(runner.update(_prep + 9)), isEmpty);
    expect(_beats(runner.update(_prep + 12)), isEmpty);
    expect(engine.done, isTrue);
    expect(engine.phaseStart, _prep + 12);
  });

  for (final lang in ['zh', 'en']) {
    for (final count in [1, 5, 8, 20]) {
      test('$lang $count reps finish Go before the first numeric beat', () {
        final runner = _runner(
          [reps(_move, count)],
          voice: _Voice(_guide()),
          rhythms: {_move: Rhythm.fromRepSeconds(2)},
          lang: lang,
          prepSeconds: 4,
        );
        const start = 4.0;
        _expectCountIn(runner, start);
        for (var rep = 1; rep <= count; rep++) {
          final at = start + (rep - 1) * 2;
          expect(_beats(runner.update(at)), [(at, 'n.$rep')]);
          if (rep == count - 1) {
            final reminder = at + 2 - _lastLead;
            expect(_beats(runner.update(reminder)), [(reminder, 'p.last_rep')]);
          }
        }
        expect(_beats(runner.update(start + count * 2)), [
          (start + count * 2, 'p.nice'),
        ]);
      });
    }

    test(
      '$lang skipping prep plays only Go and then the first numeric beat',
      () {
        final runner = _runner(
          [reps(_move, 5)],
          voice: _Voice(_guide()),
          rhythms: {_move: Rhythm.fromRepSeconds(2)},
          lang: lang,
          prepSeconds: 4,
        );
        const tap = 1.1;
        runner.update(tap);
        runner.skip(tap);
        expect(runner.engine.inSkippedCountIn, isTrue);
        expect(_beats(runner.update(tap)), [(tap, 'p.go')]);
        runner.skip(tap + .1);
        expect(_beats(runner.update(tap + .3)), isEmpty);
        const first = tap + _goLead;
        expect(_beats(runner.update(first)), [(first, 'n.1')]);
        expect(runner.engine.phaseStart, first);
        expect(runner.engine.inSkippedCountIn, isFalse);
        expect(_beats(runner.update(first + 6)), [(first + 6, 'n.4')]);
        final reminder = first + 8 - _lastLead;
        final lastCall = _beats(runner.update(reminder)).single;
        expect(lastCall.$1, closeTo(reminder, 1e-9));
        expect(lastCall.$2, 'p.last_rep');
        expect(_beats(runner.update(first + 8)), [(first + 8, 'n.5')]);
        expect(_beats(runner.update(first + 10)), [(first + 10, 'p.nice')]);
      },
    );

    test(
      '$lang fast beats keep all fitting numbers without a last reminder',
      () {
        final runner = _runner(
          [reps(_move, 8)],
          voice: _Voice(null, {
            ..._Voice._clips,
            'p.go': 950,
            'p.last_rep': 900,
          }),
          rhythms: {_move: Rhythm.fromRepSeconds(.6)},
          lang: lang,
          prepSeconds: 4,
        );
        final go = runner.cues.singleWhere(
          (cue) => cue.voiceClips.contains('p.go'),
        );
        expect(go.at + runner.script.len(go.voiceClips), lessThanOrEqualTo(4));
        expect(_beats(runner.update(go.at)), [(go.at, 'p.go')]);
        for (var rep = 1; rep <= 8; rep++) {
          final at = 4 + (rep - 1) * .6;
          expect(_beats(runner.update(at)), [(at, 'n.$rep')]);
        }
        expect(
          runner.cues.expand((cue) => cue.voiceClips),
          isNot(contains('p.last_rep')),
        );
        expect(_beats(runner.update(4 + 8 * .6)), isEmpty);
      },
    );
  }

  test('absent Go and last-rep recordings still leave both numeric beats', () {
    final clips = {..._Voice._clips}
      ..remove('p.go')
      ..remove('p.last_rep');
    final runner = _runner(
      [reps(_move, 2)],
      voice: _Voice(_guide(), clips),
      prepSeconds: 4,
    );
    runner.skip(1);
    expect(runner.engine.inSkippedCountIn, isFalse);
    expect(_beats(runner.update(1)), [(1.0, 'n.1')]);
    expect(_beats(runner.update(1 + _cycle)), [(1 + _cycle, 'n.2')]);
  });

  test('zero rest still includes a complete countdown and Go', () {
    final runner = _runner(
      [reps(_move, 1, sets: 2, rest: 0)],
      voice: _Voice(_guide()),
      prepSeconds: 4,
    );
    final restAt = 4 + _cycle;
    expect(runner.engine.phases[2].seconds, 4);
    runner.update(4);
    _expectCountIn(runner, restAt + 4);
    expect(_beats(runner.update(restAt + 4)), [(restAt + 4, 'n.1')]);
    expect(runner.engine.phase.set, 2);
  });

  test('a missed final beat is never made up after the action starts', () {
    final runner = _runner([reps(_move, 2)], voice: _Voice(_guide()));
    runner.update(_prep);
    expect(_beats(runner.update(_prep + _cycle + .3)), isEmpty);
    expect(_beats(runner.update(_prep + 2 * _cycle)), [
      (_prep + 2 * _cycle, 'p.nice'),
    ]);
  });

  for (final rest in [0, 10]) {
    test(
      'a guided last-set announcement fits before countdown with ${rest}s specified rest',
      () {
        final runner = _runner(
          [reps(_move, 1, sets: 2, rest: rest)],
          voice: _Voice(_guide(lastSet: true)),
          rhythms: {_move: Rhythm.fromRepSeconds(2)},
          prepSeconds: 3,
        );
        final nextStart = rest == 0 ? 13.0 : 16.0;
        expect(runner.engine.phases[2].seconds, nextStart - 6);
        runner.update(4);
        expect(_beats(runner.update(6)), [(6.0, 'p.rest')]);
        expect(_beats(runner.update(7.5)), [(7.5, 'p.last_set')]);
        _expectCountIn(runner, nextStart);
        expect(_beats(runner.update(nextStart)), [(nextStart, 'n.1')]);
        expect(_beats(runner.update(nextStart + 2)), [
          (nextStart + 2, 'p.nice'),
        ]);
      },
    );
  }

  const segmentedMove = PlanItem(
    exerciseId: _move,
    mode: DoseMode.reps,
    sets: 1,
    perSide: false,
    restSeconds: 0,
    segments: [
      PlanSegment(id: 'first', exerciseId: _move, mode: DoseMode.reps, reps: 2),
      PlanSegment(
        id: 'second',
        exerciseId: _move,
        mode: DoseMode.reps,
        reps: 1,
      ),
    ],
  );

  testWidgets('contiguous counts show the same total over both segments', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: TrainerPlayer(
          plan: planOf([segmentedMove]),
          sessionBuilder: SessionBuilder(
            prepSeconds: 0,
            rhythms: {_move: Rhythm.fromRepSeconds(2)},
          ),
          drillOf: (id) => TrainerDrill(id: id, name: 'Move'),
          strings: TrainerStrings.zh(),
          theme: TrainerTheme.playerV1,
          keepAlive: false,
          mediaBuilder: (_, _) => const SizedBox.expand(),
          onFinished: (_) async {},
        ),
      ),
    );
    (String, String) count() {
      final digits = tester.widget<TrainerV1PhaseCountdown>(
        find.byType(TrainerV1PhaseCountdown),
      );
      return (digits.value, digits.unit);
    }

    await tester.pump(const Duration(milliseconds: 100));
    final first = count();
    await tester.pump(const Duration(seconds: 4));
    expect([first, count()], [('1', '/ 3 次'), ('3', '/ 3 次')]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('the final reminder can fit in the preceding contiguous segment', () {
    final runner = _runner(
      [segmentedMove],
      voice: _Voice(),
      rhythms: {_move: Rhythm.fromRepSeconds(2)},
      prepSeconds: 3,
    );
    _expectCountIn(runner, 4);
    expect(_beats(runner.update(4)), [(4.0, 'n.1')]);
    expect(_beats(runner.update(6)), [(6.0, 'n.2')]);
    final reminder = 8 - _lastLead;
    expect(_beats(runner.update(reminder)), [(reminder, 'p.last_rep')]);
    expect(_beats(runner.update(8)), [(8.0, 'n.3')]);
    expect(runner.engine.phase.repAt(0), 3);
    runner.update(10);
    final recorded = SessionRecorder.itemsOf(
      planOf([segmentedMove]),
      runner.engine,
    );
    expect(recorded.single.completedReps, 3);
  });

  test('a host-inserted break resets both the number and the target', () {
    final work = SessionBuilder()
        .phases(planOf([segmentedMove]))
        .where((p) => p.isWork);
    final rebuilt = SessionBuilder.reconcileCountedSets([
      work.first,
      const SessionPhase(kind: PhaseKind.switchSide, seconds: 5),
      work.last,
    ]);
    expect(rebuilt.first.countedSetReps, 2);
    expect(rebuilt.first.endsCountedSet, isTrue);
    expect(rebuilt.first.precedesFinalCountedRep, isFalse);
    expect(rebuilt.last.repAt(0), 1);
    expect(rebuilt.last.countedSetReps, 1);
  });

  test(
    'legacy mode keeps the lead, old countdown, and guided rep-end counts',
    () {
      final runner = _runner(
        [reps(_move, _reps)],
        voice: _Voice(_guide()),
        timing: RepCountTiming.legacy,
      );
      final engine = runner.engine;
      expect(_numbers(runner.update(_prep - 3)), [(_prep - 3, 'n.3')]);
      expect(_numbers(runner.update(_prep - 2)), [(_prep - 2, 'n.2')]);
      expect(_numbers(runner.update(_prep - 1)), [(_prep - 1, 'n.1')]);
      expect(_numbers(runner.update(_prep)), isEmpty);
      expect(engine.phase.seconds, 11);
      expect(_numbers(runner.update(_prep + 4.5)), [(_prep + 4.5, 'n.1')]);
      expect(_numbers(runner.update(_prep + 7.75)), [(_prep + 7.75, 'n.2')]);
      expect(_numbers(runner.update(_prep + 11)), [(_prep + 11, 'n.3')]);
      expect(engine.done, isTrue);
    },
  );

  test('prep sizing sees the same duration as before the beat change', () {
    final plan = planOf([reps(_move, _reps)]);
    double size(
      PlanItem _,
      String _, {
      required double minimum,
      required double planSeconds,
    }) => minimum + planSeconds;

    final modern = SessionBuilder(
      rhythms: {_move: _rhythm},
      prepSecondsFor: size,
    ).phases(plan);
    final legacy = SessionBuilder(
      rhythms: {_move: _rhythm},
      prepSecondsFor: size,
      repCountTiming: RepCountTiming.legacy,
    ).phases(plan);
    expect(modern.first.seconds, legacy.first.seconds);
    expect(modern[1].seconds, _reps * _cycle);
  });

  test('a time dose on an authored rhythm keeps the legacy clock', () {
    final modern = _runner([timed(_move, 12)], voice: _Voice(_guide()));
    final legacy = _runner(
      [timed(_move, 12)],
      voice: _Voice(_guide()),
      timing: RepCountTiming.legacy,
    );
    for (var t = 0.0; t <= _prep + 12; t += .25) {
      expect(_numbers(modern.update(t)), _numbers(legacy.update(t)));
      expect(modern.engine.phase.kind, legacy.engine.phase.kind);
      expect(
        modern.engine.phase.startsRepsOnBeat,
        legacy.engine.phase.startsRepsOnBeat,
      );
      expect(modern.engine.phase.seconds, legacy.engine.phase.seconds);
    }
  });

  test('timed holds keep their original prep and end countdowns', () {
    final runner = _runner([timed(_move, 12)], voice: _Voice(), rhythms: {});
    expect(_numbers(runner.update(_prep - 3)), [(_prep - 3, 'n.3')]);
    expect(_numbers(runner.update(_prep - 2)), [(_prep - 2, 'n.2')]);
    expect(_numbers(runner.update(_prep - 1)), [(_prep - 1, 'n.1')]);
    expect(_numbers(runner.update(_prep)), isEmpty);
    expect(runner.engine.phase.repAt(0), isNull);
    expect(runner.engine.phase.seconds, 12);
    expect(_numbers(runner.update(_prep + 9)), [(_prep + 9, 'n.3')]);
    expect(_numbers(runner.update(_prep + 10)), [(_prep + 10, 'n.2')]);
    expect(_numbers(runner.update(_prep + 11)), [(_prep + 11, 'n.1')]);
    runner.update(_prep + 12);
    expect(runner.engine.done, isTrue);
  });

  test('manual completion still owns the end of a self-paced set', () {
    final runner = _runner(
      [reps(_move, _reps)],
      voice: _Voice(),
      rhythms: {_move: Rhythm.selfPacedReps},
    );
    expect(_numbers(runner.update(_prep)), isEmpty);
    expect(_numbers(runner.update(_prep + 100)), isEmpty);
    expect(runner.engine.awaitingCompletion, isTrue);
    expect(runner.engine.phase.repAt(0), isNull);
    runner.completeSet(_prep + 100);
    expect(runner.engine.done, isTrue);
    expect(runner.engine.visits.last.exit, PhaseExit.completed);
  });

  for (final phase in [PhaseKind.prep, PhaseKind.switchSide]) {
    testWidgets('${phase.name} shows 3, 2, 1 with one count-in track', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final isSwitch = phase == PhaseKind.switchSide;
      final voice = _Voice(isSwitch ? _guide(eachSide: true) : null);
      final output = RecordingOutput();
      final plan = planOf([reps(_move, 2, perSide: isSwitch)]);
      final rhythms = {_move: _rhythm};
      final builder = SessionBuilder(
        rhythms: rhythms,
        prepSeconds: isSwitch ? 0 : 10,
        voiceGuideFor: voice.voiceGuide,
      );
      final phases = builder.phases(plan);
      final countIn = phases.singleWhere((p) => p.kind == phase);
      final dock = find.byKey(const ValueKey('counter'));
      final mark = find.byKey(const ValueKey('player-v1-prep-digit'));

      const track = 'packages/ugk_trainer_runtime/assets/countdown/zh.wav';
      List<String> countdownAudio() => [
        for (final line in output.spoken)
          for (final key in line)
            if (key == track || key.startsWith('n.')) key,
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: TrainerPlayer(
            plan: plan,
            sessionBuilder: builder,
            drillOf: (id) => TrainerDrill(id: id, name: 'Move $id'),
            strings: TrainerStrings.zh(),
            theme: TrainerTheme.playerV1,
            keepAlive: false,
            voice: TrainerVoice(source: voice, output: output),
            mediaBuilder: (_, _) => const SizedBox.expand(),
            onFinished: (_) async {},
          ),
        ),
      );
      await tester.pump();
      if (isSwitch) {
        final firstSide = phases.firstWhere((p) => p.isWork);
        await tester.pump(
          Duration(milliseconds: (firstSide.seconds * 1000).round()),
        );
        output.spoken.clear();
      }

      await tester.pump(
        Duration(
          milliseconds: ((countIn.seconds - 3 - _goLead) * 1000).round() - 1,
        ),
      );
      expect(countdownAudio(), isEmpty);
      expect(
        tester
            .widget<TrainerV1PhaseCountdown>(
              find.byType(TrainerV1PhaseCountdown),
            )
            .value,
        '4',
      );
      expect(mark, findsNothing);

      for (final number in [3, 2, 1]) {
        await tester.pump(Duration(milliseconds: number == 3 ? 51 : 1000));
        expect(
          tester.widgetList<Text>(dock).map((widget) => widget.data),
          contains('$number'),
        );
        expect(countdownAudio(), [track]);
        if (!isSwitch) {
          expect(
            tester.widgetList<Text>(mark).map((widget) => widget.data),
            contains('$number'),
          );
        }
      }

      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'player fast-forward starts Go and discards remaining countdown',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final output = RecordingOutput();
      await tester.pumpWidget(
        MaterialApp(
          home: TrainerPlayer(
            plan: planOf([reps(_move, 5)]),
            rhythms: {_move: Rhythm.fromRepSeconds(2)},
            drillOf: (id) => TrainerDrill(id: id, name: 'Move $id'),
            strings: TrainerStrings.zh(),
            theme: TrainerTheme.playerV1,
            prepSeconds: 4,
            keepAlive: false,
            voice: TrainerVoice(source: _Voice(), output: output),
            mediaBuilder: (_, _) => const SizedBox.expand(),
            onFinished: (_) async {},
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      output.spoken.clear();

      final skip = find.byKey(const ValueKey('skip'));
      await tester.tap(skip);
      await tester.pump();
      expect(output.spoken, [
        ['p.go'],
      ]);
      await tester.tap(skip);
      await tester.pump(const Duration(milliseconds: 500));
      expect(output.spoken, [
        ['p.go'],
      ]);
      await tester.pump(const Duration(milliseconds: 50));
      expect(output.spoken, [
        ['p.go'],
        ['n.1'],
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'voice, visible count, and ring hold the same beat across pause',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final voice = _Voice();
      final output = RecordingOutput();
      List<String> spokenNumbers() => [
        for (final line in output.spoken)
          for (final key in line)
            if (key.startsWith('n.')) key,
      ];
      String shown() => tester
          .widget<TrainerV1PhaseCountdown>(find.byType(TrainerV1PhaseCountdown))
          .value;
      double progress() => tester
          .widget<UgkPlayPauseButton>(find.byKey(const ValueKey('pause')))
          .progress
          .value;

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: TrainerPlayer(
            plan: planOf([reps(_move, _reps)]),
            rhythms: {_move: Rhythm.fromRepSeconds(3)},
            drillOf: (id) => TrainerDrill(id: id, name: 'Move $id'),
            strings: TrainerStrings.zh(),
            theme: TrainerTheme.playerV1,
            prepSeconds: 0,
            keepAlive: false,
            voice: TrainerVoice(source: voice, output: output),
            mediaBuilder: (_, _) => const SizedBox.expand(),
            onFinished: (_) async {},
          ),
        ),
      );
      await tester.pump();
      expect(output.spoken, [
        ['n.1'],
      ]);
      expect(spokenNumbers(), ['n.1']);
      expect(shown(), '1');
      expect(progress(), 0);

      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const ValueKey('pause')));
      final pausedProgress = progress();
      expect(pausedProgress, closeTo(.5 / 9, 1e-9));
      await tester.pump(const Duration(seconds: 3));
      expect(spokenNumbers(), ['n.1']);
      expect(shown(), '1');
      expect(progress(), pausedProgress);

      await tester.tap(find.byKey(const ValueKey('pause')));
      await tester.pump(const Duration(milliseconds: 2450));
      expect(spokenNumbers(), ['n.1']);
      expect(shown(), '1');
      await tester.pump(const Duration(milliseconds: 50));
      expect(spokenNumbers(), ['n.1', 'n.2']);
      expect(shown(), '2');
      expect(progress(), closeTo(1 / 3, 1e-9));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
