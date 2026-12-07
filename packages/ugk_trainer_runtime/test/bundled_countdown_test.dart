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
      final runner = SessionRunner(engine, script);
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
}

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
