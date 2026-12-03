import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ugk_coach/ugk_coach.dart';
import 'package:ugk_trainer/ugk_trainer.dart';

import 'support.dart';

const _move = 'rep-move';
const _prep = 10.0;
const _cycle = 3.25;
const _reps = 3;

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
        expect(_numbers(runner.update(_prep - 3)), [(_prep - 3, 'n.3')]);
        expect(_numbers(runner.update(_prep - 2)), [(_prep - 2, 'n.2')]);
        expect(_numbers(runner.update(_prep - 1)), [(_prep - 1, 'n.1')]);

        for (var i = 0; i < _reps; i++) {
          final at = _prep + i * _cycle;
          final number = ['p.go', 'n.2', 'p.last_rep'][i];
          final fired = runner.update(at);
          expect(_beats(fired), [(at, number)]);
          expect(
            fired
                .singleWhere((f) => f.cue.voiceClips.contains(number))
                .cue
                .onBeat,
            isTrue,
          );
          expect(engine.phase.repAt(engine.elapsedIn(at)), i + 1);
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
            2 * _cycle,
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
        expect(_numbers(runner.update(secondStart - 3)), [
          (secondStart - 3, 'n.3'),
        ]);
        expect(_numbers(runner.update(secondStart - 2)), [
          (secondStart - 2, 'n.2'),
        ]);
        expect(_numbers(runner.update(secondStart - 1)), [
          (secondStart - 1, 'n.1'),
        ]);
        expect(_beats(runner.update(secondStart)), [(secondStart, 'p.go')]);
        expect(engine.phase.set, 2);
      },
    );
  }

  test('guided side switch counts in and starts the new side on time', () {
    final runner = _runner([
      reps(_move, 2, perSide: true),
    ], voice: _Voice(_guide(eachSide: true)));
    final engine = runner.engine;
    expect(_beats(runner.update(_prep)), [(_prep, 'p.go')]);
    expect(engine.phase.side, Side.right);
    final second = _prep + _cycle;
    expect(_beats(runner.update(second)), [(second, 'p.last_rep')]);

    final switchStart = _prep + 2 * _cycle;
    final sideDone = runner.update(switchStart);
    expect(engine.phase.kind, PhaseKind.switchSide);
    expect(engine.phaseStart, switchStart);
    expect(sideDone.expand((f) => f.cue.clips), contains('p.switch_left'));

    final leftStart = switchStart + engine.phase.seconds;
    expect(_numbers(runner.update(leftStart - 3)), [(leftStart - 3, 'n.3')]);
    expect(_numbers(runner.update(leftStart - 2)), [(leftStart - 2, 'n.2')]);
    expect(_numbers(runner.update(leftStart - 1)), [(leftStart - 1, 'n.1')]);
    expect(_beats(runner.update(leftStart, waitForGuideSpeech: true)), [
      (leftStart, 'p.go'),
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
    expect(_beats(runner.update(_prep)), [(_prep, 'p.go')]);
    expect(_numbers(runner.update(_prep + 3)), isEmpty);
    expect(engine.phase.repAt(3), 1);
    expect(_beats(runner.update(_prep + 6)), [(_prep + 6, 'p.last_rep')]);
    expect(_numbers(runner.update(_prep + 9)), isEmpty);
    expect(_beats(runner.update(_prep + 12)), isEmpty);
    expect(engine.done, isTrue);
    expect(engine.phaseStart, _prep + 12);
  });

  for (final lang in ['zh', 'en']) {
    test('$lang 1, 8 and 20 reps say only their scheduled beat cues', () {
      for (final count in [1, 8, 20]) {
        final runner = _runner(
          [reps(_move, count)],
          voice: _Voice(_guide()),
          rhythms: {_move: Rhythm.fromRepSeconds(2)},
          lang: lang,
          prepSeconds: 3,
        );
        final timeline = [
          for (var at = 0; at <= 3 + 2 * count; at++)
            ..._beats(runner.update(at.toDouble())),
        ];
        expect(timeline, [
          (0.0, 'n.3'),
          (1.0, 'n.2'),
          (2.0, 'n.1'),
          (3.0, 'p.go'),
          for (var rep = 2; rep <= count; rep++)
            (3.0 + (rep - 1) * 2, rep == count ? 'p.last_rep' : 'n.$rep'),
          (3.0 + count * 2, 'p.nice'),
        ]);
      }
    });
  }

  test(
    'fast beats use a fitting final number when the phrases are too long',
    () {
      final runner = _runner(
        [reps(_move, 8)],
        voice: _Voice(null, {..._Voice._clips, 'p.go': 950, 'p.last_rep': 900}),
        rhythms: {_move: Rhythm.fromRepSeconds(.6)},
        prepSeconds: 3,
      );
      final first = runner.update(3).singleWhere((f) => f.cue.onBeat);
      expect(first.cue.clips, ['chime.start']);
      expect(_beats(runner.update(3.6)), [(3.6, 'n.2')]);
      final last = 3 + 7 * .6;
      expect(_beats(runner.update(last)), [(last, 'n.8')]);
      expect(_beats(runner.update(3 + 8 * .6)), isEmpty);
    },
  );

  test('missing start and last-rep assets use chimes without late speech', () {
    final clips = {..._Voice._clips}
      ..remove('p.go')
      ..remove('p.last_rep');
    final runner = _runner(
      [reps(_move, 2)],
      voice: _Voice(_guide(), clips),
      prepSeconds: 3,
    );
    final first = runner.update(3).singleWhere((f) => f.cue.onBeat);
    expect(first.cue.clips, ['chime.start']);
    final last = runner.update(3 + _cycle).singleWhere((f) => f.cue.onBeat);
    expect(last.cue.clips, ['chime.tick']);
  });

  test(
    'zero configured rest still fits the next complete counted-set countdown',
    () {
      final runner = _runner(
        [reps(_move, 1, sets: 2, rest: 0)],
        voice: _Voice(_guide()),
        prepSeconds: 3,
      );
      final restAt = 3 + _cycle;
      expect(runner.engine.phases[2].seconds, 3);
      runner.update(3);
      expect(_beats(runner.update(restAt)), [(restAt, 'n.3')]);
      expect(_beats(runner.update(restAt + 1)), [(restAt + 1, 'n.2')]);
      expect(_beats(runner.update(restAt + 2)), [(restAt + 2, 'n.1')]);
      expect(_beats(runner.update(restAt + 3)), [(restAt + 3, 'p.go')]);
      expect(runner.engine.phase.set, 2);
    },
  );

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
        final nextStart = rest == 0 ? 11.0 : 15.0;
        expect(runner.engine.phases[2].seconds, nextStart - 5);
        runner.update(3);
        expect(_beats(runner.update(5)), [(5.0, 'p.rest')]);
        expect(_beats(runner.update(6.5)), [(6.5, 'p.last_set')]);
        expect(_beats(runner.update(nextStart - 3)), [(nextStart - 3, 'n.3')]);
        expect(_beats(runner.update(nextStart - 2)), [(nextStart - 2, 'n.2')]);
        expect(_beats(runner.update(nextStart - 1)), [(nextStart - 1, 'n.1')]);
        expect(_beats(runner.update(nextStart)), [(nextStart, 'p.go')]);
        expect(_beats(runner.update(nextStart + 2)), [
          (nextStart + 2, 'p.nice'),
        ]);
      },
    );
  }

  test(
    'consecutive segments in the same counted set share go and the last rep',
    () {
      final runner = _runner(
        [
          PlanItem(
            exerciseId: _move,
            mode: DoseMode.reps,
            sets: 1,
            perSide: false,
            restSeconds: 0,
            segments: const [
              PlanSegment(
                id: 'first',
                exerciseId: _move,
                mode: DoseMode.reps,
                reps: 2,
              ),
              PlanSegment(
                id: 'second',
                exerciseId: _move,
                mode: DoseMode.reps,
                reps: 2,
              ),
            ],
          ),
        ],
        voice: _Voice(),
        rhythms: {_move: Rhythm.fromRepSeconds(2)},
        prepSeconds: 3,
      );
      expect(_beats(runner.update(3)), [(3.0, 'p.go')]);
      expect(_beats(runner.update(5)), [(5.0, 'n.2')]);
      expect(_beats(runner.update(7)), [(7.0, 'n.3')]);
      expect(runner.engine.phase.repAt(0), 3);
      expect(_beats(runner.update(9)), [(9.0, 'p.last_rep')]);
    },
  );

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
    testWidgets('${phase.name} shows 3, 2, 1 on the frame each is spoken', (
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

      List<String> spokenNumbers() => [
        for (final line in output.spoken)
          for (final key in line)
            if (key.startsWith('n.')) key,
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
        Duration(milliseconds: ((countIn.seconds - 3) * 1000).round() - 1),
      );
      expect(spokenNumbers(), isEmpty);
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
        await tester.pump(Duration(milliseconds: number == 3 ? 1 : 1000));
        expect(tester.widget<Text>(dock).data, '$number');
        expect(spokenNumbers(), [for (var n = 3; n >= number; n--) 'n.$n']);
        if (!isSwitch) {
          expect(tester.widget<Text>(mark).data, '$number');
        }
      }

      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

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
        ['p.go'],
      ]);
      expect(spokenNumbers(), isEmpty);
      expect(shown(), '1');
      expect(progress(), 0);

      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const ValueKey('pause')));
      final pausedProgress = progress();
      expect(pausedProgress, closeTo(.5 / 9, 1e-9));
      await tester.pump(const Duration(seconds: 3));
      expect(spokenNumbers(), isEmpty);
      expect(shown(), '1');
      expect(progress(), pausedProgress);

      await tester.tap(find.byKey(const ValueKey('pause')));
      await tester.pump(const Duration(milliseconds: 2450));
      expect(spokenNumbers(), isEmpty);
      expect(shown(), '1');
      await tester.pump(const Duration(milliseconds: 50));
      expect(spokenNumbers(), ['n.2']);
      expect(shown(), '2');
      expect(progress(), closeTo(1 / 3, 1e-9));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
