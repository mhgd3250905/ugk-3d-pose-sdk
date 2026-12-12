import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ugk_coach/ugk_coach.dart';
import 'package:ugk_trainer_runtime/ugk_trainer_runtime.dart';

void main() {
  testWidgets(
    'opting out of system controls preserves previous exercise navigation',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: TrainerPlayer(
            plan: _plan,
            prepSeconds: 1,
            keepAlive: false,
            drillOf: (id) => TrainerDrill(id: id, name: id),
            strings: TrainerStrings.en(),
            voice: TrainerVoice(
              source: _voiceSource(),
              output: _RecordingVoice(),
              settings: const VoiceSettings(language: 'en'),
            ),
            mediaBuilder: (_, _) => const SizedBox(height: 50),
            onFinished: (_) async {},
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 8));
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('Set 2/2'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('prev')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('Set 1/2'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    },
    variant: _mediaControlPlatforms,
  );

  test('segments display the total reps for the current set', () {
    for (final reps in [2, 1]) {
      final segment = SessionPhase(
        kind: PhaseKind.work,
        seconds: 4,
        reps: reps,
        countedSetReps: 3,
        itemIndex: 0,
        set: 1,
        sets: 1,
      );
      expect(
        TrainerStrings.en().notificationSubtitle(
          segment,
          exerciseCount: 1,
          isPaused: false,
        ),
        endsWith(' · 3 reps'),
      );
    }
  });

  testWidgets(
    'remote commands wait for discomfort and early exit releases audio before save',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = TrainingKeepAlive.channel;
      Object? session;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'start') {
          session = (call.arguments as Map<Object?, Object?>)['session'];
        }
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final voice = _RecordingVoice();
      final decision = Completer<DiscomfortDecision?>();
      final save = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          home: TrainerPlayer(
            plan: _plan,
            prepSeconds: 1,
            drillOf: (id) => TrainerDrill(id: id, name: id),
            strings: TrainerStrings.en(),
            voice: TrainerVoice(
              source: _voiceSource(),
              output: voice,
              settings: const VoiceSettings(language: 'en'),
            ),
            mediaBuilder: (_, _) => const SizedBox(height: 50),
            onDiscomfort: (_, _) => decision.future,
            onFinished: (_) => save.future,
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(session, isNotNull);
      await tester.tap(find.byKey(const ValueKey('discomfort')));
      await tester.pump();
      bool playing() => tester
          .widget<UgkPlayPauseButton>(find.byType(UgkPlayPauseButton))
          .isPlaying;
      expect(playing(), isFalse);
      for (final command in ['resume', 'next']) {
        await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(
            MethodCall('mediaControl', {
              'session': session,
              'command': command,
            }),
          ),
          (_) {},
        );
        await tester.pump();
        expect(playing(), isFalse);
        expect(find.text('Squat'), findsWidgets);
        expect(find.textContaining('Set 1/2'), findsWidgets);
      }
      decision.complete(null);
      await tester.pump();
      expect(playing(), isTrue);
      await tester.tap(find.byKey(const ValueKey('close')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byKey(const ValueKey('close-confirm')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(voice.ends, 1);
      save.complete();
      await tester.pumpWidget(const SizedBox());
      expect(voice.ends, 1);
    },
    variant: _mediaControlPlatforms,
  );

  test('notification localizes counted, timed and resting phases', () {
    const counted = SessionPhase(
      kind: PhaseKind.work,
      seconds: 24,
      itemIndex: 2,
      set: 2,
      sets: 3,
      reps: 8,
    );
    const timed = SessionPhase(
      kind: PhaseKind.work,
      seconds: 30,
      itemIndex: 2,
      set: 2,
      sets: 3,
      side: Side.left,
    );
    const rightSide = SessionPhase(
      kind: PhaseKind.work,
      seconds: 24,
      itemIndex: 2,
      set: 2,
      sets: 3,
      side: Side.right,
      reps: 8,
    );
    const rest = SessionPhase(kind: PhaseKind.rest, seconds: 15);
    final zh = TrainerStrings.zh();
    final en = TrainerStrings.en();

    expect(
      zh.notificationSubtitle(counted, exerciseCount: 8, isPaused: false),
      '第 3/8 个 · 第 2/3 组 · 8 次',
    );
    expect(
      zh.notificationSubtitle(timed, exerciseCount: 8, isPaused: true),
      '已暂停 · 第 3/8 个 · 第 2/3 组 · 左侧 · 30 秒',
    );
    expect(
      zh.notificationSubtitle(
        rest,
        exerciseCount: 8,
        isPaused: false,
        nextExercise: '深蹲',
      ),
      '休息 · 下一个：深蹲',
    );
    expect(
      en.notificationSubtitle(rightSide, exerciseCount: 8, isPaused: false),
      'Exercise 3/8 · Set 2/3 · Right · 8 reps',
    );
    expect(
      en.notificationSubtitle(
        rest,
        exerciseCount: 8,
        isPaused: true,
        nextExercise: 'Squat',
      ),
      'Paused · Rest · Next: Squat',
    );
  });

  testWidgets('system commands use the player clock, voice and navigation', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = TrainingKeepAlive.channel;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    final voice = _RecordingVoice();
    final saved = <SessionResult>[];
    await tester.pumpWidget(
      MaterialApp(
        home: TrainerPlayer(
          plan: _plan,
          prepSeconds: 1,
          transitionSeconds: 4,
          drillOf: (id) => TrainerDrill(id: id, name: id),
          strings: TrainerStrings.en(),
          voice: TrainerVoice(
            source: _voiceSource(),
            output: voice,
            settings: const VoiceSettings(language: 'en'),
          ),
          mediaBuilder: (_, _) => const SizedBox(height: 50),
          onFinished: (result) async => saved.add(result),
        ),
      ),
    );
    final start = calls.firstWhere((call) => call.method == 'start');
    Map<Object?, Object?> args(MethodCall call) =>
        call.arguments as Map<Object?, Object?>;
    final session = args(start)['session'];
    List<Map<Object?, Object?>> states() => [
      for (final call in calls)
        if (call.method == 'setPlaybackState')
          args(call)['playback'] as Map<Object?, Object?>,
    ];
    Future<void> command(String name) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('mediaControl', {'session': session, 'command': name}),
        ),
        (_) {},
      );
      await tester.pump();
    }

    final pauseButton = find.byType(UgkPlayPauseButton);
    await tester.pump(const Duration(seconds: 1));
    expect(states(), hasLength(1));
    expect(states().single['durationMs'], 8000);
    await tester.pump(const Duration(seconds: 2));
    expect(states(), hasLength(1));

    await command('pause');
    expect(states(), hasLength(2));
    expect(states().last['positionMs'], 2000);
    expect(tester.widget<UgkPlayPauseButton>(pauseButton).isPlaying, isFalse);
    expect(voice.spoken.single, endsWith('p.paused.m4a'));

    await command('previous');
    expect(states(), hasLength(3));
    expect(states().last['positionMs'], 0);
    expect(
      states().last['text'],
      'Paused · Exercise 1/2 · Set 1/2 · 8 seconds',
    );
    await command('resume');
    expect(states(), hasLength(4));
    expect(tester.widget<UgkPlayPauseButton>(pauseButton).isPlaying, isTrue);
    expect(voice.spoken.last, endsWith('p.resume.m4a'));

    await tester.pump(const Duration(seconds: 8));
    expect(states(), hasLength(5));
    expect(states().last['text'], 'Rest · Next: Squat');
    expect(states().last['durationMs'], 4000);
    await command('next');
    expect(states().last['text'], 'Exercise 1/2 · Set 2/2 · 8 seconds');
    await command('previous');
    expect(states().last['text'], 'Exercise 1/2 · Set 2/2 · 8 seconds');
    expect(states().last['positionMs'], 0);
    await command('next');
    expect(states().last['title'], 'Squat');
    expect(states().last['text'], 'Rest · Next: Bridge');
    await command('next');
    expect(states().last['title'], 'Bridge');
    expect(find.text('Bridge'), findsWidgets);
    await command('next');
    expect(saved, hasLength(1));
    expect(find.text('Session complete!'), findsOneWidget);
    if (TrainingKeepAlive.supportsIOSMediaControls) {
      expect(calls.where((call) => call.method == 'stop'), hasLength(1));
    }
    await tester.pumpWidget(const SizedBox());
  }, variant: _mediaControlPlatforms);
}

const _mediaControlPlatforms = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
});

const _plan = TrainingPlan(
  id: 'notification-training',
  source: 'template',
  title: 'Notification training',
  goal: 'core',
  scene: 'home',
  level: 1,
  targetMinutes: 1,
  blocks: [
    PlanBlock(
      id: 'main',
      name: 'Main',
      type: BlockType.main,
      items: [
        PlanItem(
          exerciseId: 'Squat',
          mode: DoseMode.time,
          sets: 2,
          workSeconds: 8,
          perSide: false,
          restSeconds: 4,
        ),
        PlanItem(
          exerciseId: 'Bridge',
          mode: DoseMode.time,
          sets: 1,
          workSeconds: 9,
          perSide: false,
          restSeconds: 0,
        ),
      ],
    ),
  ],
);

DrillPackVoiceSource _voiceSource() => DrillPackVoiceSource.fromPacks(
  common: {
    'id': '_common',
    'voice': {
      'lines': [
        for (final id in ['p.paused', 'p.resume'])
          {
            'id': id,
            'ms': {'en': 30},
          },
      ],
    },
  },
);

class _RecordingVoice extends MutedVoiceOutput {
  int ends = 0;

  @override
  Future<void> end() async {
    ends++;
  }

  final spoken = <String>[];

  @override
  Future<void> speak(List<String> assets) async => spoken.addAll(assets);
}
