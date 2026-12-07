import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:ugk_trainer_runtime/engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final lang in ['zh', 'en']) {
    test('$lang count track has three one-second-spaced onsets', () async {
      final wave = await rootBundle.load(_asset(lang));
      final rate = wave.getUint32(24, Endian.little);
      expect(rate, 24000);
      expect(wave.getUint16(22, Endian.little), 1);
      final window = rate ~/ 200;
      int energy(int at) {
        var result = 0;
        for (var i = at; i < at + window; i++) {
          final sample = wave.getInt16(44 + i * 2, Endian.little);
          result += sample * sample;
        }
        return result;
      }

      for (var digit = 0; digit < 3; digit++) {
        final onset = digit * rate;
        if (digit > 0) expect(energy(onset - window), 0);
        expect(energy(onset), greaterThanOrEqualTo(window * 180 * 180));
      }
      expect((wave.lengthInBytes - 44) / (rate * 2), 2.6);
    });

    testWidgets('$lang queues one whole track before Go and rep one', (
      tester,
    ) async {
      final lib = ManifestVoiceSource(
        {
          lang: {'n.1': 380, 'n.2': 450, 'n.3': 450, 'p.go': 550},
        },
        const {},
        const {},
        const {},
      );
      final script = SessionScript(source: lib, lang: lang);
      final engine = SessionEngine([
        const SessionPhase(
          kind: PhaseKind.prep,
          seconds: 4,
          repCountTiming: RepCountTiming.beatStart,
        ),
        SessionPhase(
          kind: PhaseKind.work,
          seconds: 6,
          reps: 2,
          repSeconds: 3,
          rhythm: Rhythm.fromRepSeconds(3),
          repCountTiming: RepCountTiming.beatStart,
        ),
        const SessionPhase(kind: PhaseKind.done, seconds: 0),
      ]);
      final runner = SessionRunner(engine, script, bundledCountIn: true);
      final player = _BufferedOutput();
      final queue = VoiceQueue(
        output: player,
        lib: lib,
        settings: VoiceSettings(language: lang),
        bundledCountIn: true,
      );

      // While native playback is loading, advance past Go and the first rep.
      // Both must wait on the same completed clip, even if rep two becomes due.
      for (var tick = 0; tick <= 140; tick++) {
        final time = tick / 20;
        for (final fired in runner.update(time)) {
          queue.submit(fired.cue, time, scheduledAt: fired.time);
        }
        queue.tick(time);
      }
      expect(player.started, [_asset(lang)]);
      expect(player.stops, 0);
      expect(player.deadlineCalls, 0);
      player.finish();
      await tester.pump();
      expect(player.started, [_asset(lang), lib.asset('p.go', lang: lang)]);
      player.finish();
      await tester.pump();
      expect(player.started, [
        _asset(lang),
        lib.asset('p.go', lang: lang),
        lib.asset('n.1', lang: lang),
      ]);
      player.finish();
      await tester.pump();
      expect(queue.guidedSpeechPending, isFalse);
    });
  }

  testWidgets('a first rep without a count-in keeps its beat deadline', (
    tester,
  ) async {
    final lib = _testVoice();
    final player = _BufferedOutput();
    final queue = _testQueue(lib, player);

    queue.submit(
      const VoiceCue(
        0,
        ['n.1'],
        CuePriority.count,
        onBeat: true,
        speechWindow: 1,
        orderedOpening: true,
      ),
      0,
    );
    queue.tick(0);
    queue.submit(
      const VoiceCue(
        1,
        ['n.2'],
        CuePriority.count,
        onBeat: true,
        speechWindow: 1,
      ),
      1,
    );
    queue.tick(1);

    expect(player.started, [
      lib.asset('n.1', lang: 'zh'),
      lib.asset('n.2', lang: 'zh'),
    ]);
    expect(player.deadlineCalls, 2);
    expect(player.stops, 1);
    player.finish();
    await tester.pump();
  });

  testWidgets('late count-in does not retain expired ordinary coaching', (
    tester,
  ) async {
    final lib = _testVoice();
    final player = _BufferedOutput();
    final queue = _testQueue(lib, player);

    queue.submit(_digit(3, 0), 0, scheduledAt: 0);
    queue.tick(0);
    queue.submit(const VoiceCue(1, ['coach'], CuePriority.coach), 1);
    queue.tick(3);
    player.finish();
    await tester.pump();
    queue.tick(3);

    expect(player.started, [_asset('zh')]);
  });

  testWidgets('a missed digit cannot suppress a later count-in', (
    tester,
  ) async {
    final lib = _testVoice();
    final player = _BufferedOutput();
    final queue = _testQueue(lib, player);

    queue.submit(_digit(3, 0), 0, scheduledAt: 0);
    queue.tick(0);
    player.finish();
    await tester.pump();
    // The previous phase ended before its remaining cues were dispatched.
    queue.submit(_digit(2, 1), 6, scheduledAt: 6);
    queue.tick(6);

    expect(player.started, [_asset('zh'), lib.asset('n.2', lang: 'zh')]);
    player.finish();
    await tester.pump();
  });
}

ManifestVoiceSource _testVoice() => ManifestVoiceSource(
  const {
    'zh': {'n.1': 400, 'n.2': 400, 'coach': 600},
  },
  const {},
  const {},
  const {},
);

VoiceQueue _testQueue(ManifestVoiceSource lib, _BufferedOutput output) =>
    VoiceQueue(
      output: output,
      lib: lib,
      settings: const VoiceSettings(),
      bundledCountIn: true,
    );

VoiceCue _digit(int digit, double at) => VoiceCue(
  at,
  ['n.$digit'],
  CuePriority.count,
  onBeat: true,
  speechWindow: 1,
  orderedOpening: true,
  openingDigit: digit,
);

String _asset(String lang) =>
    'packages/ugk_trainer_runtime/assets/countdown/$lang.wav';

class _BufferedOutput extends MutedVoiceOutput implements DeadlineVoiceOutput {
  final started = <String>[];
  late Completer<void> _current;
  int stops = 0;
  int deadlineCalls = 0;

  @override
  Future<void> speak(List<String> assets) {
    started.add(assets.single);
    _current = Completer<void>();
    return _current.future;
  }

  @override
  Future<void> speakBefore(
    List<String> assets,
    Duration latestStartDelay, {
    void Function()? onStarted,
  }) {
    deadlineCalls++;
    return speak(assets);
  }

  @override
  Future<void> stopSpeech() async => stops++;

  void finish() => _current.complete();
}
